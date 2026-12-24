import XCTest
import OCore
@testable import OEngine

/// Spec 12 §2, §3 and §6 — timecode through the seam into the running engine:
/// the source that follows the input and the switch, the `timecode` topic,
/// OSC's two addresses, and the log's lines. §9 — "the seam with a scripted source".
final class TimecodeEngineTests: XCTestCase {
    private static let ltc = "edit clocks timecode.input {\"channel\": 1, \"device\": \"BlackHole2ch_UID\", \"kind\": \"ltc\"}"
    private static let mtc = "edit clocks timecode.input {\"device\": \"42\", \"kind\": \"mtc\"}"

    private func fixture(input: TimecodeInput? = .ltc(device: "BlackHole2ch_UID", channel: 1), offsetMs: Int = 0) throws -> ApiFixture {
        try ApiFixture(configure: { machine in
            machine.settings.libraryMode = .writable
            machine.clocks.timecode.input = input
            machine.clocks.timecode.offsetMs = offsetMs
        })
    }

    private func subscribed(_ api: ApiFixture) -> ApiTestClient {
        let client = api.local()
        client.send("subscribe", ["topics": .array([.string("timecode")])])
        api.tick()
        return client
    }

    private func run(_ text: String, _ api: ApiFixture, file: StaticString = #filePath, line: UInt = #line) {
        if let rejection = api.engine.send(text, source: .ui) { XCTFail("\(text): \(rejection.message)", file: file, line: line) }
        api.tick()
    }

    /// Ticks of the harness's 60 for so many seconds.
    private func wait(_ seconds: Double, _ api: ApiFixture) { api.tick(Int((seconds * 60).rounded())) }

    private func states(_ events: [[String: JSONValue]]) -> [String] { events.compactMap { $0["state"]?.stringValue } }

    // MARK: - The topic

    /// "On a Mac with no timecode input": `noInput`, on subscribe, and nothing after.
    func test_noInput() throws {
        let api = try fixture(input: nil)
        let client = subscribed(api)
        let events = client.next().events("timecode")
        XCTAssertEqual(events.count, 1, "on subscribe")
        let event = try XCTUnwrap(events.first)
        XCTAssertEqual(event["state"], .string("noInput"))
        XCTAssertEqual(event["on"], .bool(true))
        for key in ["input", "tc", "rate", "drop", "levelDb"] { XCTAssertEqual(event[key], .null, key) }
        wait(3, api)
        XCTAssertEqual(client.next().events("timecode").count, 0)
        XCTAssertEqual(api.engine.timecode.asked, [], "and nothing listens")
    }

    /// Spec 12 §6's example, field by field; then once a second while it runs, and the last label kept when it stops.
    func test_theTopicFollowsTimecode() throws {
        let api = try fixture(offsetMs: 120)
        let client = subscribed(api)
        let silent = try XCTUnwrap(client.next().events("timecode").first)
        XCTAssertEqual(silent["state"], .string("silent"))
        XCTAssertEqual(silent["input"], .object(["kind": .string("ltc"), "device": .string("BlackHole2ch_UID"), "channel": .number(1)]))
        XCTAssertEqual(silent["offsetMs"], .number(120))
        XCTAssertEqual(silent["tc"], .null)

        api.engine.timecode.say(levelDb: -12.53)
        api.engine.timecode.play("01:02:11:00", at: .fps2997Drop)
        wait(0.2, api)
        let running = try XCTUnwrap(client.next().events("timecode").first { $0["state"] == .string("running") })
        XCTAssertEqual(running["on"], .bool(true))
        XCTAssertEqual(running["rate"], .object(["num": .number(30000), "den": .number(1001)]))
        XCTAssertEqual(running["drop"], .bool(true))
        XCTAssertEqual(running["levelDb"], .number(-12.5))
        XCTAssertNotNil(running["seq"]?.intValue)
        // Two whole frames and a console's moment, and the label as read: "the offset moves files only".
        let label = try XCTUnwrap(running["tc"]?.stringValue.flatMap(TimecodeLabel.init))
        XCTAssertTrue((2...4).contains(label.frames) && label.seconds == 11, "\(label)")

        wait(5, api)
        let seconds = client.next().events("timecode")
        XCTAssertEqual(seconds.count, 5, "once a second while it runs")
        XCTAssertEqual(Set(states(seconds)), ["running"])
        for (a, b) in zip(seconds, seconds.dropFirst()) {
            let from = try XCTUnwrap(a["tc"]?.stringValue.flatMap(TimecodeLabel.init)), to = try XCTUnwrap(b["tc"]?.stringValue.flatMap(TimecodeLabel.init))
            XCTAssertEqual(TimecodeRate.fps2997Drop.frames(from: from, to: to), 30, accuracy: 1)
        }

        api.engine.timecode.silence()
        api.engine.timecode.say(levelDb: nil)
        wait(2, api)
        let stopped = client.next().events("timecode")
        XCTAssertEqual(states(stopped).last, "stopped")
        XCTAssertEqual(stopped.last?["tc"]?.stringValue?.hasPrefix("01:02:1"), true, "a stopped one keeps its last tc")
        XCTAssertEqual(stopped.filter { $0["state"] == .string("stopped") }.count, 1, "said once")
    }

    /// A client that subscribes in the middle of a second gets the label timecode is at, not the second's.
    func test_onSubscribeItIsTheLabelNow() throws {
        let api = try fixture()
        api.engine.timecode.play("10:00:00:00")
        wait(2.4, api)
        let client = subscribed(api)
        let label = try XCTUnwrap(client.next().events("timecode").first?["tc"]?.stringValue.flatMap(TimecodeLabel.init))
        let now = try XCTUnwrap(api.engine.timecode.label(at: api.engine.clock.now().nanoseconds))
        XCTAssertLessThanOrEqual(abs(TimecodeRate.fps25.frames(from: label, to: now)), 1, "\(label) for \(now)")
    }

    /// The `state` query carries the event, "as their topics would send them now" (Spec 10 §3).
    func test_theStateQueryCarriesIt() throws {
        let api = try fixture()
        api.engine.timecode.play("10:00:00:00")
        wait(0.5, api)
        let client = api.local()
        client.send("query", ["what": .string("state")])
        api.tick()
        api.hub.workers.sync {}
        let answer = try XCTUnwrap(client.next().first { $0["type"] == .string("answer") })
        let event = try XCTUnwrap(answer["events"]?.arrayValue?.compactMap(\.objectValue).first { $0["topic"] == .string("timecode") })
        XCTAssertEqual(event["state"], .string("running"))
        XCTAssertEqual(event["tc"]?.stringValue?.hasPrefix("10:00:00"), true)
    }

    /// "`absent` (the device isn't there), `notAllowed`": what the source says of its input, before anything else.
    func test_theInputsStanding() throws {
        let api = try fixture()
        let client = subscribed(api)
        _ = client.next()
        api.engine.timecode.standing = .notAllowed
        wait(0.1, api)
        api.engine.timecode.standing = .open
        api.engine.timecode.play("01:00:00:00")
        wait(1, api)
        api.engine.timecode.standing = .absent
        api.engine.timecode.silence()
        wait(0.1, api)
        XCTAssertEqual(states(client.next().events("timecode")).reduce(into: []) { if $0.last != $1 { $0.append($1) } }, ["notAllowed", "silent", "running", "absent"])
        wait(1, api)
        _ = client.next()
        api.engine.timecode.standing = .open
        wait(0.1, api)
        XCTAssertEqual(states(client.next().events("timecode")), ["silent"], "nothing has been read since the input opened")
    }

    /// Spec 12 §8 — "Sound that isn't timecode: `silent`, however loud", its level there for Settings to show.
    func test_aLoudInputThatIsntTimecode() throws {
        let api = try fixture()
        let client = subscribed(api)
        _ = client.next()
        api.engine.timecode.say(levelDb: -3)
        wait(3, api)
        let events = client.next().events("timecode")
        XCTAssertEqual(events.count, 3, "once a second")
        XCTAssertEqual(Set(states(events)), ["silent"])
        XCTAssertEqual(events.last?["levelDb"], .number(-3))
    }

    // MARK: - The input and the switch

    /// Spec 12 §5 — the source is started for the input that is set and stopped when it is removed or another is picked.
    func test_theSourceFollowsTheInput() throws {
        let api = try fixture(input: nil)
        let source = api.engine.timecode
        run(Self.ltc, api)
        XCTAssertEqual(source.asked, [.ltc(device: "BlackHole2ch_UID", channel: 1)])
        XCTAssertTrue(source.isStarted)
        source.play("01:00:00:00")
        wait(0.5, api)
        XCTAssertEqual(api.engine.control.publishedTimecode.state, .running)

        // Picking another counts as a stop until it reads, with nothing of the old one's left.
        run(Self.mtc, api)
        XCTAssertEqual(source.asked.count, 2)
        XCTAssertEqual(source.stops, 1)
        XCTAssertEqual(api.engine.control.publishedTimecode.state, .silent)
        XCTAssertNil(api.engine.control.publishedTimecode.label)
        XCTAssertNil(api.engine.control.timecodeReading)

        run("edit clocks timecode.offsetMs 40", api)
        XCTAssertEqual(source.asked.count, 2, "the offset opens nothing again")
        run("edit clocks timecode.input null", api)
        XCTAssertEqual(source.stops, 2)
        XCTAssertFalse(source.isStarted)
        XCTAssertEqual(api.engine.control.publishedTimecode.state, .noInput)
    }

    /// Spec 12 §3 — the reader runs "While this Mac's input is LTC and timecode is on".
    func test_theSwitchStopsAndStartsTheSource() throws {
        let api = try fixture()
        let source = api.engine.timecode, client = subscribed(api)
        source.play("01:00:00:00")
        wait(1, api)
        _ = client.next()
        run("timecode follow off", api)
        XCTAssertFalse(source.isStarted)
        XCTAssertNil(api.engine.control.timecodeReading)
        let off = try XCTUnwrap(client.next().events("timecode").last)
        XCTAssertEqual(off["on"], .bool(false))
        XCTAssertEqual(off["state"], .string("stopped"))
        XCTAssertNotEqual(off["tc"], .null, "its last label stays")
        wait(2, api)
        XCTAssertEqual(client.next().events("timecode").count, 0)

        run("timecode follow toggle", api)
        XCTAssertTrue(source.isStarted)
        wait(0.5, api)
        XCTAssertEqual(api.engine.control.publishedTimecode.state, .running)
        XCTAssertEqual(source.asked.count, 2)
    }

    /// An input nothing here reads is a device that isn't there.
    func test_anInputWithNoSource() throws {
        let api = try fixture(input: nil)
        api.engine.engine.timecodeSources = nil
        run(Self.ltc, api)
        wait(0.1, api)
        XCTAssertEqual(api.engine.control.publishedTimecode.state, .absent)
    }

    func test_theEngineStopsItsSource() throws {
        let api = try fixture()
        XCTAssertTrue(api.engine.timecode.isStarted)
        api.engine.stop()
        XCTAssertFalse(api.engine.timecode.isStarted)
    }

    // MARK: - OSC (Spec 2 §6)

    /// "`/o/timecode/state` `s` on change, and `/o/timecode/position` ... once a second while it runs".
    func test_oscFeedback() throws {
        let api = try fixture()
        var sent: [OSCMessage] = []
        func gather(_ seconds: Double) { for _ in 0..<Int(seconds * 60) { api.tick(); sent += api.engine.control.timecode.feedback } }
        api.engine.timecode.play("01:02:11:00")
        // Silence at 14.2: the half second it is ridden through ends before 15.
        gather(3.2)
        api.engine.timecode.silence()
        gather(1)
        XCTAssertEqual(sent.filter { $0.address == "/o/timecode/state" }.map(\.arguments), [[.string("running")], [.string("stopped")]])
        let positions = sent.filter { $0.address == "/o/timecode/position" }.compactMap { message -> String? in
            guard case .string(let text)? = message.arguments.first else { return nil }
            return String(text.prefix(8))
        }
        XCTAssertEqual(positions, ["01:02:11", "01:02:12", "01:02:13", "01:02:14"])
    }

    // MARK: - The log

    /// "the engine log has a line when timecode starts, stops, jumps or changes rate".
    func test_theLogsLines() throws {
        let api = try fixture()
        api.engine.timecode.play("01:00:00:00")
        wait(1, api)
        api.engine.timecode.play("01:02:10:00")
        wait(1, api)
        api.engine.timecode.play("01:00:00:00", at: .fps30)
        wait(1, api)
        api.engine.timecode.silence()
        wait(1, api)
        let lines = api.engine.log.recent.map(\.message).filter { $0.hasPrefix("timecode:") }
        XCTAssertEqual(lines.count, 5, "\(lines)")
        XCTAssertEqual(lines.first, "timecode: runs from 01:00:00:01 at 25")
        XCTAssertEqual(lines.dropFirst().first, "timecode: jumped to 01:02:10:01, on 129.0 s")
        XCTAssertTrue(lines.contains("timecode: 30 now, where it was 25"), "\(lines)")
        XCTAssertTrue(lines.last?.hasPrefix("timecode: stopped after 01:00:00:2") == true, "\(lines)")
    }

    // MARK: - Never a frame

    /// Spec 12 §1 — "Timecode never paces the screens": gone, stopped or sending junk, every output presents every tick.
    func test_junkCostsNoFrame() throws {
        let api = try fixture()
        let sinks = api.engine.sinks
        let before = sinks.mapValues { $0.presentedFrames.count }
        for n in 0..<600 {
            for k in 0..<20 {
                api.engine.timecode.post(TimecodeFrame(label: TimecodeLabel(count: (n * 7919 + k * 104_729) % 2_000_000, at: .fps25), drop: k % 2 == 0,
                                                       hostNs: Int64((n * 31 + k * 17) % 900) * 10_000_000))
            }
            api.tick()
        }
        for (output, sink) in sinks { XCTAssertEqual(sink.presentedFrames.count - (before[output] ?? 0), 600, "output \(output)") }
        XCTAssertNotEqual(api.engine.control.publishedTimecode.state, .running)
    }

    // MARK: - MTC

    /// Spec 12 §3 — "A full-frame message says where timecode will start; the readout shows it, stopped, and nothing moves
    /// until it runs."
    func test_aFullFrameShowsWhereItWillStart() throws {
        let api = try fixture(input: .mtc(device: "42"))
        run("timecode follow off", api)
        api.engine.timecode.pace = .mtc
        run("timecode follow on", api)
        let client = subscribed(api)
        XCTAssertEqual(states(client.next().events("timecode")), ["silent"])
        func locate(_ text: String) {
            api.engine.timecode.post(TimecodeFrame(label: TimecodeLabel(text) ?? .zero, drop: true, hostNs: api.engine.clock.now().nanoseconds,
                                                   labelsPerSecond: 30, isLocate: true))
            api.tick()
        }
        locate("01:00:00:00")
        var event = try XCTUnwrap(client.next().events("timecode").last)
        XCTAssertEqual(event["state"], .string("stopped"))
        XCTAssertEqual(event["tc"], .string("01:00:00:00"))
        XCTAssertEqual(event["drop"], .bool(true))
        api.engine.timecode.play("01:00:00:00", at: .fps2997Drop)
        wait(1, api)
        event = try XCTUnwrap(client.next().events("timecode").last)
        XCTAssertEqual(event["state"], .string("running"))
        // Stopped and wound to the next song: the new place shows once it has stopped, and never while it runs.
        api.engine.timecode.silence()
        locate("02:00:00:00")
        XCTAssertFalse(client.next().events("timecode").contains { $0["tc"] == .string("02:00:00:00") })
        wait(1, api)
        event = try XCTUnwrap(client.next().events("timecode").last)
        XCTAssertEqual(event["state"], .string("stopped"))
        XCTAssertEqual(event["tc"], .string("02:00:00:00"))
        // It runs from somewhere else, and stops: the last label read, not the older message's.
        api.engine.timecode.play("03:00:00:00", at: .fps2997Drop)
        wait(1, api)
        api.engine.timecode.silence()
        wait(1, api)
        event = try XCTUnwrap(client.next().events("timecode").last)
        XCTAssertEqual(event["tc"]?.stringValue?.hasPrefix("03:00:00"), true)
    }
}
