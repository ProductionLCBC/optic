import XCTest
@testable import OCore

/// Spec 12 §2 — "A label is a count of frames, by the drop-frame rule where
/// that is on. The distance between two labels is their difference in frames
/// times the real length of a frame at the rate being read ... A distance is
/// taken the short way round midnight." §11 — "Labels. Distances between
/// labels at every rate, drop-frame ones against a table, the short way round
/// midnight, and a frame number the rate doesn't have."
final class TimecodeLabelTests: XCTestCase {
    private func label(_ text: String, file: StaticString = #filePath, line: UInt = #line) throws -> TimecodeLabel {
        try XCTUnwrap(TimecodeLabel(text), text, file: file, line: line)
    }

    // MARK: - The seven kinds

    func test_theSevenKinds() {
        let rows: [(TimecodeRate, String, Int, Int, Bool, Int)] = [
            (.fps23976, "23.976", 24000, 1001, false, 24),
            (.fps24, "24", 24, 1, false, 24),
            (.fps25, "25", 25, 1, false, 25),
            (.fps2997, "29.97", 30000, 1001, false, 30),
            (.fps2997Drop, "29.97df", 30000, 1001, true, 30),
            (.fps30, "30", 30, 1, false, 30),
            (.fps30Drop, "30df", 30, 1, true, 30),
        ]
        XCTAssertEqual(rows.map(\.0), TimecodeRate.allCases)
        for (rate, name, num, den, drop, labels) in rows {
            XCTAssertEqual(rate.name, name)
            XCTAssertEqual(rate.rate, FrameRate(num: num, den: den), name)
            XCTAssertEqual(rate.drop, drop, name)
            XCTAssertEqual(rate.labelsPerSecond, labels, name)
            XCTAssertEqual(TimecodeRate(name: name), rate)
            XCTAssertEqual(TimecodeRate(name: name.uppercased()), rate, "case is ignored for keywords (Spec 2 §2)")
            XCTAssertEqual(TimecodeRate(rate: FrameRate(num: num, den: den), drop: drop), rate)
            XCTAssertEqual(TimecodeRate(rate: FrameRate(num: num * 2, den: den * 2), drop: drop), rate, "a rate not in its lowest terms is the same rate")
        }
    }

    func test_whatIsNotOneOfThem() {
        XCTAssertNil(TimecodeRate(rate: FrameRate(num: 60, den: 1), drop: false))
        XCTAssertNil(TimecodeRate(rate: FrameRate(num: 25, den: 1), drop: true), "only 29.97 and 30 have drop-frame")
        XCTAssertNil(TimecodeRate(rate: FrameRate(num: 24000, den: 1001), drop: true))
        XCTAssertNil(TimecodeRate(rate: FrameRate(num: 30, den: 0), drop: false))
        XCTAssertNil(TimecodeRate(name: "60"))
        XCTAssertNil(TimecodeRate(name: "25df"))
        XCTAssertNil(TimecodeRate(name: ""))
    }

    // MARK: - The text form (Spec 1 §5)

    func test_readsAndWritesItsText() throws {
        for text in ["00:00:00:00", "01:02:11:08", "23:59:59:29"] {
            XCTAssertEqual(try label(text).description, text)
        }
        let made = try XCTUnwrap(TimecodeLabel(hours: 1, minutes: 2, seconds: 11, frames: 8))
        XCTAssertEqual(made, try label("01:02:11:08"))
    }

    func test_refusesWhatIsNotALabel() {
        for text in ["", "1:02:11:08", "01:02:11", "01:02:11:08:00", "24:00:00:00", "01:60:00:00", "01:00:60:00", "01:00:00:30",
                     "01:02:11;08", "01:02:11:8", "-1:00:00:00", "aa:bb:cc:dd", "01:02:11:08 ", "٠١:٠٢:١١:٠٨"] {
            XCTAssertNil(TimecodeLabel(text), "\"\(text)\"")
        }
        XCTAssertNil(TimecodeLabel(hours: 24, minutes: 0, seconds: 0, frames: 0))
        XCTAssertNil(TimecodeLabel(hours: 0, minutes: 0, seconds: 0, frames: 30))
        XCTAssertNil(TimecodeLabel(hours: 0, minutes: 0, seconds: -1, frames: 0))
    }

    // MARK: - Counting

    func test_countsWithoutDropFrame() throws {
        XCTAssertEqual(try label("00:00:00:00").count(at: .fps25), 0)
        XCTAssertEqual(try label("00:00:01:00").count(at: .fps25), 25)
        XCTAssertEqual(try label("01:00:00:00").count(at: .fps24), 86_400)
        XCTAssertEqual(try label("01:00:00:00").count(at: .fps23976), 86_400, "23.976 counts as 24 does")
        XCTAssertEqual(try label("01:00:00:00").count(at: .fps30), 108_000)
        XCTAssertEqual(try label("23:59:59:24").count(at: .fps25), 2_159_999)
    }

    /// The drop-frame rule, against figures worked out by hand: two labels go
    /// at every minute but each tenth.
    func test_countsDropFrameAgainstATable() throws {
        let rows: [(String, Int)] = [
            ("00:00:00:00", 0), ("00:00:59:29", 1_799), ("00:01:00:02", 1_800), ("00:01:59:29", 3_597), ("00:02:00:02", 3_598),
            ("00:09:59:29", 17_981), ("00:10:00:00", 17_982), ("00:10:59:29", 19_781), ("00:11:00:02", 19_782), ("00:59:59:29", 107_891),
            ("01:00:00:00", 107_892), ("10:00:00:00", 1_078_920), ("23:59:59:29", 2_589_407),
        ]
        for rate in [TimecodeRate.fps2997Drop, .fps30Drop] {
            for (text, count) in rows {
                XCTAssertEqual(try label(text).count(at: rate), count, "\(text) at \(rate.name)")
                XCTAssertEqual(TimecodeLabel(count: count, at: rate).description, text, "\(count) at \(rate.name)")
            }
        }
    }

    func test_everyLabelOfADayCountsOnce() {
        for rate in TimecodeRate.allCases {
            var walked = TimecodeLabel.zero
            // Every frame of the first hour and ten minutes, then every 997th, which no unit here divides by.
            for count in 0..<(70 * 60 * rate.labelsPerSecond) {
                let made = TimecodeLabel(count: count, at: rate)
                guard made == walked, made.count(at: rate) == count else { return XCTFail("\(rate.name): \(count) is \(made), \(walked) by walking") }
                walked = walked.next(at: rate)
            }
            for count in stride(from: 0, to: rate.framesPerDay, by: 997) where TimecodeLabel(count: count, at: rate).count(at: rate) != count {
                return XCTFail("\(rate.name): \(count)")
            }
        }
        XCTAssertEqual(TimecodeRate.fps30.framesPerDay, 2_592_000)
        XCTAssertEqual(TimecodeRate.fps2997Drop.framesPerDay, 2_589_408)
        XCTAssertEqual(TimecodeRate.fps25.framesPerDay, 2_160_000)
    }

    func test_theNextLabel() throws {
        XCTAssertEqual(try label("01:00:59:29").next(at: .fps2997Drop), try label("01:01:00:02"))
        XCTAssertEqual(try label("01:09:59:29").next(at: .fps2997Drop), try label("01:10:00:00"))
        XCTAssertEqual(try label("01:00:59:29").next(at: .fps2997), try label("01:01:00:00"))
        XCTAssertEqual(try label("01:00:00:23").next(at: .fps24), try label("01:00:01:00"))
        XCTAssertEqual(try label("23:59:59:29").next(at: .fps30Drop), .zero, "a day comes round to its start")
        XCTAssertEqual(TimecodeLabel(count: -1, at: .fps25), try label("23:59:59:24"))
        XCTAssertEqual(TimecodeLabel(count: TimecodeRate.fps25.framesPerDay, at: .fps25), .zero)
    }

    // MARK: - Labels the rate doesn't have

    /// Spec 12 §4 — "A label with a frame number the incoming rate doesn't have means that second's last frame."
    func test_aFrameNumberTheRateDoesntHaveIsThatSecondsLast() throws {
        XCTAssertEqual(try label("01:00:10:29").count(at: .fps25), try label("01:00:10:24").count(at: .fps25))
        XCTAssertEqual(try label("01:00:10:24").count(at: .fps24), try label("01:00:10:23").count(at: .fps24))
        XCTAssertFalse(try label("01:00:10:24").exists(at: .fps24))
        XCTAssertTrue(try label("01:00:10:23").exists(at: .fps24))
    }

    /// The area's reading 2 (G-301) — a start that drop-frame skips, such as 01:01:00:00, means the next label there is.
    func test_aLabelDropFrameSkipsIsTheNextThereIs() throws {
        for skipped in ["01:01:00:00", "01:01:00:01"] {
            XCTAssertEqual(try label(skipped).count(at: .fps2997Drop), try label("01:01:00:02").count(at: .fps2997Drop), skipped)
            XCTAssertFalse(try label(skipped).exists(at: .fps2997Drop))
            XCTAssertTrue(try label(skipped).exists(at: .fps2997))
        }
        XCTAssertTrue(try label("01:10:00:00").exists(at: .fps2997Drop), "a tenth minute drops nothing")
    }

    // MARK: - Distances

    func test_distancesInRealTime() throws {
        // An hour of labels: real hours at 24, 25 and 30, an hour and 3.6 s at 29.97 without drop-frame, and within four
        // milliseconds of an hour with it.
        let from = try label("01:00:00:00"), to = try label("02:00:00:00")
        let rows: [(TimecodeRate, Int64)] = [
            (.fps24, 3_600_000_000_000), (.fps25, 3_600_000_000_000), (.fps30, 3_600_000_000_000),
            (.fps23976, 3_603_600_000_000), (.fps2997, 3_603_600_000_000),
            (.fps2997Drop, 3_599_996_400_000), (.fps30Drop, 3_596_400_000_000),
        ]
        for (rate, nanoseconds) in rows {
            XCTAssertEqual(rate.nanoseconds(from: from, to: to), nanoseconds, rate.name)
            XCTAssertEqual(rate.nanoseconds(from: to, to: from), -nanoseconds, rate.name)
        }
        XCTAssertEqual(TimecodeRate.fps2997.nanoseconds(frames: 1), 33_366_667, "to the nearest nanosecond")
        XCTAssertEqual(TimecodeRate.fps25.nanoseconds(frames: -1), -40_000_000)
    }

    func test_distancesTakeTheShortWayRoundMidnight() throws {
        for rate in TimecodeRate.allCases {
            let late = TimecodeLabel(count: rate.framesPerDay - 5, at: rate), early = TimecodeLabel(count: 7, at: rate)
            XCTAssertEqual(rate.frames(from: late, to: early), 12, rate.name)
            XCTAssertEqual(rate.frames(from: early, to: late), -12, rate.name)
            XCTAssertEqual(rate.frames(from: early, to: early), 0, rate.name)
        }
        XCTAssertEqual(TimecodeRate.fps25.frames(from: .zero, to: try label("11:59:59:24")), 1_079_999)
        XCTAssertEqual(TimecodeRate.fps25.frames(from: .zero, to: try label("12:00:00:01")), -1_079_999)
        XCTAssertEqual(TimecodeRate.fps25.frames(from: .zero, to: try label("12:00:00:00")), 1_080_000, "just half a day away is ahead")
    }

    // MARK: - A reading (Spec 12 §2)

    /// "the reading, plus the time since it, plus the Mac's offset".
    func test_timecodeNowIsTheReadingAndTheTimeSince() throws {
        let reading = TimecodeReading(label: try label("01:00:10:00"), rate: .fps25, hostNs: 5_000_000_000)
        let start = try label("01:00:00:00")
        XCTAssertEqual(reading.nanoseconds(past: start, at: 5_000_000_000), 10_000_000_000)
        XCTAssertEqual(reading.nanoseconds(past: start, at: 5_250_000_000), 10_250_000_000)
        XCTAssertEqual(reading.nanoseconds(past: start, at: 5_250_000_000, offsetMs: 120), 10_370_000_000, "a positive offset is ahead")
        XCTAssertEqual(reading.nanoseconds(past: start, at: 5_250_000_000, offsetMs: -250), 10_000_000_000)
        XCTAssertEqual(reading.nanoseconds(past: try label("01:00:12:00"), at: 5_000_000_000), -2_000_000_000, "before its start")
    }

    /// "29.97 timecode runs a file at its true speed": an hour of it, a reading at a time, stays with the clock.
    func test_anHourOfReadingsStaysWithTheClock() {
        for rate in TimecodeRate.allCases {
            let start = TimecodeLabel(count: 23 * 60 * 60 * rate.labelsPerSecond, at: rate)
            let first = start.count(at: rate)
            for frame in stride(from: 0, through: 3600 * rate.labelsPerSecond, by: 41) {
                let reading = TimecodeReading(label: TimecodeLabel(count: first + frame, at: rate), rate: rate, hostNs: rate.nanoseconds(frames: frame))
                let spot = reading.nanoseconds(past: start, at: reading.hostNs)
                guard spot == reading.hostNs else { return XCTFail("\(rate.name), frame \(frame): \(spot) for \(reading.hostNs)") }
            }
        }
    }

    // MARK: - On disk (Spec 1 §5, "timecode is "HH:MM:SS:FF"")

    func test_aLabelIsAStringOnDisk() throws {
        XCTAssertEqual(try JSONCoding.encode(try label("01:02:11:08")), .string("01:02:11:08"))
        XCTAssertEqual(try JSONCoding.decode(TimecodeLabel.self, from: .string("01:02:11:08")), try label("01:02:11:08"))
        XCTAssertThrowsError(try JSONCoding.decode(TimecodeLabel.self, from: .string("01:02")))
    }
}
