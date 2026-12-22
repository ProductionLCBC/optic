import XCTest
@testable import OEngine

/// Spec 4 §16, Frame selection — "A scripted queue with jittered presentation
/// times yields the right frame per tick and counts repeats correctly".
final class FrameQueueTests: XCTestCase {
    func frame(_ ms: Double) -> DecodedFrame {
        DecodedFrame(presentationMs: ms, durationMs: 33.3, layout: .nv12)
    }

    /// Spec 4 §6 as corrected 2026-12-15 — "It counts that as a repeat only
    /// when the frame is late": frame 31 runs to 64.3, but frame 68 is decoded
    /// and its time has not come at 66.7, so the jitter holds it, uncounted.
    func test_newestFrameAtOrBeforeMediaTimeAndHolds() {
        let queue = FrameQueue(capacity: 6)
        for ms in [0, 31, 68, 99] { queue.push(frame(Double(ms))) }
        var picked = PickedFrame()
        var results: [(PickResult, Double)] = []
        for t in [0.0, 16.7, 33.3, 50, 66.7, 83.3, 100] {
            let r = queue.pick(mediaTimeMs: t, into: &picked)
            results.append((r, picked.presentationMs))
        }
        XCTAssertEqual(results.map(\.0), [.frame, .held, .frame, .held, .held, .frame, .frame])
        XCTAssertEqual(results.map(\.1), [0, 0, 31, 31, 31, 68, 99])
        XCTAssertEqual(queue.repeats, 0, "no frame was late")
    }

    /// "when no frame after the one shown is decoded, though the one shown has
    /// run its duration by the media time": counted on every tick it stays late.
    func test_aLateFrameCountsARepeatOnEveryTickItIsLate() {
        let queue = FrameQueue(capacity: 6)
        queue.push(DecodedFrame(presentationMs: 0, durationMs: 33.3, layout: .nv12))
        queue.push(DecodedFrame(presentationMs: 33.3, durationMs: 33.3, layout: .nv12))
        var picked = PickedFrame()
        let results = [0.0, 16.7, 33.3, 50, 66.7, 83.3].map { queue.pick(mediaTimeMs: $0, into: &picked) }
        XCTAssertEqual(results, [.frame, .held, .frame, .held, .repeated, .repeated], "frame 66.6 was due at 66.7 and not decoded")
        XCTAssertEqual(queue.repeats, 2)
        XCTAssertEqual(picked.presentationMs, 33.3, "the previous frame shows again")
        queue.push(DecodedFrame(presentationMs: 66.6, durationMs: 33.3, layout: .nv12))
        XCTAssertEqual(queue.pick(mediaTimeMs: 100, into: &picked), .frame)
        XCTAssertEqual(queue.repeats, 2)
    }

    /// "A frame shown on more than one tick because the clip's rate is slower
    /// than the tick's (a 30 fps clip on a 60 Hz tick shows each frame twice)
    /// ... is the clip's own cadence and not counted".
    func test_aSlowerClipsCadenceIsNotARepeat() {
        let queue = FrameQueue(capacity: 6)
        for index in 0..<5 { queue.push(DecodedFrame(presentationMs: Double(index) * 1000 / 30, durationMs: 1000.0 / 30, layout: .nv12)) }
        var picked = PickedFrame()
        let results = (0..<8).map { queue.pick(mediaTimeMs: Double($0) * 1000 / 60 + 0.5, into: &picked) }
        XCTAssertEqual(results, [.frame, .held, .frame, .held, .frame, .held, .frame, .held])
        XCTAssertEqual(queue.repeats, 0)
    }

    /// "... or because the clip has ended or is paused".
    func test_anEndedOrPausedClipHoldsWithoutCounting() {
        let queue = FrameQueue(capacity: 6)
        queue.push(DecodedFrame(presentationMs: 0, durationMs: 33.3, layout: .nv12))
        queue.push(DecodedFrame(presentationMs: 33.3, durationMs: 33.3, layout: .nv12))
        var picked = PickedFrame()
        XCTAssertEqual(queue.pick(mediaTimeMs: 40, into: &picked), .frame)
        XCTAssertEqual(queue.pick(mediaTimeMs: 40, into: &picked), .held, "paused: the media time stands still")
        queue.markEnded()
        XCTAssertEqual(queue.pick(mediaTimeMs: 100, into: &picked), .held, "the last frame of an ended clip holds")
        XCTAssertEqual(queue.pick(mediaTimeMs: 5000, into: &picked), .held)
        XCTAssertEqual(queue.repeats, 0)
    }

    /// A frame whose duration the file doesn't give can't make the next one
    /// due, so it never counts as late.
    func test_aFrameOfUnknownDurationIsNeverLate() {
        let queue = FrameQueue(capacity: 6)
        queue.push(DecodedFrame(presentationMs: 0, durationMs: 0, layout: .nv12))
        var picked = PickedFrame()
        XCTAssertEqual(queue.pick(mediaTimeMs: 0, into: &picked), .frame)
        XCTAssertEqual(queue.pick(mediaTimeMs: 100, into: &picked), .held)
        XCTAssertEqual(queue.repeats, 0)
    }

    func test_nothingBeforeTheFirstFrameAndNothingWhenEmpty() {
        let queue = FrameQueue(capacity: 4)
        var picked = PickedFrame()
        XCTAssertEqual(queue.pick(mediaTimeMs: 10, into: &picked), .nothing)
        queue.push(frame(50))
        XCTAssertEqual(queue.pick(mediaTimeMs: 10, into: &picked), .nothing, "no frame at or before 10 yet, and nothing displayed")
        XCTAssertEqual(queue.pick(mediaTimeMs: 50, into: &picked), .frame)
        XCTAssertEqual(queue.pick(mediaTimeMs: 10, into: &picked), .held, "once something is displayed, it holds; before its own time it isn't late")
    }

    func test_fullQueueRefusesUntilTheConsumerMovesOn() {
        let queue = FrameQueue(capacity: 3)
        XCTAssertTrue(queue.push(frame(0)))
        XCTAssertTrue(queue.push(frame(33)))
        XCTAssertTrue(queue.push(frame(66)))
        XCTAssertFalse(queue.push(frame(99)), "three slots hold three frames")
        XCTAssertEqual(queue.depth, 3)
        var picked = PickedFrame()
        XCTAssertEqual(queue.pick(mediaTimeMs: 40, into: &picked), .frame)
        XCTAssertEqual(picked.presentationMs, 33)
        XCTAssertTrue(queue.hasRoom, "the frame before the displayed one can be reused")
        XCTAssertTrue(queue.push(frame(99)))
        XCTAssertEqual(queue.depth, 2, "66 and 99 are ahead of the displayed 33")
    }

    func test_skippingAheadReleasesOlderFrames() {
        let queue = FrameQueue(capacity: 4)
        for ms in [0, 33, 66, 99] { queue.push(frame(Double(ms))) }
        var picked = PickedFrame()
        XCTAssertEqual(queue.pick(mediaTimeMs: 1000, into: &picked), .frame)
        XCTAssertEqual(picked.presentationMs, 99, "the newest frame at or before the media time, skipping the rest")
        XCTAssertEqual(queue.depth, 0)
        XCTAssertTrue(queue.hasRoom)
    }

    func test_flushAndEnd() {
        let queue = FrameQueue(capacity: 4)
        queue.push(frame(0))
        var picked = PickedFrame()
        XCTAssertEqual(queue.pick(mediaTimeMs: 0, into: &picked), .frame)
        queue.markEnded()
        XCTAssertTrue(queue.isEnded)
        queue.flush()
        XCTAssertFalse(queue.isEnded)
        XCTAssertEqual(queue.depth, 0)
        XCTAssertEqual(queue.pick(mediaTimeMs: 0, into: &picked), .nothing, "after a flush nothing is displayed")
    }
}
