// OEngine — Spec 4 §11, "a lock-free ring of about 200 ms per instance".

import Foundation
import Synchronization

/// Spec 4 §11 — the per-instance sample ring: interleaved float frames,
/// written by the instance's decode thread, read by the device callback.
/// Single producer, single consumer, no lock; the consumer allocates nothing.
public final class AudioRing: @unchecked Sendable {
    public let channels: Int
    public let capacityFrames: Int
    private let samples: UnsafeMutablePointer<Float>
    private let head = Atomic<Int64>(0)   // frames written
    private let tail = Atomic<Int64>(0)   // frames read
    private let ended = Atomic<Bool>(false)
    /// Spec 4 §6 as corrected 2026-12-08 (Area 27), Loops — the frame the sound ends at, short of what is written: the
    /// next pass's samples already in the ring when a loop became Hold or Clear before its out-point was heard.
    private let limit = Atomic<Int64>(Int64.max)

    public init(channels: Int, capacityFrames: Int = 12_000) {
        self.channels = max(1, channels)
        self.capacityFrames = max(64, capacityFrames)
        samples = UnsafeMutablePointer<Float>.allocate(capacity: self.capacityFrames * self.channels)
        samples.initialize(repeating: 0, count: self.capacityFrames * self.channels)
    }

    deinit {
        samples.deallocate()
    }

    public var framesAvailable: Int {
        Int(max(0, min(head.load(ordering: .acquiring), limit.load(ordering: .acquiring)) - tail.load(ordering: .relaxed)))
    }
    public var framesFree: Int { capacityFrames - Int(head.load(ordering: .relaxed) - tail.load(ordering: .acquiring)) }
    public var isEnded: Bool { ended.load(ordering: .acquiring) }

    /// Producer: append interleaved frames; returns how many fit.
    @discardableResult
    public func write(_ frames: UnsafeBufferPointer<Float>) -> Int {
        let count = min(frames.count / channels, framesFree)
        guard count > 0, let base = frames.baseAddress else { return 0 }
        let h = head.load(ordering: .relaxed)
        for i in 0..<count {
            let slot = Int((h + Int64(i)) % Int64(capacityFrames))
            for c in 0..<channels { samples[slot * channels + c] = base[i * channels + c] }
        }
        head.store(h + Int64(count), ordering: .releasing)
        return count
    }

    public func write(_ frames: [Float]) -> Int {
        frames.withUnsafeBufferPointer { write($0) }
    }

    /// Consumer: one frame, or silence and false when the ring is empty.
    @inline(__always)
    public func readFrame(into out: UnsafeMutablePointer<Float>) -> Bool {
        let t = tail.load(ordering: .relaxed)
        guard t < head.load(ordering: .acquiring), t < limit.load(ordering: .acquiring) else {
            for c in 0..<channels { out[c] = 0 }
            return false
        }
        let slot = Int(t % Int64(capacityFrames))
        for c in 0..<channels { out[c] = samples[slot * channels + c] }
        tail.store(t + 1, ordering: .releasing)
        return true
    }

    /// Consumer: skip frames without reading them.
    public func skip(frames: Int) {
        let t = tail.load(ordering: .relaxed)
        let h = min(head.load(ordering: .acquiring), limit.load(ordering: .acquiring))
        tail.store(max(t, min(h, t + Int64(frames))), ordering: .releasing)
    }

    public func markEnded() { ended.store(true, ordering: .releasing) }
    /// Spec 4 §6 as corrected 2026-12-08 (Area 27), Loops — Hold to Loop after the reader's end: samples come again.
    public func resume() { ended.store(false, ordering: .releasing) }

    /// Spec 4 §6 as corrected 2026-12-08 (Area 27), Loops — producer side: the sound ends at `frame` (a pass's end),
    /// whatever was written after it. A frame the consumer has passed ends it where it is.
    public func end(atFrame frame: Int64) {
        limit.store(frame, ordering: .releasing)
        ended.store(true, ordering: .releasing)
    }

    /// Producer side: Hold to Loop again before the end was heard: what was written after it plays on.
    public func lift() {
        limit.store(Int64.max, ordering: .releasing)
        ended.store(false, ordering: .releasing)
    }

    /// Spec 13 §9 — producer side: takes back what was written from `frame` on
    /// and not heard yet, so something else can be written there: an audio
    /// set's song moved to, or its end action changed close to its seam. The
    /// frame writing goes on from: `frame`, or where the consumer has got to
    /// when it was past that already. `keeping` is given what stood there.
    ///
    /// The limit goes down first, so the consumer stops short of `frame` while
    /// the count of what is written follows it; what is taken back is then
    /// never read again. `frame` is chosen far enough ahead that the consumer
    /// doesn't come to it meanwhile; one that does hears silence, never a
    /// frame half written.
    @discardableResult
    public func takeBack(toFrame frame: Int64, keeping count: Int = 0, _ body: (UnsafeBufferPointer<Float>) -> Void = { _ in }) -> Int64 {
        let h = head.load(ordering: .relaxed)
        guard frame < h else { return h }
        limit.store(frame, ordering: .sequentiallyConsistent)
        var at = max(frame, tail.load(ordering: .sequentiallyConsistent))
        guard at < h else {
            limit.store(Int64.max, ordering: .sequentiallyConsistent)
            return h
        }
        if count > 0 {
            let kept = Int(min(Int64(count), h - at))
            var old = [Float](repeating: 0, count: kept * channels)
            for i in 0..<kept {
                let slot = Int((at + Int64(i)) % Int64(capacityFrames))
                for c in 0..<channels { old[i * channels + c] = samples[slot * channels + c] }
            }
            old.withUnsafeBufferPointer(body)
        }
        head.store(at, ordering: .sequentiallyConsistent)
        // The consumer was one frame into its check as the limit came down: the count follows it, and that frame was whole.
        let now = tail.load(ordering: .sequentiallyConsistent)
        if now > at {
            at = now
            head.store(at, ordering: .sequentiallyConsistent)
        }
        limit.store(Int64.max, ordering: .sequentiallyConsistent)
        return at
    }

    /// Producer side: drop everything (Spec 4 §11, "stop flushes the ring").
    public func flush() {
        let h = head.load(ordering: .relaxed)
        tail.store(h, ordering: .releasing)
        limit.store(Int64.max, ordering: .releasing)
        ended.store(false, ordering: .relaxed)
    }

    public var framesRead: Int64 { tail.load(ordering: .relaxed) }
    /// Producer side: the frames written so far.
    public var framesWritten: Int64 { head.load(ordering: .relaxed) }
}
