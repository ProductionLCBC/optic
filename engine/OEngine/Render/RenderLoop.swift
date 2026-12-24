// OEngine — Spec 4 §4, "The tick, in order"; Spec 4 §3, the render thread.

import Foundation
import OCore
import Synchronization

/// Spec 4 §4 step 5 and §12 as corrected 2026-12-21 — the render thread's
/// reading of whether the GPU had done the tick before when this one started:
/// "Encode aux passes only if the previous tick's GPU work was done when this
/// tick started"; "if three ticks in a row start so, drop blur passes and mip
/// generation until one starts with the GPU done". Never the busy time, which
/// "is recorded and not judged" (§2): the GPU slows its own clock when it
/// isn't busy.
public struct PressureState: Equatable, Sendable {
    public var consecutiveOverruns = 0
    /// How far behind the GPU was when the last tick started: 0, 1, or 2 for two ticks or more.
    public var behindTicks = 0
    public var skipAux = false
    public var droppingExtras = false

    public mutating func observe(behindTicks behind: Int) {
        behindTicks = behind
        if behind > 0 {
            consecutiveOverruns += 1
            skipAux = true
            if consecutiveOverruns >= 3 { droppingExtras = true }
        } else {
            consecutiveOverruns = 0
            skipAux = false
            droppingExtras = false
        }
    }
}

/// Spec 4 §4 — "The render thread performs no decision-making beyond step 2
/// and step 5. Everything else was decided when the plan was built." Spec 4
/// §3 — the render thread "takes no locks, allocates nothing, touches no file,
/// and reads state through a single pointer swap". Everything it touches here
/// was allocated at construction.
public final class RenderLoop: @unchecked Sendable {
    public let backend: any RenderBackend
    public let planRing: PlanRing
    public let sources: SourceTable
    public let metrics: MetricsRing
    public let pacing: Pacing
    let picks: PickedFrames
    /// Spec 5 §2 as corrected 2026-11-28 — the rings of the plan rendered last, handed over with it (Area 17).
    private var currentSinks = SinkSet.empty

    public private(set) var lastPlan: FramePlan?
    public private(set) var pressure = PressureState()
    private var previousReceipt: EncodeReceipt?
    /// The tick before the previous one, for "two ticks or more" behind (Spec 4 §13 as corrected 2026-12-21).
    private var earlierReceipt: EncodeReceipt?
    /// When the render thread woke for the previous tick, its start (Spec 4 §13 as corrected 2026-12-21).
    private var previousWakeNs: Int64 = 0
    private var lastCompletion = GPUCompletion(channelNs: 0, stackNs: 0, sinkNs: 0)
    private let consumedTick = Atomic<Int64>(-1)
    private let takenPlanFrame = Atomic<Int64>(-1)
    private let consumedAt = Atomic<Int64>(0)
    private let ticksRun = Atomic<Int64>(0)
    private let repeats = Atomic<Int64>(0)
    private let gpuFailureFlag = Atomic<Bool>(false)
    private let gpuFailureCount = Atomic<Int64>(0)
    private let lastDepths = Atomic<UInt64>(0)
    private let lastDepthCount = Atomic<Int>(0)
    private let skippingAux = Atomic<Bool>(false)
    /// The last tick's receipt token, so the pressure other threads read lasts only while its work runs (`isSkippingAux`).
    private let lastToken = Atomic<Int64>(0)
    /// Spec 10 §2 — each preview and picture the render thread drew, for the Mach channel's sender, which names the
    /// surface once the GPU has finished it. Written only while someone listens.
    public let auxNotices = AuxNoticeRing()
    /// Set while a client holds the Mach channel; with nobody listening no notice is written.
    public let auxListening = Atomic<Bool>(false)

    public init(backend: any RenderBackend, planRing: PlanRing, sources: SourceTable,
                metrics: MetricsRing, pacing: Pacing, maxChannelPasses: Int = 32) {
        self.backend = backend
        self.planRing = planRing
        self.sources = sources
        self.metrics = metrics
        self.pacing = pacing
        picks = PickedFrames(capacity: maxChannelPasses * 2)
    }

    /// Spec 4 §12 — for the watchdog: when a plan was last consumed.
    public var lastConsumed: MonotonicTime { MonotonicTime(nanoseconds: consumedAt.load(ordering: .acquiring)) }
    public var lastConsumedTick: Int64 { consumedTick.load(ordering: .acquiring) }
    /// Spec 4 §3 — the frame the newest plan this thread has taken was built
    /// for, or -1 before the first. While the control thread is behind, the
    /// ticks go on and this stays: every pass from here on reads that plan or
    /// a later one, so whatever only earlier plans name can be freed
    /// (`ResourceTable.sweep`). Stored as the plan is taken, before it is read.
    public var lastTakenPlanFrame: Int64 { takenPlanFrame.load(ordering: .acquiring) }
    public var totalTicks: Int64 { ticksRun.load(ordering: .relaxed) }
    /// Spec 13 §6 — how far the tick reached is ahead of the ticks run, both counted already: it grows by the ticks that
    /// never ran. A tick is reached just before it is counted, so one read between the two is one more, for that moment.
    public var missedTicks: Int64 { lastConsumedTick - totalTicks }
    /// Spec 13 §6 — whether the last tick "started with the GPU behind (Spec 4 §4)", whatever the GPU has done since.
    public var lastTickStartedBehind: Bool { skippingAux.load(ordering: .acquiring) }
    /// Spec 4 §12 and §6 as corrected 2026-12-15 — `videoRepeat`s since start: late frames shown again, never a
    /// clip's cadence.
    public var totalRepeats: Int64 { repeats.load(ordering: .relaxed) }
    public var gpuFailures: Int64 { gpuFailureCount.load(ordering: .relaxed) }

    /// Spec 4 §12 — the last tick's decoder queue depths, one per live
    /// instance in plan order, for the watchdog's reading. Two atomics, so the
    /// watchdog thread never touches the control thread's tables.
    public var lastQueueDepths: [Int] {
        var record = TickRecord()
        record.queueDepths = lastDepths.load(ordering: .acquiring)
        record.instanceCount = UInt8(clamping: lastDepthCount.load(ordering: .relaxed))
        return record.instanceQueueDepths
    }

    /// Spec 4 §12 — "Failures are detected on the render thread and recovered
    /// on another": the control side takes the flag and rebuilds.
    public func takeGPUFailure() -> Bool {
        gpuFailureFlag.exchange(false, ordering: .acquiringAndReleasing)
    }

    /// Spec 4 §4 step 5 as corrected 2026-12-21 — whether the last tick skipped
    /// its aux passes, "the previous tick's GPU work" not "done when this tick
    /// started", and the GPU is still running that tick's own work: for the
    /// threads whose work is aux work too (the thumbnail job, Spec 4 §10; the
    /// media worker; the API's previews), which wait or skip while it holds.
    /// Once the GPU has done the last tick's work, what the next tick will
    /// find, it reads clear with no tick since, so a job waiting on it can't
    /// wait forever when the ticks stop (a harness between its ticks, an engine
    /// stopping). The completion is polled, as the sinks and the Mach channel's
    /// sender poll theirs, never waited for.
    public var isSkippingAux: Bool {
        guard skippingAux.load(ordering: .acquiring) else { return false }
        let receipt = EncodeReceipt(tick: 0, token: lastToken.load(ordering: .acquiring))
        return backend.completion(of: receipt) == nil
    }

    /// Spec 4 §4 — one tick, in the spec's order.
    public func tick(_ time: TickTime) {
        let cpuStart = MonotonicClock.now()
        var record = TickRecord()
        record.frame = time.tick
        record.masterTimeNs = time.reference.nanoseconds

        // 1. Read the newest frame plan (pointer load). Spec 4 §3: with no
        //    new plan, reuse the previous with the frame counter advanced.
        var plan: FramePlan
        if let fresh = planRing.take() {
            plan = fresh
            currentSinks = planRing.currentSinks
            takenPlanFrame.store(fresh.frame, ordering: .releasing)
        } else if var previous = lastPlan {
            previous.frame = time.tick
            plan = previous
            record.planReused = true
        } else {
            plan = FramePlan(frame: time.tick)
        }

        // Step 5 as corrected 2026-12-21 — whether the GPU had done the previous tick when this one started decides
        // this tick's aux passes, never its busy time (§2). Two or more behind: the tick before that still running too.
        var behind = 0
        if let receipt = previousReceipt {
            if let completion = backend.completion(of: receipt) {
                lastCompletion = completion
                // §13 — "when the GPU had done the tick before, how long after that tick's start it had".
                if completion.endNs > 0 { record.gpuDoneNs = max(0, completion.endNs - previousWakeNs) }
                if completion.failed {
                    // Spec 4 §12 — detected here, recovered on the control thread.
                    gpuFailureFlag.store(true, ordering: .releasing)
                    gpuFailureCount.add(1, ordering: .relaxed)
                }
            } else {
                behind = 1
                if let earlier = earlierReceipt, backend.completion(of: earlier) == nil { behind = 2 }
            }
        }
        pressure.observe(behindTicks: behind)
        record.gpuBehind = UInt8(behind)

        // 2. Pick the decoded frame for this tick from each instance's queue.
        var instanceIndex = 0
        for (index, pass) in plan.channelPasses.enumerated() where index < picks.capacity / 2 {
            let incomingSlot = index * 2
            let outgoingSlot = index * 2 + 1
            picks.setResult(pick(pass.incoming.source, into: incomingSlot, record: &record, channel: pass.channel, instanceIndex: &instanceIndex), at: incomingSlot)
            if let outgoing = pass.outgoing {
                picks.setResult(pick(outgoing.source, into: outgoingSlot, record: &record, channel: pass.channel, instanceIndex: &instanceIndex), at: outgoingSlot)
            } else {
                picks.setResult(.nothing, at: outgoingSlot)
            }
        }

        // 3. Encode and commit; 5. aux only with headroom. Spec 10 §2 — "the app reads only finished frames": a plan
        //    used a second time would draw its previews into the surfaces it has already named, under the reader, so a
        //    reused plan skips its aux passes; the next plan draws into the next surface.
        let options = EncodeOptions(skipAux: pressure.skipAux || record.planReused, dropExtras: pressure.droppingExtras)
        let receipt = backend.encode(time, plan: plan, picks: picks, options: options)
        lastToken.store(receipt.token, ordering: .releasing)
        skippingAux.store(pressure.skipAux, ordering: .releasing)
        // Spec 10 §2 — "After each preview frame completes, a message names the stack and the surface that holds the
        // newest frame": the render thread says what it drew and with which GPU work; the sender does the waiting.
        if !options.skipAux, auxListening.load(ordering: .relaxed) {
            for pass in plan.auxPasses {
                if pass.kind == .preview {
                    auxNotices.write(AuxNotice(kind: .preview, number: Int32(truncatingIfNeeded: pass.stack), slot: Int32(truncatingIfNeeded: pass.slot), receipt: receipt))
                } else if pass.kind == .picture {
                    auxNotices.write(AuxNotice(kind: .picture, number: Int32(truncatingIfNeeded: pass.channel), slot: Int32(truncatingIfNeeded: pass.slot), receipt: receipt))
                }
            }
        }

        // 4. Publish each due output's frame into its ring; the sink presents on its own cadence.
        for sink in plan.sinkPasses {
            currentSinks.rings[sink.output]?.publish(CompletedFrame(tick: time.tick, stack: sink.stack, second: sink.second, mix: sink.mix,
                                                             destination: sink.destination, receipt: receipt, referenceNs: time.reference.nanoseconds))
        }

        // 6. Write the tick's metrics into the ring.
        let completion = backend.completion(of: receipt) ?? lastCompletion
        record.gpuChannelNs = completion.channelNs
        record.gpuStackNs = completion.stackNs
        record.gpuSinkNs = completion.sinkNs
        record.gpuFailed = completion.failed
        // Counted with loops, not `filter`: the render thread allocates nothing (Spec 4 §3).
        // Spec 4 §4 step 5 — aux-only stack and channel passes skipped under pressure count as skipped aux work.
        var channelsRun: Int32 = 0
        var stacksRun: Int32 = 0
        var skipped: Int32 = options.skipAux ? Int32(plan.auxPasses.count) : 0
        for pass in plan.channelPasses {
            if options.skipAux && pass.auxOnly { skipped += 1 } else { channelsRun += 1 }
        }
        for pass in plan.stackPasses {
            if options.skipAux && pass.auxOnly { skipped += 1 } else { stacksRun += 1 }
        }
        // Spec 4 §2 as corrected 2026-12-19 — a due pass whose texture already held its picture drew nothing.
        record.channelPasses = max(0, channelsRun - backend.unchangedChannelPasses)
        record.stackPasses = stacksRun
        record.auxPasses = Int32(options.skipAux ? 0 : plan.auxPasses.count)
        record.auxSkipped = skipped
        var late: Int32 = 0
        for pass in plan.stackPasses {
            for box in pass.boxes where box.binding.isText && box.content.isEmpty && box.transition == nil { late += 1 }
        }
        record.textLate = late
        record.cpuEncodeNs = MonotonicClock.now() - cpuStart
        metrics.write(record)
        lastDepths.store(record.queueDepths, ordering: .releasing)
        lastDepthCount.store(Int(record.instanceCount), ordering: .relaxed)

        earlierReceipt = previousReceipt
        previousReceipt = receipt
        previousWakeNs = time.wake.nanoseconds
        lastPlan = plan
        consumedTick.store(time.tick, ordering: .releasing)
        consumedAt.store(time.wake.nanoseconds, ordering: .releasing)
        ticksRun.add(1, ordering: .relaxed)
        picks.clear(first: plan.channelPasses.count * 2)
    }

    private func pick(_ source: SourceRef, into slot: Int, record: inout TickRecord, channel: Int, instanceIndex: inout Int) -> PickResult {
        guard case .instance(let handle, let mediaTime) = source, let instance = sources.source(handle) else { return .nothing }
        let result = instance.pick(mediaTimeMs: mediaTime, into: &picks[slot])
        if result == .repeated {
            record.markRepeat(channel: channel)
            repeats.add(1, ordering: .relaxed)
        } else if result == .frame, instance.isVideo {
            // Spec 4 §13 as corrected 2026-12-19 — "`videoNew` per channel (a newly decoded frame picked that tick)".
            record.markNew(channel: channel)
        }
        record.setQueueDepth(instance.queueDepth, instance: instanceIndex)
        instanceIndex += 1
        return result
    }
}
