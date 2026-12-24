import XCTest
import OCore
@testable import OEngine

/// Spec 12 §6 and Spec 10 §3 — what the `channels` event, OSC, the `timecodeStarts` query and `last.json` say of files
/// that follow timecode, and §5's relaunch: over an engine launched on a copy of the fixture's roots.
final class TimecodeFollowApiTests: XCTestCase {
    typealias E = EngineFixtures

    /// The fixture's `dawn`, a minute long here: its entry says so, and the fake sources play what it says.
    private static func longer(_ folder: URL) throws {
        let url = folder.appendingPathComponent("library/media-index.json")
        guard case .object(var index) = try JSONValue.parse(try Data(contentsOf: url)), case .array(var entries)? = index["entries"] else {
            throw XCTSkip("the fixture's media index")
        }
        for (n, entry) in entries.enumerated() where entry["id"] == .string(E.dawn) {
            guard case .object(var members) = entry else { continue }
            members["durationMs"] = .number(60_000)
            members["hasAudio"] = .bool(false)
            entries[n] = .object(members)
        }
        index["entries"] = .array(entries)
        try JSONCanonical.data(.object(index)).write(to: url)
    }

    private func fixture(restore: Bool = false) throws -> ApiFixture {
        try ApiFixture(prepare: Self.longer, configure: Self.configure)
    }

    private static func configure(_ machine: inout Machine) {
        machine.settings.libraryMode = .writable
        machine.settings.restoreLastState = true
        machine.clocks.timecode.input = .ltc(device: "BlackHole2ch_UID", channel: 1)
    }

    private func run(_ text: String, _ api: ApiFixture, line: UInt = #line) {
        if let rejection = api.engine.send(text, source: .ui) { XCTFail("\(text): \(rejection.message)", line: line) }
        api.tick()
    }

    private func osc(_ api: ApiFixture) -> [String] {
        let control = api.engine.control
        let messages = OSCFeedbackDeriver.messages(for: control.lastExecuted, state: control.model.state, library: control.library,
                                                   machine: control.machine, held: control.followHeld) + control.lastFollowFeedback
        return messages.filter { $0.address == "/o/channel/1/state" }.compactMap { if case .string(let s)? = $0.arguments.first { return s } else { return nil } }
    }

    private func timecode(_ events: [[String: JSONValue]]) -> [[String: JSONValue]] {
        events.filter { $0["channel"] == .number(1) }.compactMap { $0["content"]?["timecode"]?.objectValue }
    }

    /// Spec 12 §6 — the event of a file that follows, on every change and once a second while it plays.
    func test_theChannelsEvent() throws {
        let api = try fixture()
        let client = api.local()
        client.send("subscribe", ["topics": .array([.string("channels")])])
        api.tick()
        _ = client.next()
        run("channel 1 write media \(E.dawn) timecode at 01:00:00:00 rate 29.97df onstop runon 0:05", api)
        XCTAssertEqual(osc(api), ["held"], "said once, and right the first time")
        var events = client.next().events("channels")
        XCTAssertEqual(events.last?["state"], .string("held"))
        XCTAssertEqual(timecode(events).last, ["state": .string("waiting"), "startTc": .string("01:00:00:00"),
                                               "rate": .object(["num": .number(30_000), "den": .number(1001)]), "drop": .bool(true)])
        api.tick(60)
        XCTAssertEqual(client.next().events("channels").count, 0, "nothing changes while it waits")
        api.engine.timecode.play("01:00:00:00", at: .fps25)
        var said: [String] = []
        for _ in 0..<150 {
            api.tick()
            said += osc(api)
        }
        XCTAssertEqual(said, ["playing"])
        events = client.next().events("channels")
        XCTAssertEqual(timecode(events).last?["state"], .string("following"))
        XCTAssertEqual(events.last?["state"], .string("playing"))
        XCTAssertEqual(events.count, 3, "when it started, and at its first and second whole second")
        api.engine.timecode.silence()
        api.tick(120)
        events = client.next().events("channels")
        let left = timecode(events).compactMap { $0["leftMs"]?.intValue }
        XCTAssertEqual(timecode(events).last?["state"], .string("runningOn"))
        XCTAssertGreaterThanOrEqual(left.count, 2)
        XCTAssertEqual(left, left.sorted(by: >))
        said = []
        for _ in 0..<240 {
            api.tick()
            said += osc(api)
        }
        XCTAssertEqual(said, ["held"])
        XCTAssertEqual(timecode(client.next().events("channels")).last?["state"], .string("frozen"))
        run("timecode follow off", api)
        XCTAssertEqual(timecode(client.next().events("channels")).last?["state"], .string("off"))
        run("channel 1 pause", api)
        XCTAssertEqual(timecode(client.next().events("channels")).last?["state"], .string("letGo"))
        XCTAssertEqual(osc(api), ["paused"])
        run("channel 1 write media \(E.dawn)", api)
        let plain = client.next().events("channels").last
        XCTAssertNotNil(plain?["content"]?.objectValue)
        XCTAssertNil(plain?["content"]?["timecode"], "only a file that follows has it")
    }

    /// While a late one is on its way the event names it already, at the place it will come up.
    func test_aLateOnesEvent() throws {
        let api = try fixture()
        api.engine.fakeSources?.readyAfterTicks = 5
        api.engine.timecode.play("01:00:20:00", at: .fps25)
        api.tick(60)
        let client = api.local()
        client.send("subscribe", ["topics": .array([.string("channels")])])
        api.tick()
        _ = client.next()
        run("channel 1 write media \(E.dawn) timecode at 01:00:00:00", api)
        let event = try XCTUnwrap(client.next().events("channels").last)
        XCTAssertEqual(event["content"]?["ref"], .string(E.dawn))
        XCTAssertEqual(Double(event["content"]?["positionMs"]?.intValue ?? 0), 21_550, accuracy: 40)
        XCTAssertEqual(event["content"]?["durationMs"], .number(60_000))
        // Its transition is said when it starts, not when the cue fired: the strip's bar runs with the picture.
        XCTAssertNil(event["transition"], "nothing has started")
        api.tick(60)
        let after = client.next().events("channels").filter { $0["channel"] == .number(1) }
        XCTAssertEqual(after.filter { $0["transition"] != nil }.count, 1, "once, as it comes up")
        XCTAssertEqual(after.first { $0["transition"] != nil }?["content"]?["timecode"]?["state"], .string("following"))
    }

    /// Spec 10 §3 — `timecodeStarts`, over the fixture's playlists.
    func test_timecodeStarts() throws {
        let api = try fixture()
        let client = api.local()
        api.tick()
        _ = client.next()
        let machine = api.engine.engine.machine
        let playlist = try XCTUnwrap(machine.playlist(titled: "Sunday")), uuid = playlist.uuid.uuidString.lowercased()
        run("edit list 42 cue 1 insert commands 0 {\"cmd\": \"channel.write\", \"channel\": 1, \"content\": {\"kind\": \"media\", \"ref\": \"\(E.dawn)\", \"timecode\": {\"follow\": \"song\"}}}", api)
        run(#"edit list 42 timeline.start {"tc": "04:00:00:00", "rate": {"num": 25, "den": 1}}"#, api)
        client.send("query", ["what": .string("timecodeStarts"), "playlist": .string(uuid)])
        api.tick()
        let answer = try XCTUnwrap(client.next().last { $0["starts"] != nil })
        let starts = try XCTUnwrap(answer["starts"]?.arrayValue)
        XCTAssertEqual(starts.count, playlist.items.filter { if case .header = $0.kind { return false } else { return true } }.count)
        let song = try XCTUnwrap(starts.first { $0["uses"] == .bool(true) })
        let own = JSONValue.object(["tc": .string("04:00:00:00"), "rate": .object(["num": .number(25), "den": .number(1)])])
        XCTAssertEqual(song["start"], own)
        XCTAssertEqual(song["from"], .string("list"))
        XCTAssertEqual(song["list"], own)
        XCTAssertEqual(song["hour"], .number(1))
        for (request, reason) in [(["playlist": JSONValue.string(UUID().uuidString)], "unknownObject"), ([:], "badValue"), (["playlist": .number(1)], "badValue")] {
            client.send("query", request.merging(["what": .string("timecodeStarts")]) { a, _ in a })
            api.tick()
            let refused = client.next().last?["reason"]?.stringValue ?? ""
            XCTAssertTrue(refused.hasPrefix(reason + ":"), "\(request): \(refused)")
        }
    }

    // MARK: - A relaunch (Spec 12 §5)

    /// The engine after a kill, on what the one before it left on disk.
    private func relaunch(_ api: ApiFixture) throws -> DiskFixture {
        api.engine.settleState()
        return try DiskFixture(continuing: api.disk, configure: Self.configure, launch: true, relaunch: true)
    }

    private func state(_ engine: HeadlessEngine) -> String? { engine.control.mediaTimings(at: engine.control.model.frame)[1]?.follow?.state }
    private func position(_ engine: HeadlessEngine) -> Int { engine.control.mediaTimings(at: engine.control.model.frame)[1]?.positionMs ?? -1 }

    /// "A file that was following ... plays from its kept playhead; one that was following has ten seconds, not half of
    /// one, before the missing reading counts as a stop."
    func test_aRelaunchWhileItFollows() throws {
        for reads in [true, false] {
            let api = try fixture()
            run("channel 1 write media \(E.dawn) timecode at 01:00:00:00 onstop freeze", api)
            api.engine.timecode.play("01:00:00:00", at: .fps25)
            api.tick(60 * 6)
            let before = position(api.engine)
            let next = try relaunch(api), engine = next.engine
            engine.tick(count: 60)
            XCTAssertEqual(state(engine), "following")
            XCTAssertEqual(Double(position(engine)), Double(before) + 1000, accuracy: 1100, "from its kept playhead, at most a second behind")
            if reads {
                engine.timecode.play("01:00:15:00", at: .fps25)
                engine.tick(count: 60)
                XCTAssertEqual(Double(position(engine)), 16_000, accuracy: 60)
            }
            engine.tick(count: 60 * 8)
            XCTAssertEqual(state(engine), "following")
            engine.tick(count: 60 * 2)
            XCTAssertEqual(state(engine), reads ? "following" : "frozen")
        }
    }

    /// "Every other comes back as it was, silent and held if it was. The switch comes back as it was too."
    func test_aRelaunchFromEveryOtherState() throws {
        // Waiting, on its first frame.
        var api = try fixture()
        run("channel 1 write media \(E.dawn) timecode at 01:00:00:00", api)
        api.tick(90)
        var next = try relaunch(api)
        next.engine.tick(count: 60 * 12)
        XCTAssertEqual(state(next.engine), "waiting")
        XCTAssertEqual(position(next.engine), 0)
        next.engine.timecode.play("01:00:00:00", at: .fps25)
        next.engine.tick(count: 60)
        XCTAssertEqual(Double(position(next.engine)), 1000, accuracy: 40)

        // Frozen, where it was.
        api = try fixture()
        run("channel 1 write media \(E.dawn) timecode at 01:00:00:00 onstop freeze", api)
        api.engine.timecode.play("01:00:00:00", at: .fps25)
        api.tick(300)
        api.engine.timecode.silence()
        api.tick(150)
        let frozen = position(api.engine)
        next = try relaunch(api)
        next.engine.tick(count: 60 * 12)
        XCTAssertEqual(state(next.engine), "frozen")
        XCTAssertEqual(position(next.engine), frozen)

        // Running on, with the time it had left.
        api = try fixture()
        run("channel 1 write media \(E.dawn) timecode at 01:00:00:00 onstop runon 0:10", api)
        api.engine.timecode.play("01:00:00:00", at: .fps25)
        api.tick(300)
        api.engine.timecode.silence()
        api.tick(180)
        next = try relaunch(api)
        next.engine.tick(count: 60)
        XCTAssertEqual(state(next.engine), "runningOn")
        next.engine.tick(count: 60 * 5)
        XCTAssertEqual(state(next.engine), "runningOn")
        next.engine.tick(count: 60 * 3)
        XCTAssertEqual(state(next.engine), "frozen")

        // Paused by hand, it stays let go; and with the switch off, off.
        api = try fixture()
        run("channel 1 write media \(E.dawn) timecode at 01:00:00:00", api)
        api.engine.timecode.play("01:00:00:00", at: .fps25)
        api.tick(300)
        run("channel 1 pause", api)
        run("timecode follow off", api)
        api.tick(120)
        let paused = position(api.engine)
        next = try relaunch(api)
        next.engine.timecode.play("01:00:30:00", at: .fps25)
        next.engine.tick(count: 60 * 3)
        XCTAssertEqual(next.engine.state.timecode.on, false)
        XCTAssertEqual(state(next.engine), "letGo")
        XCTAssertEqual(position(next.engine), paused)
        XCTAssertEqual(next.engine.state.channels[1]?.content.media?.transport, .paused)

        // At its end, on its last frame.
        api = try fixture()
        api.engine.timecode.play("01:01:30:00", at: .fps25)
        api.tick(60)
        run("channel 1 write media \(E.dawn) timecode at 01:00:00:00", api)
        api.tick(150)
        next = try relaunch(api)
        next.engine.tick(count: 60 * 2)
        XCTAssertEqual(state(next.engine), "ended")
        XCTAssertEqual(Double(position(next.engine)), 59_999, accuracy: 1)
    }
}
