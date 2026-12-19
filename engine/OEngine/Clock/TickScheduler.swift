// OEngine — Spec 4 §2, "Where the tick comes from": the render thread's
// disciplined timer and the clock fallback.

import Foundation
import Darwin
import OCore
import Synchronization

/// Spec 4 §2 — the last row of the clock table has a further fallback: a
/// plain timer at the master rate, for a machine with neither a DeckLink nor
/// a display link (the headless process on a Mac with no screen, the tests).
public final class TimerClock: MasterClock, @unchecked Sendable {
    public let name = "timer"
    private var thread: Thread?
    private let running = Atomic<Bool>(false)

    public init() {}

    public func now() -> MonotonicTime { MonotonicClock.now() }

    public func start(rate: FrameRate, handler: @escaping @Sendable (TickTime) -> Void) {
        guard !running.exchange(true, ordering: .acquiringAndReleasing) else { return }
        let period = rate.nanosecondsPerFrame
        // Spec 4 §3 — "Master clock: real-time (time-constraint policy)".
        thread = RealtimeThread.spawn(name: "o.engine.clock.timer", periodNs: period) { [self] in
            var tick: Int64 = 0
            var next = MonotonicClock.now().nanoseconds + period
            while self.running.load(ordering: .relaxed) {
                RealtimeThread.sleep(until: next)
                guard self.running.load(ordering: .relaxed) else { break }
                let now = MonotonicClock.now()
                // A pool per tick: the Metal command buffers and encoders a tick makes are autoreleased.
                autoreleasepool { handler(TickTime(tick: tick, reference: MonotonicTime(nanoseconds: next), wake: now)) }
                tick += 1
                next += period
                // Never try to catch up more than a tick: late is late.
                if now.nanoseconds > next + period { next = now.nanoseconds + period }
            }
        }
    }

    public func stop() {
        running.store(false, ordering: .releasing)
        thread = nil
    }
}

/// Spec 4 §3 — "Render: real-time (time-constraint policy)", and as corrected 2026-12-19, "Master clock" and
/// "Display sink, one per display output": real-time (time-constraint policy) too.
public enum RealtimeThread {
    /// Spec 4 §3 as corrected 2026-12-19 — a thread for the render thread, a master clock or a display sink: it asks
    /// for the time-constraint policy as its first act, with `periodNs` (a tick, or a refresh of its screen), a
    /// quarter of it to compute and half of it as the constraint, then runs `body`. Its name is set, and until the
    /// policy takes (or if the kernel refuses it) it runs at user-interactive, as the control thread does.
    @discardableResult
    public static func spawn(name: String, periodNs: Int64, body: @escaping @Sendable () -> Void) -> Thread {
        let thread = Thread {
            promote(periodNs: periodNs)
            body()
        }
        thread.name = name
        thread.qualityOfService = .userInteractive
        thread.start()
        return thread
    }

    /// Ask the kernel for the time-constraint policy on the calling thread. False when it refuses.
    @discardableResult
    public static func promote(periodNs: Int64) -> Bool {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        let toAbs = Double(timebase.denom) / Double(timebase.numer)
        var policy = thread_time_constraint_policy(
            period: UInt32(Double(periodNs) * toAbs),
            computation: UInt32(Double(periodNs / 4) * toAbs),
            constraint: UInt32(Double(periodNs / 2) * toAbs),
            preemptible: 1)
        let count = mach_msg_type_number_t(MemoryLayout<thread_time_constraint_policy>.size / MemoryLayout<integer_t>.size)
        let port = pthread_mach_thread_np(pthread_self())
        let result = withUnsafeMutablePointer(to: &policy) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                thread_policy_set(port, thread_policy_flavor_t(THREAD_TIME_CONSTRAINT_POLICY), rebound, count)
            }
        }
        return result == KERN_SUCCESS
    }

    /// The time-constraint policy a thread runs under, in nanoseconds.
    public struct Policy: Equatable, Sendable {
        public var periodNs: Int64
        public var computationNs: Int64
        public var constraintNs: Int64
    }

    /// The calling thread's time-constraint policy, or nil when it runs under none (the kernel answers with its
    /// defaults then).
    public static func currentPolicy() -> Policy? {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        var policy = thread_time_constraint_policy()
        var count = mach_msg_type_number_t(MemoryLayout<thread_time_constraint_policy>.size / MemoryLayout<integer_t>.size)
        var getDefault: boolean_t = 0
        let port = pthread_mach_thread_np(pthread_self())
        let result = withUnsafeMutablePointer(to: &policy) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                thread_policy_get(port, thread_policy_flavor_t(THREAD_TIME_CONSTRAINT_POLICY), rebound, &count, &getDefault)
            }
        }
        guard result == KERN_SUCCESS, getDefault == 0 else { return nil }
        func nanoseconds(_ abs: UInt32) -> Int64 { Int64(UInt64(abs) * UInt64(timebase.numer) / UInt64(timebase.denom)) }
        return Policy(periodNs: nanoseconds(policy.period), computationNs: nanoseconds(policy.computation),
                      constraintNs: nanoseconds(policy.constraint))
    }

    /// Sleep until a monotonic nanosecond time (mach_wait_until).
    public static func sleep(until nanoseconds: Int64) {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        let abs = UInt64(max(0, nanoseconds)) * UInt64(timebase.denom) / UInt64(timebase.numer)
        mach_wait_until(abs)
    }
}

/// Spec 4 §2 — "The render thread's wake-up is a timer disciplined to the
/// master clock: each tick it reads the master's time ..., corrects its phase,
/// and never free-runs for more than one tick without a reference reading. If
/// the master clock disappears (a card unplugged), the engine falls back to the
/// next row in the table within one second and logs it."
///
/// The scheduler owns the render thread. The active clock's ticks land in a
/// mailbox and wake the thread; when none comes within a tick and a half the
/// thread free-runs one tick (so every output still gets a frame, Spec 4 §1);
/// after a second without a reference it moves to the next clock.
public final class TickScheduler: @unchecked Sendable {
    public static let fallbackAfterNs: Int64 = 1_000_000_000

    private let clocks: [any MasterClock]
    private let rate: FrameRate
    private let log: EngineLog
    private let onTick: @Sendable (TickTime) -> Void
    private let onFallback: (@Sendable (String) -> Void)?
    private let semaphore = DispatchSemaphore(value: 0)
    private let mailboxReference = Atomic<Int64>(0)
    private let mailboxTick = Atomic<Int64>(-1)
    private let activeIndex = Atomic<Int>(0)
    private let running = Atomic<Bool>(false)
    private let freeRuns = Atomic<Int64>(0)
    private let fallbackCount = Atomic<Int64>(0)
    private let ticks = Atomic<Int64>(0)
    private var thread: Thread?

    public init(clocks: [any MasterClock], rate: FrameRate, log: EngineLog, onFallback: (@Sendable (String) -> Void)? = nil,
                onTick: @escaping @Sendable (TickTime) -> Void) {
        self.clocks = clocks
        self.rate = rate
        self.log = log
        self.onTick = onTick
        self.onFallback = onFallback
    }

    public var activeClock: any MasterClock { clocks[min(clocks.count - 1, activeIndex.load(ordering: .relaxed))] }
    public var freeRunTicks: Int64 { freeRuns.load(ordering: .relaxed) }
    public var fallbacks: Int64 { fallbackCount.load(ordering: .relaxed) }
    public var tickCount: Int64 { ticks.load(ordering: .relaxed) }

    public func start() {
        guard !clocks.isEmpty, !running.exchange(true, ordering: .acquiringAndReleasing) else { return }
        startClock(at: 0)
        let period = rate.nanosecondsPerFrame
        // Spec 4 §3 — "Render: real-time (time-constraint policy)".
        thread = RealtimeThread.spawn(name: "o.engine.render", periodNs: period) { [self] in
            var tick: Int64 = 0
            var lastReference = MonotonicClock.now()
            var lastReferenceAt = MonotonicClock.now()
            while running.load(ordering: .relaxed) {
                let result = semaphore.wait(timeout: .now() + .nanoseconds(Int(period + period / 2)))
                guard running.load(ordering: .relaxed) else { break }
                let now = MonotonicClock.now()
                if result == .success {
                    let reference = MonotonicTime(nanoseconds: mailboxReference.load(ordering: .acquiring))
                    lastReference = reference
                    lastReferenceAt = now
                    // A pool per tick: the Metal command buffers and encoders a tick makes are autoreleased
                    // and a thread's own pool drains only when the thread ends.
                    autoreleasepool { onTick(TickTime(tick: tick, reference: reference, wake: now)) }
                } else {
                    // Spec 4 §2 — free-run one tick on the last reference, phase advanced.
                    freeRuns.add(1, ordering: .relaxed)
                    lastReference = lastReference.advanced(by: period)
                    let reference = lastReference
                    autoreleasepool { onTick(TickTime(tick: tick, reference: reference, wake: now)) }
                    if now - lastReferenceAt > TickScheduler.fallbackAfterNs {
                        fallBack()
                        lastReferenceAt = now
                    }
                }
                tick += 1
                ticks.add(1, ordering: .relaxed)
            }
        }
    }

    public func stop() {
        running.store(false, ordering: .releasing)
        clocks[activeIndex.load(ordering: .relaxed)].stop()
        semaphore.signal()
        thread = nil
    }

    private func startClock(at index: Int) {
        activeIndex.store(index, ordering: .releasing)
        clocks[index].start(rate: rate) { [self] time in
            mailboxReference.store(time.reference.nanoseconds, ordering: .releasing)
            mailboxTick.store(time.tick, ordering: .relaxed)
            semaphore.signal()
        }
    }

    /// Spec 4 §2 — the first row's clock back, once it gives ticks again: a
    /// DeckLink sink made again by an edit, its clock adopted by the engine's
    /// stand-in (`AdoptableClock`, Area 17). Off the render thread; nothing
    /// changes while the first clock is the one in use.
    public func returnToFirst() {
        let current = activeIndex.load(ordering: .acquiring)
        guard current != 0, running.load(ordering: .relaxed) else { return }
        clocks[current].stop()
        log.info("master clock back to \(clocks[0].name) from \(clocks[current].name)")
        startClock(at: 0)
    }

    /// Spec 4 §2 — "falls back to the next row in the table within one second and logs it".
    private func fallBack() {
        let current = activeIndex.load(ordering: .relaxed)
        guard current + 1 < clocks.count else {
            log.error("master clock \(clocks[current].name) gives no reference and there is no clock left to fall back to")
            return
        }
        clocks[current].stop()
        fallbackCount.add(1, ordering: .relaxed)
        log.error("master clock \(clocks[current].name) disappeared; falling back to \(clocks[current + 1].name)")
        startClock(at: current + 1)
        onFallback?(clocks[current + 1].name)
    }
}
