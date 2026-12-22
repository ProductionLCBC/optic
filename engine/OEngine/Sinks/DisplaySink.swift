// OEngine — Spec 4 §10, the display sink.

import Foundation
import AppKit
import Metal
import QuartzCore
import OCore
import Synchronization

/// Spec 4 §12 — "Display disconnected: Pause that sink, keep its ring; resume
/// when it returns, at its current mode." Spec 10 §2 — "A display output
/// whose screen isn't there stays `absent` and opens when a screen with its
/// id appears; it never falls back to another screen." Spec 10 §9 — an
/// output taken off its screen is `released` for the rest of the run. The
/// sink's state, kept apart so it can be tested without a screen.
public struct DisplaySinkState: Equatable, Sendable {
    /// `absent`: started, and its screen has not been there yet. `paused`:
    /// it presented, and its screen went. `released`: taken off its screen
    /// until the engine ends.
    public enum Phase: Equatable, Sendable { case stopped, running, paused, absent, released }

    public var phase: Phase = .stopped
    public var presented: Int64 = 0
    public var rePresented: Int64 = 0
    public var drops: Int64 = 0
    public var lastPresentedTick: Int64 = -1
    /// Spec 4 §10 as corrected 2026-12-21 — "presents the frame two master
    /// ticks before the link's deadline".
    public static let ticksBehind: Int64 = 2
    /// Ticks per presented frame of this output (Spec 4 §2 pacing).
    public var ticksPerFrame: Int = 1
    /// True when the screen refreshes no faster than the output: then a
    /// refresh with nothing new to show is a re-present (Spec 4 §13), not the
    /// hold by design of a slower output on a faster screen.
    public var screenMatchesOutput = true
    /// Spec 4 §10 as corrected 2026-12-15 — "A refresh that moves on by more
    /// than one frame of the output, as it does when it catches up after its
    /// thread fell behind, counts the frames it passed over as skipped": since
    /// start, and by the latest present (none at the first present after the
    /// sink starts or resumes).
    public var skipped: Int64 = 0
    public var lastSkipped: Int64 = 0
    /// Spec 4 §13 as corrected 2026-12-15 — the latest present was the first
    /// since the sink started or resumed: the screen reports' baseline.
    public var lastPresentWasFirst = false

    public init() {}

    /// Spec 10 §2 — the sink starts: with its screen there it presents, and
    /// without it it waits, `absent`. A released sink stays released.
    public mutating func started(screenPresent: Bool) {
        guard phase == .stopped else { return }
        phase = screenPresent ? .running : .absent
    }

    /// A screen-configuration change: the sink's screen is there or not. A
    /// screen that goes pauses a running sink; one that comes resumes a
    /// paused sink and opens an absent one, each from the newest frame.
    public mutating func screenChanged(available: Bool) {
        switch (phase, available) {
        case (.running, false):
            phase = .paused
        case (.paused, true), (.absent, true):
            phase = .running
            // What was shown before the screen went is long gone: the next present is a first one, counting no skips.
            lastPresentedTick = -1
        default:
            break
        }
    }

    /// Spec 10 §9 — "the engine closes those outputs' windows, reports them
    /// `released`": from any phase, and no change of screens brings it back;
    /// only `retakeScreen` does (`retaken()`).
    public mutating func released() {
        phase = .released
    }

    /// Spec 10 §9 — "Put Back on This Screen sends `retakeScreen` with it: the
    /// engine opens those outputs' windows again, reports them `presenting`"
    /// (corrected 2026-11-24). A released sink waits for its screen again,
    /// `absent`, and its screen opens it as one that appears does, from the
    /// newest frame; a sink that isn't released is left as it is.
    public mutating func retaken() {
        guard phase == .released else { return }
        phase = .absent
    }

    /// Spec 10 §3 — the output's state as the `outputs` topic reports it.
    public var standing: OutputStanding {
        switch phase {
        case .running: return .presenting
        case .paused: return .paused
        case .released: return .released
        case .stopped, .absent: return .absent
        }
    }

    /// What a refresh should do: present the frame of a tick, show the previous
    /// one again (counted), hold it without counting, or nothing (not running).
    public enum Action: Equatable, Sendable { case present(Int64), rePresent, hold, skip }

    /// One refresh. Spec 4 §10 as corrected 2026-12-21 — "the sink reads where
    /// the master's ticks stand at the deadline, from the newest frame in the
    /// output's ring and its tick's reference time (Mac time, section 2), and
    /// shows the output's frame at or before the tick two before that,
    /// allowing half a refresh of the screen, at most half a tick, for the
    /// jitter of vsync timestamps."
    ///
    /// `newestPublished` is the ring's newest frame, maybe still on the GPU;
    /// `masterAtVsync` where the master's ticks stand at the link's deadline
    /// for this refresh (`DisplaySink.masterTick`); `allowance` half the screen's
    /// refresh in ticks, at most half a tick (`DisplaySink.allowance`);
    /// `isComplete` whether the frame of a tick is in the ring and finished.
    public mutating func refresh(newestPublished: Int64?, masterAtVsync: Double, allowance: Double = 0.5,
                                 isComplete: (Int64) -> Bool) -> Action {
        guard phase == .running else { return .skip }
        guard let newest = newestPublished, newest >= 0 else { return .hold }
        let perFrame = Int64(max(1, ticksPerFrame))
        let due = DisplaySinkState.due(newest: newest, masterAtVsync: masterAtVsync, allowance: allowance, perFrame: perFrame)
        guard due > lastPresentedTick else {
            if screenMatchesOutput {
                if lastPresentedTick >= 0 { rePresented += 1 }
                return .rePresent
            }
            return .hold
        }
        var tick = due
        while tick > lastPresentedTick, tick > due - 3 * perFrame {
            if isComplete(tick) {
                // Spec 4 §10 as corrected 2026-12-15 — the frames of the output between the last one shown and this one.
                lastSkipped = lastPresentedTick >= 0 ? max(0, (tick - lastPresentedTick) / perFrame - 1) : 0
                skipped += lastSkipped
                lastPresentWasFirst = lastPresentedTick < 0
                lastPresentedTick = tick
                presented += 1
                return .present(tick)
            }
            tick -= perFrame
        }
        if lastPresentedTick >= 0 { rePresented += 1 }
        return .rePresent
    }

    /// Spec 4 §10 as corrected 2026-12-21 — the tick a refresh shows the frame
    /// of: two before where the master stands at its deadline, with the allowance
    /// for the vsync's jitter, on the output's own frames (Spec 4 §2 pacing:
    /// a display output's frames fall on the ticks its ticks per frame divide).
    /// The ring holds three frames: the master's timeline ahead of what is
    /// published (the render thread fell behind, or a tick was missed) takes
    /// the newest; a refresh behind the ring (its callback ran very late) the
    /// oldest still in it. Negative before the output's first frame is due.
    static func due(newest: Int64, masterAtVsync: Double, allowance: Double, perFrame: Int64) -> Int64 {
        let oldest = newest - 2 * perFrame
        let reach = masterAtVsync + min(max(allowance, 0), 0.5) - Double(ticksBehind)
        var due: Int64
        if !(reach < Double(newest)) {
            due = newest   // also a master position that isn't a number: never a trap on a timestamp
        } else if reach < Double(oldest) {
            due = oldest
        } else {
            due = Int64(reach.rounded(.down))
        }
        due -= ((due % perFrame) + perFrame) % perFrame
        return max(due, oldest)
    }

    public mutating func dropped() {
        drops += 1
    }
}

/// Spec 4 §10 — "Display sink. One borderless, opaque window per screen at
/// the screen's current mode, on every Space, above every other window but
/// the few of the operator app's that must sit over an output (Spec 10 §2,
/// §11), hosting a CAMetalLayer: pixel format bgr10a2Unorm (10-bit;
/// bgra8Unorm_srgb as a fallback the sink reports), color space
/// sRGB/Rec.709, extended dynamic range off, displaySyncEnabled on,
/// presentsWithTransaction off, maximumDrawableCount 3. ... The sink's
/// `CAMetalDisplayLink`, not the render thread, presents the frame two master
/// ticks before the link's deadline: the link calls the sink two refreshes
/// before the vsync each drawable is shown at (its frame latency one), with
/// that vsync's time and the link's deadline, the vsync between, by which the
/// drawable must be ready ... So a display shows each frame a fixed three
/// ticks after its tick, 50 ms at 60 Hz ... It encodes the trivial encode
/// pass into the drawable the link handed it and presents it for that vsync;
/// a call for a vsync it has already presented for does nothing. It never
/// waits for a drawable: when macOS has none to give for a refresh, the link
/// doesn't call for it, the frame before stays on the screen a refresh
/// longer, and the next call counts the vsync that passed without one and the
/// frames passed over (section 13)." (Corrected 2026-12-19, 2026-12-20 and
/// 2026-12-21; `DisplaySinkState.refresh` quotes the rule.)
///
/// Spec 10 §2 — the sink exists whether or not its screen does. `place(on:)`
/// gives it the screen whose id its output names, at launch and at every
/// change of screens, or takes it away: "A display output whose screen isn't
/// there stays `absent` and opens when a screen with its id appears; it never
/// falls back to another screen." The window is an `OutputPanel`.
///
/// AppKit is main-actor bound, so the window and the display link are made on
/// the main actor; the link then calls the sink on the sink's own thread.
public final class DisplaySink: NSObject, OutputSink, CAMetalDisplayLinkDelegate, @unchecked Sendable {
    public let output: Int
    /// Spec 1 §3 — the display's uuid the output's `device` names
    /// (`display:<uuid>`), in capitals; nil when it names no display.
    public let screenUUID: String?
    public let encode: EncodeKind = .display10Bit
    public let ring = FrameRing()
    public let presents = PresentRing()
    private let backend: MetalBackend
    private let log: EngineLog
    private let lastPresentNs = Atomic<Int64>(0)
    private let running = Atomic<Bool>(false)
    private let queue: MTLCommandQueue?
    public private(set) var usesEightBitFallback = false

    // Read by the refresh thread and written on the main actor, under the lock.
    private let lock = NSLock()
    private var state = DisplaySinkState()
    private var masterRate = FrameRate(num: 60)
    private var screenRefreshRate: Double = 60
    /// The screen's refresh interval: the link hands none of its own.
    private var refreshIntervalNs: Int64 = 16_666_667
    /// The vsync the link's previous drawable was shown at, in nanoseconds of Mac time; zero before the first call.
    private var lastPresentationNs: Int64 = 0
    /// Spec 4 §13 as corrected 2026-12-15 — the state's skipped frames as of
    /// the last record written, so a drop's, which writes none, goes on the next.
    private var skippedRecorded: Int64 = 0
    private var layer: CAMetalLayer?
    private var link: CAMetalDisplayLink?

    // The main actor's own: the screen the sink was given, and what is open on it.
    private var placed: NSScreen?
    private var window: OutputPanel?
    private var linkAlive: LinkToken?
    private var attachedDisplay: CGDirectDisplayID?
    private var attachedFrame = CGRect.zero
    private var attachedScale: CGFloat = 0
    private var screenName = ""

    /// One display link's thread runs while its token says so.
    private final class LinkToken: Sendable {
        let alive = Atomic<Bool>(true)
    }

    /// Spec 4 §10 as corrected 2026-11-28 — the output's color range: limited is "video levels, 64–940 in ten
    /// bits", written by the encode pass for a display too. A change remakes the sink (Area 17).
    public let limitedRange: Bool

    @MainActor
    public init(output: Int, device: String, backend: MetalBackend, log: EngineLog, limited: Bool = false) {
        self.output = output
        limitedRange = limited
        screenUUID = DetectedScreen.uuid(ofDevice: device)
        self.backend = backend
        self.log = log
        queue = backend.device.makeCommandQueue()
        super.init()
    }

    /// Spec 4 §2 — the master rate and this output's ticks per frame, from the
    /// engine's pacing, so a refresh knows where the master stands at its
    /// deadline and which of the output's frames that makes due (Spec 4 §10).
    public func configure(masterRate: FrameRate, ticksPerFrame: Int) {
        lock.lock()
        self.masterRate = masterRate
        state.ticksPerFrame = max(1, ticksPerFrame)
        matchScreenToOutput()
        lock.unlock()
    }

    /// With the lock held: whether the screen refreshes no faster than the output.
    private func matchScreenToOutput() {
        let outputRate = masterRate.perSecond / Double(max(1, state.ticksPerFrame))
        state.screenMatchesOutput = screenRefreshRate <= outputRate * 1.01
    }

    public var lastPresent: MonotonicTime { MonotonicTime(nanoseconds: lastPresentNs.load(ordering: .acquiring)) }

    public var currentState: DisplaySinkState {
        lock.lock()
        defer { lock.unlock() }
        return state
    }

    /// Spec 10 §3 — the output's state as the `outputs` topic reports it.
    public var standing: OutputStanding { currentState.standing }

    // MARK: - Lifecycle

    /// Spec 10 §2 — the sink starts: on its screen when `place(on:)` gave it
    /// one, else `absent` until a screen with its id appears. A sink released
    /// before it started (`--released`) stays released.
    public func start() throws {
        guard !running.exchange(true, ordering: .acquiringAndReleasing) else { return }
        onMain { self.open() }
    }

    @MainActor
    private func open() {
        lock.lock()
        state.started(screenPresent: placed != nil)
        let phase = state.phase
        lock.unlock()
        if phase == .running, let placed {
            attach(placed)
        } else if phase == .absent {
            log.warning("display sink \(output): its screen (\(screenUUID ?? "none named")) isn't there; absent until it appears")
        }
    }

    /// Spec 10 §2 — the sink's screen as the Mac has it now: the screen whose
    /// id the output names, or nil when no screen has it. Called before the
    /// sink starts and at every change of screens. A screen that appears
    /// opens the window on it; one that goes pauses the sink, which keeps its
    /// ring (Spec 4 §12) and hides its window, so macOS can't move an output
    /// onto another screen; one whose frame or mode changed is followed.
    @MainActor
    public func place(on screen: NSScreen?) {
        placed = screen
        guard running.load(ordering: .relaxed) else { return }
        lock.lock()
        let before = state.phase
        lock.unlock()
        guard before == .running || before == .paused || before == .absent else { return }
        if let screen {
            attach(screen)
            lock.lock()
            state.screenChanged(available: true)
            lock.unlock()
            if before != .running { log.info("display sink \(output): \(before == .paused ? "screen back, resumed" : "screen appeared, opened")") }
        } else if before == .running {
            detach()
            lock.lock()
            state.screenChanged(available: false)
            lock.unlock()
            log.warning("display sink \(output): screen lost, paused")
        }
    }

    /// Spec 10 §9 — "the engine closes those outputs' windows, reports them
    /// `released`": until `retakeScreen` puts them back, or for the rest of
    /// the run, whatever the screens do.
    @MainActor
    public func retake() {
        lock.lock()
        state.retaken()
        let phase = state.phase
        lock.unlock()
        if phase == .absent { log.info("display sink \(output): put back; waiting for its screen") }
    }

    /// Spec 10 §9 — "the engine closes those outputs' windows, reports them
    /// `released`": until `retakeScreen` puts them back (`retake()`).
    @MainActor
    public func release() {
        detach()
        window?.close()
        window = nil
        lock.lock()
        layer = nil
        state.released()
        lock.unlock()
        log.info("display sink \(output): released from its screen")
    }

    /// Opens the window on `screen`, or moves it to the screen's frame and
    /// mode as they are now, with a display link of that screen. Nothing to
    /// do when the sink is already on this screen as it is.
    @MainActor
    private func attach(_ screen: NSScreen) {
        let display = SystemDevices.displayID(of: screen)
        let frame = screen.frame, scale = screen.backingScaleFactor
        if linkAlive != nil, attachedDisplay == display, attachedFrame == frame, attachedScale == scale { return }
        endLink()
        attachedDisplay = display
        attachedFrame = frame
        attachedScale = scale
        screenName = screen.localizedName

        let panel = window ?? OutputPanel(frame: frame)
        let metal = currentLayer() ?? makeLayer()
        metal.contentsScale = scale
        metal.drawableSize = CGSize(width: frame.width * scale, height: frame.height * scale)
        if panel.contentView?.layer !== metal {
            panel.contentView?.wantsLayer = true
            panel.contentView?.layer = metal
        }
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
        window = panel

        let rate = DisplaySink.refreshRate(modeRate: display.flatMap { CGDisplayCopyDisplayMode($0)?.refreshRate } ?? 0,
                                           maximumFramesPerSecond: screen.maximumFramesPerSecond)
        let refreshNs = DisplaySink.intervalNs(rate: rate)
        // Spec 4 §10 as corrected 2026-12-20 — "the link hands the sink each refresh's drawable a refresh before the
        // vsync that drawable is shown at (its frame latency one), with that vsync's time", at the screen's own rate.
        let link = CAMetalDisplayLink(metalLayer: metal)
        link.preferredFrameLatency = 1
        link.preferredFrameRateRange = CAFrameRateRange(minimum: Float(rate), maximum: Float(rate), preferred: Float(rate))
        link.delegate = self
        let token = LinkToken()
        lock.lock()
        layer = metal
        self.link = link
        screenRefreshRate = rate
        refreshIntervalNs = refreshNs
        lastPresentationNs = 0
        matchScreenToOutput()
        lock.unlock()
        linkAlive = token
        let boxed = MetalDisplayLinkBox(link)
        // Spec 4 §3 as corrected 2026-12-19 — "Display sink, one per display output: real-time (time-constraint
        // policy)", its period the screen's refresh.
        RealtimeThread.spawn(name: "o.engine.sink.display.\(output)", periodNs: refreshNs) {
            boxed.link.add(to: RunLoop.current, forMode: .common)
            while token.alive.load(ordering: .relaxed) {
                RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.1))
            }
            boxed.link.invalidate()
        }
        log.info("display sink \(output) on \(screenName) at \(Int(frame.width))x\(Int(frame.height)) scale \(scale)")
    }

    @MainActor
    private func makeLayer() -> CAMetalLayer {
        let layer = CAMetalLayer()
        layer.device = backend.device
        layer.pixelFormat = .bgr10a2Unorm
        layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        layer.wantsExtendedDynamicRangeContent = false
        layer.displaySyncEnabled = true
        layer.presentsWithTransaction = false
        layer.maximumDrawableCount = 3
        layer.framebufferOnly = true
        layer.isOpaque = true
        return layer
    }

    private func currentLayer() -> CAMetalLayer? {
        lock.lock()
        defer { lock.unlock() }
        return layer
    }

    /// Ends the display link's thread; the window stays as it is.
    @MainActor
    private func endLink() {
        linkAlive?.alive.store(false, ordering: .releasing)
        linkAlive = nil
        lock.lock()
        link = nil
        lock.unlock()
    }

    /// Takes the sink off its screen: no link, and the window out of sight.
    @MainActor
    private func detach() {
        endLink()
        window?.orderOut(nil)
        attachedDisplay = nil
    }

    public func stop() {
        running.store(false, ordering: .releasing)
        onMain {
            self.detach()
            self.window?.close()
            self.window = nil
        }
        lock.lock()
        state.phase = .stopped
        lock.unlock()
    }

    /// AppKit's work, from whichever thread asks.
    private func onMain(_ body: @MainActor () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { body() }
        } else {
            DispatchQueue.main.sync { MainActor.assumeIsolated { body() } }
        }
    }

    /// Spec 4 §13 — "present latency (tick to vsync ...)": the vsync this
    /// refresh targets minus the reference of the tick that rendered the frame,
    /// both on the display link's clock.
    public static func presentLatency(targetNs: Int64, referenceNs: Int64) -> Int64 {
        max(0, targetNs - referenceNs)
    }

    /// Spec 4 §10 — where the master's tick count stands at Mac time `atNs`,
    /// from a published frame's tick and the Mac time of its tick (Spec 4 §2:
    /// every tick's reference is Mac time, whichever clock is the master).
    public static func masterTick(atNs: Int64, newestTick: Int64, newestReferenceNs: Int64, masterRate: FrameRate) -> Double {
        Double(newestTick) + Double(atNs - newestReferenceNs) / 1_000_000_000 * masterRate.perSecond
    }

    /// Spec 4 §10 as corrected 2026-12-19 — "allowing half a refresh of the
    /// screen, at most half a tick, for the jitter of vsync timestamps": in
    /// ticks, from the screen's refresh interval. Half a tick without one.
    public static func allowance(intervalNs: Int64, masterRate: FrameRate) -> Double {
        let refreshTicks = Double(intervalNs) / 1_000_000_000 * masterRate.perSecond
        guard refreshTicks.isFinite, refreshTicks > 0 else { return 0.5 }
        return 0.5 * min(1, refreshTicks)
    }

    /// Spec 4 §13 as corrected 2026-12-15 — "the vsyncs that passed with no
    /// callback since the one before": the vsyncs between two callbacks'
    /// timestamps, less one, rounded so timestamp jitter is no vsync. None at
    /// the first callback, or without an interval.
    public static func missedVsyncs(timestampNs: Int64, previousNs: Int64, intervalNs: Int64) -> Int32 {
        guard previousNs > 0, intervalNs > 0, timestampNs > previousNs else { return 0 }
        let vsyncs = ((Double(timestampNs) - Double(previousNs)) / Double(intervalNs)).rounded()
        guard vsyncs.isFinite else { return 0 }
        return Int32(min(max(vsyncs - 1, 0), 1_000_000))
    }

    /// Spec 4 §13 as corrected 2026-12-15 — "how late after its vsync the
    /// sink's callback ran": the callback's start less the vsync's timestamp.
    public static func callbackLateness(wakeNs: Int64, vsyncNs: Int64) -> Int64 {
        guard vsyncNs > 0 else { return 0 }
        return max(0, wakeNs - vsyncNs)
    }

    /// A Core Animation time, in seconds of Mac time, as nanoseconds; zero for
    /// one that isn't a time (Metal's `presentedTime` is zero for a drawable
    /// that never reached the screen), never a trap on a device's number.
    public static func nanoseconds(seconds: Double) -> Int64 {
        guard seconds.isFinite, seconds > 0, seconds < 1e9 else { return 0 }
        return Int64(seconds * 1_000_000_000)
    }

    /// Spec 4 §10 and §13 as corrected 2026-12-20 and 2026-12-21 — one call
    /// of the sink's link: "how late after its vsync the sink's callback ran
    /// (the vsync a refresh before the link's deadline, two before the one its
    /// drawable is shown at, since its link calls that far ahead)", "the
    /// vsyncs that passed with no callback since the one before", whether it
    /// is "a call for a vsync it has already presented for", which "does
    /// nothing", and the time the master is read at: "the sink reads where the
    /// master's ticks stand at the deadline".
    public struct LinkCall: Equatable, Sendable {
        public var lateNs: Int64
        public var missedVsyncs: Int32
        public var sameVsync: Bool
        public var masterAtNs: Int64
    }

    /// Spec 4 §10 and §13 as corrected 2026-12-20 and 2026-12-21 — a call's
    /// timing, from the link's deadline, the vsync its drawable is shown at
    /// and the one the previous call's was. Without a deadline the vsync a
    /// refresh before the one the drawable is shown at stands for it; a
    /// drawable shown within half a refresh of the previous call's is for the
    /// same vsync; a refresh macOS had no drawable for is a gap of two
    /// refreshes between the two.
    public static func linkCall(wakeNs: Int64, deadlineNs: Int64, presentationNs: Int64, previousPresentationNs: Int64,
                                intervalNs: Int64) -> LinkCall {
        let interval = max(0, intervalNs)
        let deadline = deadlineNs > 0 ? deadlineNs : (presentationNs > interval ? presentationNs - interval : 0)
        let calledFor = deadline > interval ? deadline - interval : 0
        let same = presentationNs > 0 && previousPresentationNs > 0 && presentationNs - previousPresentationNs < max(1, interval / 2)
        return LinkCall(lateNs: callbackLateness(wakeNs: wakeNs, vsyncNs: calledFor),
                        missedVsyncs: missedVsyncs(timestampNs: presentationNs, previousNs: previousPresentationNs, intervalNs: intervalNs),
                        sameVsync: same, masterAtNs: deadline)
    }

    /// The screen's refresh rate: its current mode's (59.94 Hz when it runs
    /// at 59.94), else the fastest macOS reports for it (a built-in screen's
    /// mode reports none), else 60 Hz. The sink's link hands no interval of
    /// its own, so its timing (Spec 4 §13) reads the screen's.
    public static func refreshRate(modeRate: Double, maximumFramesPerSecond: Int) -> Double {
        if modeRate.isFinite, modeRate >= 1 { return modeRate }
        return maximumFramesPerSecond > 0 ? Double(maximumFramesPerSecond) : 60
    }

    /// A refresh rate's interval in nanoseconds; 60 Hz's for a rate that
    /// isn't one, never a trap on a device's number.
    public static func intervalNs(rate: Double) -> Int64 {
        let hertz = rate.isFinite && rate >= 1 ? rate : 60
        return Int64((1_000_000_000 / hertz).rounded())
    }

    /// The frames the state passed over since the last record written.
    private func takeSkipped() -> Int32 {
        lock.lock()
        defer { lock.unlock() }
        let count = state.skipped - skippedRecorded
        skippedRecorded = state.skipped
        return Int32(clamping: max(0, count))
    }

    // MARK: - Refresh (the sink's own cadence)

    /// Spec 4 §10 as corrected 2026-12-21 — "the link calls the sink two
    /// refreshes before the vsync each drawable is shown at (its frame latency
    /// one), with that vsync's time and the link's deadline", on the sink's own
    /// thread.
    public func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
        // The drawable and the command buffer are autoreleased: a pool per refresh.
        autoreleasepool { refreshInPool(link, update: update) }
    }

    private func refreshInPool(_ link: CAMetalDisplayLink, update: CAMetalDisplayLink.Update) {
        // Spec 4 §13 as corrected 2026-12-15 — "how late after its vsync the sink's callback ran": read first.
        let wake = MonotonicClock.now()
        lock.lock()
        let current = self.link
        lock.unlock()
        // A link the sink has moved on from (its screen went, or changed) presents nothing more.
        guard let queue, current === link else { return }
        let ring = self.ring
        let backend = self.backend
        let isComplete: (Int64) -> Bool = { tick in
            // Spec 4 §10 — done once the textures it encodes from are drawn, not the tick's card encode and previews.
            guard let frame = ring.frame(forTick: tick) else { return false }
            return backend.picturesReady(of: frame.receipt)
        }
        lock.lock()
        // Spec 4 §10 and §13 as corrected 2026-12-20 and 2026-12-21 — the call's lateness, "the vsyncs that passed
        // with no callback since the one before", and where the master is read, from the link's deadline, the vsync
        // its drawable is shown at (`targetNs`, the vsync this refresh presents for) and the one the previous call's was.
        let targetNs = DisplaySink.nanoseconds(seconds: update.targetPresentationTimestamp)
        let intervalNs = refreshIntervalNs
        let call = DisplaySink.linkCall(wakeNs: wake.nanoseconds, deadlineNs: DisplaySink.nanoseconds(seconds: update.targetTimestamp),
                                        presentationNs: targetNs, previousPresentationNs: lastPresentationNs, intervalNs: intervalNs)
        // "A call for a vsync it has already presented for does nothing."
        guard !call.sameVsync else {
            lock.unlock()
            return
        }
        let missed = call.missedVsyncs
        if targetNs > 0 { lastPresentationNs = targetNs }
        // Spec 4 §10 as corrected 2026-12-21 — "the sink reads where the master's ticks stand at the deadline, from
        // the newest frame in the output's ring and its tick's reference time (Mac time, section 2)", so the call and
        // the render thread racing on the vsync before it read the same place, each frame shown had two refreshes to
        // finish before the call, and a master on another clock (a card) drifting past this screen costs one repeat
        // or skip as they cross. Without a reference (no clock gives none; a frame made by hand), the newest frame
        // stands for that vsync, as a display link master's does.
        let newest = ring.newest
        let masterAtVsync: Double
        if let newest, newest.referenceNs > 0, call.masterAtNs > 0 {
            masterAtVsync = DisplaySink.masterTick(atNs: call.masterAtNs, newestTick: newest.tick, newestReferenceNs: newest.referenceNs,
                                                   masterRate: masterRate)
        } else {
            masterAtVsync = Double(newest?.tick ?? 0)
        }
        let action = state.refresh(newestPublished: newest?.tick, masterAtVsync: masterAtVsync,
                                   allowance: DisplaySink.allowance(intervalNs: intervalNs, masterRate: masterRate), isComplete: isComplete)
        let lastTick = state.lastPresentedTick
        let first = state.lastPresentWasFirst
        lock.unlock()
        let now = MonotonicClock.now()
        let lateNs = call.lateNs
        switch action {
        case .skip:
            return
        case .hold:
            // Nothing new was due (a slower output on a faster screen): alive, not counted.
            lastPresentNs.store(now.nanoseconds, ordering: .releasing)
        case .rePresent:
            // The previous drawable stays on screen, and the one the link handed back goes unused; count it
            // (Spec 4 §13) once there is one.
            if lastTick >= 0 {
                presents.write(PresentRecord(output: output, frame: lastTick, rePresented: true, latencyNs: 0, completion: nil,
                                             dropsSinceStart: currentState.drops,
                                             refresh: DisplayRefresh(lateNs: lateNs, drawableWaitNs: 0, missedVsyncs: missed, skipped: takeSkipped())))
            }
            lastPresentNs.store(now.nanoseconds, ordering: .releasing)
        case .present(let tick):
            guard let frame = ring.frame(forTick: tick) else {
                // The frame due left the ring between the state's read and this one: the last frame stays.
                lock.lock()
                state.dropped()
                lock.unlock()
                log.warning("display sink \(output): frame \(tick) left the ring this refresh; dropped")
                return
            }
            // Spec 4 §10 as corrected 2026-12-20 — "It encodes the trivial encode pass into the drawable the link
            // handed it and presents it for that vsync. It never waits for a drawable": §13's wait is zero.
            let drawable = update.drawable
            let drawableWaitNs: Int64 = 0
            guard let buffer = queue.makeCommandBuffer() else { return }
            guard backend.encodeDisplay(frame, into: drawable.texture, command: buffer, limited: limitedRange) else {
                // Spec 4 §1 — "A missing frame is a repeat, never black": nothing was drawn into this drawable
                // (the frame's stack texture is gone, Spec 4 §5), so it is not presented and the last one stays.
                if lastTick >= 0 {
                    presents.write(PresentRecord(output: output, frame: lastTick, rePresented: true, latencyNs: 0, completion: nil,
                                                 dropsSinceStart: currentState.drops,
                                                 refresh: DisplayRefresh(lateNs: lateNs, drawableWaitNs: drawableWaitNs, missedVsyncs: missed,
                                                                         skipped: takeSkipped())))
                }
                lastPresentNs.store(now.nanoseconds, ordering: .releasing)
                return
            }
            // Spec 4 §13 as corrected 2026-12-15 — "macOS reports, after the fact, when each drawable reached the
            // screen", measured against the vsync it was presented for. Metal calls this on a thread of its own.
            let reports = presents.screenReports
            let output = self.output
            drawable.addPresentedHandler { shown in
                let late = ScreenReport.vsyncsLate(presentedNs: DisplaySink.nanoseconds(seconds: shown.presentedTime), targetNs: targetNs,
                                                   intervalNs: intervalNs)
                reports.write(ScreenReport(output: output, frame: tick, vsyncsLate: late, first: first))
            }
            buffer.present(drawable)
            buffer.commit()
            presents.write(PresentRecord(output: output, frame: frame.tick, rePresented: false,
                                         latencyNs: DisplaySink.presentLatency(targetNs: targetNs, referenceNs: frame.referenceNs),
                                         completion: .completed, dropsSinceStart: currentState.drops,
                                         refresh: DisplayRefresh(lateNs: lateNs, drawableWaitNs: drawableWaitNs, missedVsyncs: missed,
                                                                 skipped: takeSkipped())))
            lastPresentNs.store(now.nanoseconds, ordering: .releasing)
        }
    }
}

/// Spec 4 §10 as corrected 2026-12-20 — the sink's `CAMetalDisplayLink`, made
/// on the main actor with the sink's layer and handed to the sink's thread,
/// whose run loop alone drives it.
private final class MetalDisplayLinkBox: @unchecked Sendable {
    let link: CAMetalDisplayLink

    init(_ link: CAMetalDisplayLink) {
        self.link = link
    }
}
