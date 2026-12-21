// OEngine — Spec 4 §13, the records.

import Foundation

/// Spec 4 §13 — "Per tick: frame number, master clock time, CPU encode time,
/// GPU time from command-buffer timestamps (channel, stack and sink buffers
/// separately ...), how far behind the GPU was when the tick started ... and,
/// when the GPU had done the tick before, how long after that tick's start it
/// had (both added 2026-12-21 ...), number of channel and stack passes, aux passes skipped,
/// decoder queue depth per instance, `videoRepeat` per channel (a late frame,
/// §6), `videoNew` per channel (a newly decoded frame picked that tick, so a
/// clip's cadence and the tick a write's first frame showed read from the
/// record; added 2026-12-19 ...), `textLate` count, plan reused flag." A
/// fixed-size value the render thread writes into the ring without
/// allocating: channels that repeated a late frame, and channels that picked
/// a new one, are bitmasks (bit 0 is channel 1) and queue depths are packed
/// four bits per instance.
public struct TickRecord: Equatable, Sendable {
    public var frame: Int64 = 0
    public var masterTimeNs: Int64 = 0
    public var cpuEncodeNs: Int64 = 0
    public var gpuChannelNs: Int64 = 0
    public var gpuStackNs: Int64 = 0
    public var gpuSinkNs: Int64 = 0
    /// Spec 4 §13 as corrected 2026-12-21 — "how far behind the GPU was when the tick started (none, the tick before
    /// still running, or two ticks or more; the budget and the soak judge it, section 2)": 0, 1 or 2.
    public var gpuBehind: UInt8 = 0
    /// Spec 4 §13 as corrected 2026-12-21 — "when the GPU had done the tick before, how long after that tick's start
    /// it had"; 0 while it hadn't.
    public var gpuDoneNs: Int64 = 0
    public var channelPasses: Int32 = 0
    public var stackPasses: Int32 = 0
    public var auxPasses: Int32 = 0
    public var auxSkipped: Int32 = 0
    public var planReused: Bool = false
    public var gpuFailed: Bool = false
    public var textLate: Int32 = 0
    public var videoRepeatChannels: UInt64 = 0
    public var videoNewChannels: UInt64 = 0
    public var queueDepths: UInt64 = 0
    public var instanceCount: UInt8 = 0

    public init() {}

    /// Spec 4 §13 as corrected 2026-12-19 and 2026-12-21 — "their sum is the tick's GPU time, recorded for reading,
    /// which neither the budget nor the soak judges": each buffer's time already leaves out what overlapped the
    /// buffers before it (`GPUTimeline`).
    public var gpuTotalNs: Int64 { gpuChannelNs + gpuStackNs + gpuSinkNs }

    /// The channel numbers whose frame was repeated this tick.
    public var videoRepeat: [Int] {
        (0..<64).filter { videoRepeatChannels & (1 << UInt64($0)) != 0 }.map { $0 + 1 }
    }

    public mutating func markRepeat(channel: Int) {
        guard channel >= 1 else { return }
        videoRepeatChannels |= 1 << UInt64(min(63, channel - 1))
    }

    /// The channel numbers that picked a newly decoded frame this tick.
    public var videoNew: [Int] {
        (0..<64).filter { videoNewChannels & (1 << UInt64($0)) != 0 }.map { $0 + 1 }
    }

    public mutating func markNew(channel: Int) {
        guard channel >= 1 else { return }
        videoNewChannels |= 1 << UInt64(min(63, channel - 1))
    }

    /// The decoder queue depth of each live instance, in handle order.
    public var instanceQueueDepths: [Int] {
        var count = Int(instanceCount)
        if count == 0 {
            for i in (0..<16).reversed() where (queueDepths >> UInt64(i * 4)) & 0xF != 0 {
                count = i + 1
                break
            }
        }
        return (0..<min(16, count)).map { Int((queueDepths >> UInt64($0 * 4)) & 0xF) }
    }

    public mutating func setQueueDepth(_ depth: Int, instance: Int) {
        guard instance >= 0, instance < 16 else { return }
        let shift = UInt64(instance * 4)
        queueDepths &= ~(UInt64(0xF) << shift)
        queueDepths |= UInt64(min(15, max(0, depth))) << shift
        instanceCount = max(instanceCount, UInt8(instance + 1))
    }
}

/// Spec 4 §10 — "the completion callback reports `completed`, `displayedLate`,
/// `dropped` or `flushed` per frame".
public enum SinkCompletion: String, Codable, Sendable {
    case completed
    case displayedLate
    case dropped
    case flushed
}

/// Spec 4 §13 — "Per output, per presented frame: presented or re-presented,
/// present latency (tick to vsync or to scheduled slot), DeckLink completion
/// result, drop count since start."
public struct PresentRecord: Equatable, Sendable {
    public var output: Int
    public var frame: Int64
    public var rePresented: Bool
    public var latencyNs: Int64
    public var completion: SinkCompletion?
    public var dropsSinceStart: Int64
    /// Spec 4 §13 as corrected 2026-12-15, "A display's refresh": how the
    /// refresh that presented or re-presented this frame went. Nil on a
    /// card's records and in a black box written before 2026-12-15.
    public var refresh: DisplayRefresh?

    public init(output: Int, frame: Int64, rePresented: Bool, latencyNs: Int64, completion: SinkCompletion?, dropsSinceStart: Int64,
                refresh: DisplayRefresh? = nil) {
        self.output = output
        self.frame = frame
        self.rePresented = rePresented
        self.latencyNs = latencyNs
        self.completion = completion
        self.dropsSinceStart = dropsSinceStart
        self.refresh = refresh
    }
}

/// Spec 4 §13 as corrected 2026-12-15, 2026-12-20 and 2026-12-21 — "A
/// display's record also carries how late after its vsync the sink's callback
/// ran (the vsync a refresh before the link's deadline, two before the one its
/// drawable is shown at, since its link calls that far ahead; corrected
/// 2026-12-20 and 2026-12-21), how long the callback waited for a drawable
/// (zero since that correction, its link handing it one, section 10), the
/// vsyncs that passed with no callback since the one before, and the frames of
/// the output it skipped (section 10)."
public struct DisplayRefresh: Equatable, Sendable {
    /// The callback's start less the vsync a refresh before the link's deadline.
    public var lateNs: Int64
    /// Zero since 2026-12-20, the link handing the sink its drawable; a record written before then carries the time
    /// the callback spent in `nextDrawable`.
    public var drawableWaitNs: Int64
    /// Refreshes between the vsyncs this call's drawable and the previous call's are shown at, less one: zero when
    /// the link called on every refresh.
    public var missedVsyncs: Int32
    /// Frames of the output due between the last frame presented and this one that never showed (Spec 4 §10).
    public var skipped: Int32

    public init(lateNs: Int64, drawableWaitNs: Int64, missedVsyncs: Int32, skipped: Int32) {
        self.lateNs = lateNs
        self.drawableWaitNs = drawableWaitNs
        self.missedVsyncs = missedVsyncs
        self.skipped = skipped
    }
}

/// Spec 4 §13 as corrected 2026-12-15 — "macOS reports, after the fact, when
/// each drawable reached the screen. Measured against the vsync it was
/// presented for, a drawable that arrived later than the one before it did
/// kept that one on the screen a vsync too long, and a drawable that never
/// arrived is a frame lost where the sink can't see it."
public struct ScreenReport: Equatable, Sendable {
    public var output: Int
    public var frame: Int64
    /// Vsyncs after the one the drawable was presented for; -1 when it never reached the screen.
    public var vsyncsLate: Int32
    /// "the first after the sink starts or resumes as the baseline".
    public var first: Bool

    public init(output: Int, frame: Int64, vsyncsLate: Int32, first: Bool) {
        self.output = output
        self.frame = frame
        self.vsyncsLate = vsyncsLate
        self.first = first
    }

    /// The vsyncs between the one a drawable was presented for and the one it
    /// reached the screen on, from Metal's `presentedTime` (zero when it never
    /// did), rounded so scan-out's own jitter is on time. Without an interval
    /// it counts as on time.
    public static func vsyncsLate(presentedNs: Int64, targetNs: Int64, intervalNs: Int64) -> Int32 {
        guard presentedNs > 0 else { return -1 }
        guard intervalNs > 0 else { return 0 }
        let vsyncs = ((Double(presentedNs) - Double(targetNs)) / Double(intervalNs)).rounded()
        // A device's number: never trust it into a trapping conversion.
        guard vsyncs.isFinite else { return 0 }
        return Int32(min(max(vsyncs, 0), 1_000))
    }
}

/// Spec 4 §13 — "Per minute: memory in use, as the process footprint (the
/// kernel's `phys_footprint`, which counts the GPU-owned textures and heaps
/// and leaves out purgeable cache memory) beside the resident size, and its
/// parts: the malloc zones' live and allocated bytes with the purgeable zone
/// on its own, the resource table's texture bytes, the decoder pools' bytes,
/// the text cache's bytes and the readback buffers' bytes; decoder sessions
/// alive, cache hit rates, audio underruns per device, watchdog events." The
/// breakdown fields read as zero in records written before 2026-11-03.
public struct MinuteRecord: Equatable, Sendable {
    public var minute: Int
    /// The resident size: what the record carried first, kept for older
    /// readers; §13 judges it only when the footprint is missing.
    public var memoryBytes: Int64
    public var decoderSessions: Int
    public var textCacheHitRate: Double
    public var audioUnderruns: Int
    public var watchdogEvents: Int
    public var watchdogRecoveries: Int
    public var footprintBytes: Int64
    /// The graphics-tagged part of the footprint (`ProcessMemory`).
    public var graphicsFootprintBytes: Int64
    public var heapLiveBytes: Int64
    public var heapAllocatedBytes: Int64
    public var purgeableLiveBytes: Int64
    public var textureBytes: Int64
    public var decoderPoolBytes: Int64
    public var textCacheBytes: Int64
    public var readbackBytes: Int64
    /// Spec 4 §12 and §13 (Area 5 reading, approved 2026-11-03) — the
    /// thermal state and the memory-pressure state in that minute, so "a
    /// rising GPU time has an explanation", and the thumbnail cache's hit
    /// rate beside the text cache's ("cache hit rates"). Records written
    /// before 2026-11-03 read as unknown and as a cache nothing asked of.
    public var thermalState: ThermalLevel = .unknown
    public var memoryPressure: MemoryPressureLevel = .unknown
    public var thumbnailCacheHitRate: Double = 1
    /// Spec 4 §13 — "audio underruns per device" in that minute, keyed by the
    /// graph's primary device (Area 16); records written before read as empty.
    public var audioUnderrunsByDevice: [String: Int] = [:]

    public init(minute: Int, memoryBytes: Int64, decoderSessions: Int, textCacheHitRate: Double, audioUnderruns: Int,
                watchdogEvents: Int, watchdogRecoveries: Int,
                footprintBytes: Int64 = 0, graphicsFootprintBytes: Int64 = 0, heapLiveBytes: Int64 = 0, heapAllocatedBytes: Int64 = 0,
                purgeableLiveBytes: Int64 = 0, textureBytes: Int64 = 0, decoderPoolBytes: Int64 = 0, textCacheBytes: Int64 = 0,
                readbackBytes: Int64 = 0, thermalState: ThermalLevel = .unknown, memoryPressure: MemoryPressureLevel = .unknown,
                thumbnailCacheHitRate: Double = 1) {
        self.minute = minute
        self.memoryBytes = memoryBytes
        self.decoderSessions = decoderSessions
        self.textCacheHitRate = textCacheHitRate
        self.audioUnderruns = audioUnderruns
        self.watchdogEvents = watchdogEvents
        self.watchdogRecoveries = watchdogRecoveries
        self.footprintBytes = footprintBytes
        self.graphicsFootprintBytes = graphicsFootprintBytes
        self.heapLiveBytes = heapLiveBytes
        self.heapAllocatedBytes = heapAllocatedBytes
        self.purgeableLiveBytes = purgeableLiveBytes
        self.textureBytes = textureBytes
        self.decoderPoolBytes = decoderPoolBytes
        self.textCacheBytes = textCacheBytes
        self.readbackBytes = readbackBytes
        self.thermalState = thermalState
        self.memoryPressure = memoryPressure
        self.thumbnailCacheHitRate = thumbnailCacheHitRate
    }

    /// Spec 4 §13 — the figure the memory threshold judges: the footprint less
    /// its graphics-tagged part.
    public var judgedFootprintBytes: Int64 { max(0, footprintBytes - graphicsFootprintBytes) }
}
