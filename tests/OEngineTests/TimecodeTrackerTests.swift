import XCTest
import OCore
@testable import OEngine

/// Spec 12 §3, "LTC, and when it counts" — which frames count, what is a
/// jump, and when timecode has stopped; §11 — "A jump in mid-frame, a damaged
/// frame, dropouts on each side of half a second, the same label repeated,
/// labels running backward, a speed 1% off."
final class TimecodeTrackerTests: XCTestCase {
    typealias Event = TimecodeTracker.Event

    /// Hands a tracker frames as a source would, a tick of its control thread after every few milliseconds.
    private struct Rig {
        var tracker = TimecodeTracker(pace: .ltc)
        var now: Int64 = 1_000_000_000
        var events: [Event] = []

        mutating func send(_ frame: TimecodeFrame) {
            events += tracker.take(frame)
        }

        /// `count` frames from `label` at `rate`, each handed over a frame after it began, `speed` times as fast.
        mutating func run(_ count: Int, from label: TimecodeLabel, at rate: TimecodeRate, speed: Double = 1, jitter: (Int) -> Int64 = { _ in 0 }) {
            let first = label.count(at: rate), start = now
            for n in 0..<count {
                let at = start + Int64(Double(rate.nanoseconds(frames: n)) / speed)
                send(TimecodeFrame(label: TimecodeLabel(count: first + n, at: rate), drop: rate.drop, hostNs: at + jitter(n)))
                now = start + Int64(Double(rate.nanoseconds(frames: n + 1)) / speed)
                check()
            }
        }

        mutating func check() {
            if let event = tracker.check(at: now) { events.append(event) }
        }

        /// Nothing for so long, the control thread looking at every tick.
        mutating func quiet(ms: Int) {
            let until = now + Int64(ms) * 1_000_000
            while now < until {
                now = min(until, now + 16_666_667)
                check()
            }
        }

        mutating func taken() -> [Event] {
            defer { events = [] }
            return events
        }
    }

    private func label(_ text: String) -> TimecodeLabel { TimecodeLabel(text) ?? .zero }

    private func names(_ events: [Event]) -> [String] {
        events.map { event in
            switch event {
            case .started(let r): return "started \(r.label) \(r.rate.name)"
            case .jumped(let r, let by): return "jumped to \(r.label) by \(Int((Double(by) / 1e6).rounded()))"
            case .changedRate(let r, let from): return "\(from.name) to \(r.rate.name)"
            case .stopped(let r): return "stopped \(r.label)"
            }
        }
    }

    // MARK: - Running

    /// "LTC counts from its second frame" (Spec 12 §5), each of the seven kinds told by its length and its flag.
    func test_itRunsFromTheSecondFrameAtEachRate() {
        for rate in TimecodeRate.allCases {
            var rig = Rig()
            let start = label("01:00:58:00")
            rig.run(1, from: start, at: rate)
            XCTAssertNil(rig.tracker.reading, rate.name)
            rig.run(4 * rate.labelsPerSecond, from: start.next(at: rate), at: rate)
            XCTAssertEqual(names(rig.taken()), ["started \(TimecodeLabel(count: start.count(at: rate) + 1, at: rate)) \(rate.name)"], rate.name)
            XCTAssertEqual(rig.tracker.reading?.rate, rate)
            XCTAssertEqual(rig.tracker.reading?.label, TimecodeLabel(count: start.count(at: rate) + 4 * rate.labelsPerSecond, at: rate), "over the minute's edge")
            XCTAssertTrue(rig.tracker.isRunning)
        }
    }

    /// The flag alone tells nothing where there are not thirty labels a second.
    func test_aDropFrameFlagOn25MeansNothing() {
        var rig = Rig()
        for n in 0..<3 {
            rig.send(TimecodeFrame(label: TimecodeLabel(count: 100 + n, at: .fps25), drop: true, hostNs: Int64(n) * 40_000_000))
        }
        XCTAssertEqual(rig.tracker.reading?.rate, .fps25)
    }

    /// Moments out by a tenth of a millisecond, as a real interface's may be: nothing stops, jumps or flips its rate.
    func test_jitterMovesNothing() {
        for rate in TimecodeRate.allCases {
            var rig = Rig()
            rig.run(20 * rate.labelsPerSecond, from: label("01:00:00:00"), at: rate, jitter: { Int64($0 % 7 - 3) * 25_000 })
            XCTAssertEqual(rig.taken().count, 1, "\(rate.name): started, and nothing after")
            XCTAssertEqual(rig.tracker.reading?.rate, rate, rate.name)
        }
    }

    func test_midnight() {
        var rig = Rig()
        rig.run(100, from: label("23:59:58:00"), at: .fps25)
        XCTAssertEqual(names(rig.taken()), ["started 23:59:58:01 25"])
        XCTAssertEqual(rig.tracker.reading?.label, label("00:00:01:24"))
    }

    // MARK: - Jumps

    /// "A frame that doesn't follow the last one counts only when the next follows it."
    func test_aJumpCountsFromItsSecondFrame() {
        var rig = Rig()
        rig.run(50, from: label("01:00:00:00"), at: .fps25)
        _ = rig.taken()
        rig.run(1, from: label("01:02:10:00"), at: .fps25)
        XCTAssertEqual(rig.tracker.reading?.label, label("01:00:01:24"), "the first frame after a jump moves nothing")
        rig.run(10, from: label("01:02:10:01"), at: .fps25)
        XCTAssertEqual(names(rig.taken()), ["jumped to 01:02:10:01 by 128000"])
        rig.run(10, from: label("01:00:00:00"), at: .fps25)
        XCTAssertEqual(names(rig.taken()), ["jumped to 01:00:00:01 by -130440"], "back, from 01:02:10:12, where it was by then")
    }

    /// "so one damaged frame moves nothing".
    func test_aDamagedFrameMovesNothing() {
        var rig = Rig()
        rig.run(25, from: label("01:00:00:00"), at: .fps25)
        rig.run(1, from: label("17:43:02:11"), at: .fps25)
        rig.run(25, from: label("01:00:01:01"), at: .fps25)
        XCTAssertEqual(names(rig.taken()), ["started 01:00:00:01 25"])
        XCTAssertEqual(rig.tracker.reading?.label, label("01:00:02:00"))
    }

    func test_aNewRateIsSaid() {
        var rig = Rig()
        rig.run(50, from: label("01:00:00:00"), at: .fps25)
        rig.run(60, from: label("02:00:00:00"), at: .fps2997Drop)
        XCTAssertEqual(names(rig.taken()).dropFirst().map { $0 }.first, "25 to 29.97df")
        XCTAssertEqual(rig.tracker.reading?.rate, .fps2997Drop)
        XCTAssertTrue(rig.tracker.isRunning)
    }

    // MARK: - Dropouts and stops

    /// "A dropout of less than half a second is ridden through: timecode now goes on from the last reading."
    func test_aShortDropoutIsRiddenThrough() {
        for rate in TimecodeRate.allCases {
            for gap in [1, 5, rate.labelsPerSecond * 48 / 100] {
                var rig = Rig()
                let start = label("01:00:00:00")
                rig.run(30, from: start, at: rate)
                rig.now += rate.nanoseconds(frames: gap) - 1
                rig.check()
                XCTAssertTrue(rig.tracker.isRunning)
                rig.now += 1
                rig.run(30, from: TimecodeLabel(count: start.count(at: rate) + 30 + gap, at: rate), at: rate)
                XCTAssertEqual(rig.taken().count, 1, "\(rate.name), \(gap) frames: started once, and nothing after")
            }
        }
    }

    /// "Stopped. Half a second with no good frame", its last label kept; then two frames start it again.
    func test_aLongDropoutStopsIt() {
        var rig = Rig()
        rig.run(50, from: label("01:00:00:00"), at: .fps25)
        _ = rig.taken()
        rig.quiet(ms: 530)
        XCTAssertTrue(rig.tracker.isRunning, "the next good frame may still be on its way")
        rig.quiet(ms: 60)
        XCTAssertEqual(names(rig.taken()), ["stopped 01:00:01:24"])
        XCTAssertFalse(rig.tracker.isRunning)
        XCTAssertEqual(rig.tracker.reading?.label, label("01:00:01:24"))
        rig.quiet(ms: 5000)
        XCTAssertEqual(rig.taken(), [], "said once")
        rig.run(1, from: label("01:00:07:15"), at: .fps25)
        XCTAssertFalse(rig.tracker.isRunning, "one frame isn't two in a row")
        rig.run(1, from: label("01:00:07:16"), at: .fps25)
        XCTAssertEqual(names(rig.taken()), ["started 01:00:07:16 25"])
    }

    /// "the same label over and over", as a paused deck sends it.
    func test_theSameLabelOverAndOverIsAStop() {
        var rig = Rig()
        rig.run(50, from: label("01:00:00:00"), at: .fps30)
        _ = rig.taken()
        for _ in 0..<30 { rig.run(1, from: label("01:00:01:19"), at: .fps30) }
        XCTAssertEqual(names(rig.taken()), ["stopped 01:00:01:19"])
    }

    func test_labelsRunningBackwardAreAStop() {
        var rig = Rig()
        rig.run(50, from: label("01:00:10:00"), at: .fps25)
        _ = rig.taken()
        for n in 0..<50 { rig.run(1, from: TimecodeLabel(count: label("01:00:11:20").count(at: .fps25) - n, at: .fps25), at: .fps25) }
        XCTAssertEqual(names(rig.taken()), ["stopped 01:00:11:24"])
    }

    /// "or a speed that isn't standard": 1% off, and a third of one.
    func test_aSpeedThatIsntStandardIsAStop() {
        for speed in [0.99, 1.01, 0.996, 1.004, 0.5, 2] {
            for rate in [TimecodeRate.fps24, .fps25, .fps2997Drop] {
                var rig = Rig()
                rig.run(3 * rate.labelsPerSecond, from: label("01:00:00:00"), at: rate, speed: speed)
                XCTAssertFalse(rig.tracker.isRunning, "\(rate.name) at \(speed)")
                rig = Rig()
                rig.run(60, from: label("01:00:00:00"), at: rate)
                rig.run(3 * rate.labelsPerSecond, from: TimecodeLabel(count: label("01:00:00:00").count(at: rate) + 60, at: rate), at: rate, speed: speed)
                XCTAssertFalse(rig.tracker.isRunning, "\(rate.name), its speed changed to \(speed)")
                XCTAssertEqual(rig.taken().filter { if case .started = $0 { return true } else { return false } }.count, 1, "\(rate.name) at \(speed)")
            }
        }
    }

    /// Within a fifth of a percent it runs on.
    func test_aSpeedNearEnoughRuns() {
        for speed in [0.9985, 1.0015] {
            var rig = Rig()
            rig.run(10 * 25, from: label("01:00:00:00"), at: .fps25, speed: speed)
            XCTAssertTrue(rig.tracker.isRunning, "\(speed)")
            XCTAssertEqual(rig.taken().count, 1)
        }
    }

    /// Frames in no order at all, a thousand of them: nothing runs, and nothing traps.
    func test_junkIsNothing() {
        var rig = Rig()
        var seed: UInt64 = 7
        func next(_ n: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(seed >> 33) % n
        }
        for _ in 0..<1000 {
            rig.now += Int64(next(50_000_000))
            rig.send(TimecodeFrame(label: TimecodeLabel(count: next(2_000_000), at: .fps25), drop: next(2) == 0, hostNs: rig.now - Int64(next(90_000_000))))
            rig.check()
        }
        XCTAssertFalse(rig.tracker.isRunning)
    }

    // MARK: - The mailbox

    func test_theMailboxKeepsOrderAndDropsWhatWontFit() {
        let box = TimecodeMailbox()
        XCTAssertNil(box.take())
        XCTAssertEqual(box.standing, .opening)
        XCTAssertNil(box.levelDb)
        for n in 0..<TimecodeMailbox.capacity + 3 {
            XCTAssertEqual(box.post(TimecodeFrame(label: .zero, drop: false, hostNs: Int64(n))), n < TimecodeMailbox.capacity)
        }
        for n in 0..<TimecodeMailbox.capacity { XCTAssertEqual(box.take()?.hostNs, Int64(n)) }
        XCTAssertNil(box.take())
        box.post(standing: .absent)
        box.post(levelDb: -12.5)
        XCTAssertEqual(box.standing, .absent)
        XCTAssertEqual(box.levelDb, -12.5)
        box.post(levelDb: nil)
        XCTAssertNil(box.levelDb)
    }

    /// One thread posting while another takes: every frame once, in order.
    func test_theMailboxAcrossTwoThreads() {
        let box = TimecodeMailbox()
        let total = 20_000
        let poster = Thread {
            var n = 0
            while n < total { if box.post(TimecodeFrame(label: .zero, drop: false, hostNs: Int64(n))) { n += 1 } }
        }
        poster.start()
        var expected: Int64 = 0
        let until = Date().addingTimeInterval(20)
        while expected < total, Date() < until {
            guard let frame = box.take() else { continue }
            guard frame.hostNs == expected else { return XCTFail("\(frame.hostNs) for \(expected)") }
            expected += 1
        }
        XCTAssertEqual(expected, Int64(total))
    }
}
