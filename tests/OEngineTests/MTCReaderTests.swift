import XCTest
import OCore
@testable import OEngine

/// MIDI timecode as a console sends it, for the tests: its quarter-frames and full frames as the words CoreMIDI hands over.
struct MTCMessages {
    /// The two bits an MTC message names its rate by: 24, 25, 29.97 drop-frame, 30.
    static func bits(_ rate: TimecodeRate) -> Int {
        switch rate {
        case .fps23976, .fps24: return 0
        case .fps25: return 1
        case .fps2997Drop, .fps30Drop: return 2
        case .fps2997, .fps30: return 3
        }
    }

    /// One quarter-frame of the position at `label`, `piece` 0 to 7, as a MIDI 1.0 system message (one word).
    static func quarter(_ label: TimecodeLabel, _ piece: Int, at rate: TimecodeRate) -> UInt32 {
        let fields = [label.frames & 15, label.frames >> 4, label.seconds & 15, label.seconds >> 4, label.minutes & 15, label.minutes >> 4,
                      label.hours & 15, label.hours >> 4 | bits(rate) << 1]
        return 0x1000_0000 | 0xF1 << 16 | UInt32(piece << 4 | fields[piece]) << 8
    }

    /// A full-frame message, `F0 7F 7F 01 01 hh mm ss ff F7`, as the two packets its eight bytes take.
    static func full(_ label: TimecodeLabel, at rate: TimecodeRate) -> [UInt32] {
        let hours = UInt32(label.hours | bits(rate) << 5)
        return [0x3016_7F7F, 0x0101_0000 | hours << 8 | UInt32(label.minutes), 0x3032_0000 | UInt32(label.seconds) << 8 | UInt32(label.frames), 0]
    }
}

/// Spec 12 §3, "MTC" — what the messages say, one position at a time.
final class MTCReaderTests: XCTestCase {
    private func label(_ text: String) -> TimecodeLabel { TimecodeLabel(text) ?? .zero }

    /// The positions read from `count` quarter-frames of timecode running from `start`; `stray` is how late each message comes.
    private func read(_ reader: inout MTCReader, from start: TimecodeLabel, at rate: TimecodeRate, quarters: Range<Int>, startNs: Int64 = 1_000_000_000,
                      stray: (Int) -> Int64 = { _ in 0 }) -> [TimecodeFrame] {
        let first = start.count(at: rate), frame = Double(rate.nanoseconds(frames: 1000)) / 1000
        return quarters.compactMap { n in
            let position = TimecodeLabel(count: first + n / 8 * 2, at: rate)
            return reader.take(MTCMessages.quarter(position, n % 8, at: rate), at: startNs + Int64(Double(n) * frame / 4) + stray(n))
        }
    }

    /// "A position takes eight quarter-frame messages, two frames of time, to arrive, and its label is the one that was current
    /// at the first of them; the reading says so."
    func test_eachPositionIsTheLabelAtItsFirstMessage() {
        for rate in TimecodeRate.allCases {
            var reader = MTCReader()
            let start = label("01:00:58:00")
            let frames = read(&reader, from: start, at: rate, quarters: 0..<8 * 100)
            XCTAssertEqual(frames.count, 100, rate.name)
            for (n, frame) in frames.enumerated() {
                XCTAssertEqual(frame.label, TimecodeLabel(count: start.count(at: rate) + 2 * n, at: rate), rate.name)
                XCTAssertEqual(frame.drop, rate.drop)
                XCTAssertEqual(frame.labelsPerSecond, rate.labelsPerSecond)
                XCTAssertLessThan(abs(frame.hostNs - (1_000_000_000 + rate.nanoseconds(frames: 2 * n))), 100_000, "\(rate.name): the moment the label began")
            }
        }
    }

    /// "MIDI's messages come some milliseconds early or late, so a reading's moment is worked out from all eight".
    func test_aLateMessageMovesTheMomentLittle() {
        var reader = MTCReader()
        let frames = read(&reader, from: label("01:00:00:00"), at: .fps25, quarters: 0..<8, stray: { $0 == 0 ? 4_000_000 : 0 })
        XCTAssertEqual(frames.first.map { $0.hostNs - 1_000_000_000 } ?? 0, 500_000, accuracy: 1_000, "an eighth of it")
    }

    /// "A position missing one of its eight, or with them out of order, as when a source winds back, says nothing."
    func test_whatIsntWholeSaysNothing() {
        for missing in 0..<8 {
            var reader = MTCReader()
            var frames: [TimecodeFrame] = []
            for n in 0..<24 where n != 8 + missing {
                let at = TimecodeLabel(count: 90_000 + n / 8 * 2, at: .fps25)
                if let frame = reader.take(MTCMessages.quarter(at, n % 8, at: .fps25), at: Int64(n) * 10_000_000) { frames.append(frame) }
            }
            XCTAssertEqual(frames.map(\.label), [TimecodeLabel(count: 90_000, at: .fps25), TimecodeLabel(count: 90_004, at: .fps25)], "without \(missing)")
        }
        // Winding back, the eight come from the last to the first.
        var reader = MTCReader()
        for n in 0..<80 {
            let at = TimecodeLabel(count: 90_000 - n / 8 * 2, at: .fps25)
            XCTAssertNil(reader.take(MTCMessages.quarter(at, 7 - n % 8, at: .fps25), at: Int64(n) * 10_000_000))
        }
    }

    /// Joined in the middle of a position, it waits for the next one's first message.
    func test_joinedInTheMiddle() {
        var reader = MTCReader()
        XCTAssertEqual(read(&reader, from: label("01:00:00:00"), at: .fps25, quarters: 3..<24).map(\.label), [label("01:00:00:02"), label("01:00:00:04")])
    }

    /// Stopped in the middle of a position and started elsewhere: the two halves are never read as one label.
    func test_twoHalvesAreNeverOne() {
        var reader = MTCReader()
        XCTAssertEqual(read(&reader, from: label("01:00:00:00"), at: .fps25, quarters: 0..<4), [])
        XCTAssertEqual(read(&reader, from: label("02:30:00:00"), at: .fps25, quarters: 4..<16, startNs: 3_000_000_000).map(\.label), [label("02:30:00:02")])
    }

    /// "A full-frame message says where timecode will start."
    func test_aFullFrame() {
        for rate in [TimecodeRate.fps24, .fps25, .fps2997Drop, .fps30] {
            var reader = MTCReader()
            let words = MTCMessages.full(label("23:59:42:19"), at: rate)
            let read = words.compactMap { reader.take($0, at: 77) }
            XCTAssertEqual(read, [TimecodeFrame(label: label("23:59:42:19"), drop: rate.drop, hostNs: 77, labelsPerSecond: rate.labelsPerSecond, isLocate: true)], rate.name)
        }
    }

    /// Notes, clocks, other machines' messages and labels no rate has, among the timecode: only the timecode is read.
    func test_whatIsntTimecodeIsPassedOver() {
        var reader = MTCReader()
        let others: [UInt32] = [0x2090_3C7F, 0x1000_0000 | 0xF8 << 16, 0x1000_0000 | 0xFE << 16,   // a note, a clock, active sensing
                                0x3016_7F7F, 0x0602_0000, 0x3000_0000, 0,                           // a transport message, left unfinished; an empty one
                                0x4090_3C00, 0xF1F1_F1F1, 0x5000_0000, 0xF100_0000, 1, 2]           // MIDI 2.0's, whose data looks like F1
        var frames: [TimecodeFrame] = []
        for n in 0..<16 {
            for word in others { XCTAssertNil(reader.take(word, at: 0)) }
            let at = TimecodeLabel(count: 90_000 + n / 8 * 2, at: .fps25)
            if let frame = reader.take(MTCMessages.quarter(at, n % 8, at: .fps25), at: Int64(n) * 10_000_000) { frames.append(frame) }
        }
        XCTAssertEqual(frames.map(\.label), [TimecodeLabel(count: 90_000, at: .fps25), TimecodeLabel(count: 90_002, at: .fps25)])
        // Seconds 61, and frame 24 of 24.
        for (piece, value) in [(0, 0), (1, 0), (2, 13), (3, 3), (4, 0), (5, 0), (6, 1), (7, 0)] {
            XCTAssertNil(reader.take(0x10F1_0000 | UInt32(piece << 4 | value) << 8, at: Int64(piece) * 10_000_000))
        }
        for (piece, value) in [(0, 8), (1, 1), (2, 0), (3, 0), (4, 0), (5, 0), (6, 1), (7, 0)] {
            XCTAssertNil(reader.take(0x10F1_0000 | UInt32(piece << 4 | value) << 8, at: Int64(piece) * 10_000_000))
        }
    }

    /// Any words at all: nothing traps, and what is read is a label.
    func test_junk() {
        var reader = MTCReader(), seed: UInt64 = 11
        for n in 0..<200_000 {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            var word = UInt32(truncatingIfNeeded: seed >> 32)
            if n % 3 == 0 { word = 0x10F1_0000 | word & 0x7F00 }
            _ = reader.take(word, at: Int64(truncatingIfNeeded: seed))
        }
    }
}

/// Spec 12 §3, "MTC" — the one rule, over positions two frames apart whose moments stray.
final class MTCTrackerTests: XCTestCase {
    typealias Event = TimecodeTracker.Event

    private func label(_ text: String) -> TimecodeLabel { TimecodeLabel(text) ?? .zero }

    /// Timecode through the reader and the rule, as the engine has them.
    private struct Rig {
        var reader = MTCReader(), tracker = TimecodeTracker(pace: .mtc)
        var now: Int64 = 1_000_000_000
        var events: [Event] = []
        /// When each rate was first the reading's.
        var rates: [(rate: TimecodeRate, at: Int64)] = []

        /// `seconds` of timecode from `label`; `stray` gives when a message sent at a moment comes.
        mutating func run(_ seconds: Double, from label: TimecodeLabel, at rate: TimecodeRate, speed: Double = 1, stray: (Int64) -> Int64 = { $0 }) {
            let first = label.count(at: rate), start = now, frame = Double(rate.nanoseconds(frames: 1000)) / 1000 / speed
            let quarters = Int(seconds * 1e9 / frame) / 2 * 8
            for n in 0..<quarters {
                let sent = start + Int64(Double(n) * frame / 4)
                now = max(now, stray(sent))
                let position = TimecodeLabel(count: first + n / 8 * 2, at: rate)
                if let read = reader.take(MTCMessages.quarter(position, n % 8, at: rate), at: now) { events += tracker.take(read) }
                if let event = tracker.check(at: now) { events.append(event) }
                if let rate = tracker.reading?.rate, rate != rates.last?.rate { rates.append((rate, now - start)) }
            }
            now = start + Int64(Double(quarters) * frame / 4)
        }

        mutating func quiet(ms: Int) {
            for _ in 0..<ms {
                now += 1_000_000
                if let event = tracker.check(at: now) { events.append(event) }
            }
        }
    }

    /// "what LTC knows in two frames MTC knows in two positions, four frames".
    func test_itRunsFromTheSecondPosition() {
        var rig = Rig()
        rig.run(2.0 / 25, from: label("01:00:00:00"), at: .fps25)
        XCTAssertFalse(rig.tracker.isRunning)
        rig.run(2.0 / 25, from: label("01:00:00:02"), at: .fps25)
        XCTAssertTrue(rig.tracker.isRunning)
        XCTAssertEqual(rig.tracker.reading?.label, label("01:00:00:02"))
        XCTAssertEqual(rig.tracker.reading?.label(at: rig.now), label("01:00:00:04"), "the two frames it took made up")
    }

    /// The rates its messages name count at once; the other three are told "well under a second from a source that times its
    /// messages exactly".
    func test_theRates() {
        for rate in TimecodeRate.allCases {
            var rig = Rig()
            rig.run(60, from: label("01:00:00:00"), at: rate)
            XCTAssertEqual(rig.tracker.reading?.rate, rate, rate.name)
            XCTAssertLessThanOrEqual(rig.rates.count, 2, rate.name)
            XCTAssertLessThan(rig.rates.last?.at ?? 0, 900_000_000, rate.name)
            XCTAssertEqual(rig.events.filter { if case .jumped = $0 { return true } else { return false } }.count, 0, rate.name)
        }
    }

    /// "some seconds from others": a USB interface's millisecond, a sequencer that sends once an audio buffer, and messages
    /// that stray at random. It settles once, on the right one, and never leaves it.
    func test_theRatesOfASourceThatStrays() {
        func buffered(_ ns: Double) -> (Int64) -> Int64 { { Int64((Double($0) / ns).rounded(.up) * ns) } }
        var seed: UInt64 = 3
        func random(_ most: Int64) -> (Int64) -> Int64 {
            { at in
                seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                return at + Int64(seed >> 33) % most
            }
        }
        let ways: [(String, (Int64) -> Int64)] = [
            ("a millisecond", buffered(1_000_000)), ("256 at 48 kHz", buffered(256e9 / 48_000)), ("512 at 48 kHz", buffered(512e9 / 48_000)),
            ("512 at 44.1 kHz", buffered(512e9 / 44_100)), ("1024 at 48 kHz", buffered(1024e9 / 48_000)), ("1 ms at random", random(1_000_000)),
            ("6 ms at random", random(6_000_000)),
        ]
        var took: [String] = []
        for (name, stray) in ways {
            for rate in TimecodeRate.allCases {
                var rig = Rig()
                rig.run(120, from: label("01:00:00:00"), at: rate, stray: stray)
                XCTAssertTrue(rig.tracker.isRunning, "\(rate.name), \(name)")
                XCTAssertEqual(rig.tracker.reading?.rate, rate, "\(rate.name), \(name)")
                XCTAssertLessThanOrEqual(rig.rates.count, 2, "\(rate.name), \(name): settled once")
                XCTAssertLessThan(rig.rates.last?.at ?? 0, 25_000_000_000, "\(rate.name), \(name)")
                took.append("\(name) \(rate.name) \(Double((rig.rates.last?.at ?? 0) / 100_000_000) / 10) s")
                XCTAssertEqual(rig.events.filter { if case .stopped = $0 { return true } else { return false } }.count, 0, "\(rate.name), \(name)")
                XCTAssertEqual(rig.events.filter { if case .jumped = $0 { return true } else { return false } }.count, 0, "\(rate.name), \(name)")
            }
        }
        if ProcessInfo.processInfo.environment["O_MTC_TIMES"] != nil { print(took.joined(separator: "\n")) }
    }

    /// "Until then the rate is the one timecode last ran at, if its messages name that one too".
    func test_afterAStopItIsTheRateItRanAt() {
        var rig = Rig()
        rig.run(3, from: label("01:00:00:00"), at: .fps2997)
        XCTAssertEqual(rig.tracker.reading?.rate, .fps2997)
        rig.quiet(ms: 2000)
        XCTAssertFalse(rig.tracker.isRunning)
        rig.run(4.0 / 29.97, from: label("02:00:00:00"), at: .fps2997)
        XCTAssertTrue(rig.tracker.isRunning)
        XCTAssertEqual(rig.tracker.reading?.rate, .fps2997, "though its messages say 30")
        rig.run(1, from: label("03:00:00:00"), at: .fps25)
        XCTAssertEqual(rig.tracker.reading?.rate, .fps25, "a rate they don't name is let go")
    }

    /// "the rules above for running, jumps, dropouts and stopping are the same."
    func test_jumpsDropoutsAndStops() {
        var rig = Rig()
        rig.run(2, from: label("01:00:00:00"), at: .fps25)
        rig.events = []
        rig.run(2.0 / 25, from: label("01:10:00:00"), at: .fps25)
        XCTAssertEqual(rig.events, [], "one position moves nothing")
        rig.run(1, from: label("01:10:00:02"), at: .fps25)
        guard case .jumped(let reading, _)? = rig.events.first, rig.events.count == 1 else { return XCTFail("\(rig.events)") }
        XCTAssertEqual(reading.label, label("01:10:00:02"))
        // Twelve frames gone, under half a second: ridden through.
        rig.events = []
        let on = TimecodeLabel(count: (rig.tracker.reading?.label.count(at: .fps25) ?? 0) + 2 + 12, at: .fps25)
        rig.quiet(ms: 480)
        rig.run(1, from: on, at: .fps25)
        XCTAssertEqual(rig.events, [])
        rig.quiet(ms: 700)
        guard case .stopped? = rig.events.first, rig.events.count == 1 else { return XCTFail("\(rig.events)") }
        XCTAssertFalse(rig.tracker.isRunning)
    }

    /// "or a speed that isn't standard".
    func test_aSpeedThatIsntStandardStops() {
        for speed in [0.5, 0.98, 1.02, 2] {
            var rig = Rig()
            rig.run(2, from: label("01:00:00:00"), at: .fps25)
            rig.run(12, from: TimecodeLabel(count: label("01:00:00:00").count(at: .fps25) + 50, at: .fps25), at: .fps25, speed: speed)
            XCTAssertFalse(rig.tracker.isRunning, "\(speed)")
        }
    }
}
