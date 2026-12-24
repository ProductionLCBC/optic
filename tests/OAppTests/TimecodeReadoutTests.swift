import XCTest
import OCore
@testable import OApp

/// Spec 12 §7, the top bar's readout and the words on a channel's cell; Spec 12 §6, the events they are read from.
@MainActor
final class TimecodeReadoutTests: XCTestCase {
    override func setUp() async throws {
        try await MainActor.run { try CatalogFile.install() }
    }

    private let ltc = TimecodeInput.ltc(device: "BlackHole2ch_UID", channel: 1)
    private func label(_ text: String) -> TimecodeLabel { TimecodeLabel(text) ?? .zero }

    private func status(_ state: TimecodeStatus.State, _ tc: String? = nil, rate: TimecodeRate? = nil, on: Bool = true) -> TimecodeStatus {
        TimecodeStatus(on: on, state: state, input: ltc, label: tc.map(label), rate: rate)
    }

    private func file(_ state: FileTimecode.State, typed: TimecodeRate? = nil, left: Int? = nil) -> [Int: ChannelStatus] {
        let start = TimecodeStart(label("01:00:00:00"), typedAt: typed)
        let content = ChannelContent(kind: .media(ref: "sha256:aa", missing: false, loop: false, endBehavior: "hold"), label: "Amazing Grace.mov", hasPicture: true,
                                     durationMs: 246_000, positionMs: 72_000, timecode: FileTimecode(state: state, start: start, leftMs: left))
        return [1: ChannelStatus(number: 1, state: state == .following || state == .runningOn || state == .letGo ? "playing" : "held", content: content)]
    }

    /// Each state of the topic, in the readout's words.
    func test_theWordsOfEachState() throws {
        let cases: [(TimecodeStatus, digits: String?, words: String?, lit: Bool, fault: Bool)] = [
            (status(.running, "01:02:11:08", rate: .fps25), "01:02:11:08", nil, true, false),
            (status(.stopped, "01:04:20:11", rate: .fps25), "01:04:20:11", "Stopped", false, false),
            (status(.stopped), nil, "No timecode", false, false),
            (status(.silent), nil, "No timecode", false, false),
            (status(.absent), nil, "Timecode input lost", false, true),
            (status(.notAllowed), nil, "Microphone not allowed", false, true),
            (status(.running, "01:02:11:08", rate: .fps25, on: false), nil, "Timecode off", false, false),
        ]
        for (status, digits, words, lit, fault) in cases {
            let readout = try XCTUnwrap(TimecodeReadout.make(status, elapsed: 0, channels: [:]))
            let said = TimecodeWording.readout(readout.words)
            XCTAssertEqual(said.digits, digits)
            XCTAssertEqual(said.words, words)
            XCTAssertEqual(readout.isLit, lit, words ?? "running")
            XCTAssertEqual(readout.isFault, fault)
            XCTAssertEqual(readout.look, .plain)
            XCTAssertEqual(readout.isOn, status.on)
        }
        XCTAssertNil(TimecodeReadout.make(TimecodeStatus(), elapsed: 0, channels: [:]), "no input on this Mac")
    }

    /// Spec 12 §6 — "the app counts between" the events, by the label's own rule.
    func test_itCountsBetweenTheEvents() {
        func now(_ tc: String, _ rate: TimecodeRate, after elapsed: TimeInterval) -> TimecodeReadout.Words? {
            TimecodeReadout.make(status(.running, tc, rate: rate), elapsed: elapsed, channels: [:])?.words
        }
        XCTAssertEqual(now("01:00:59:24", .fps25, after: 0.041), .running(label("01:01:00:00")))
        XCTAssertEqual(now("01:00:59:29", .fps2997Drop, after: 0.034), .running(label("01:01:00:02")))
        XCTAssertEqual(now("23:59:59:00", .fps30, after: 1.01), .running(label("00:00:00:00")))
    }

    /// "It is red when a live file wants timecode that isn't running".
    func test_redWhenALiveFileWantsIt() {
        for state in FileTimecode.State.allCases {
            let wants = [.waiting, .frozen, .runningOn].contains(state)
            for topic in [TimecodeStatus.State.stopped, .silent, .absent, .notAllowed] {
                XCTAssertEqual(TimecodeReadout.make(status(topic, "01:00:00:00"), elapsed: 0, channels: file(state))?.look, wants ? .wanted : .plain, "\(state), \(topic)")
            }
            XCTAssertEqual(TimecodeReadout.make(status(.running, "01:00:00:00", rate: .fps25), elapsed: 0, channels: file(state))?.look, .plain)
            XCTAssertEqual(TimecodeReadout.make(status(.stopped, "01:00:00:00", on: false), elapsed: 0, channels: file(state))?.look, .plain)
        }
    }

    /// "and amber when a live song's start was typed at another rate, whose tooltip names both".
    func test_amberWhenAStartWasTypedAtAnotherRate() throws {
        let running = status(.running, "01:02:11:08", rate: .fps2997Drop)
        let readout = try XCTUnwrap(TimecodeReadout.make(running, elapsed: 0, channels: file(.following, typed: .fps25)))
        XCTAssertEqual(readout.look, .otherRate)
        XCTAssertEqual(TimecodeWording.tooltip(readout), "Amazing Grace.mov starts at 01:00:00:00, typed at 25. 29.97 drop-frame is coming in.")
        XCTAssertEqual(TimecodeReadout.make(running, elapsed: 0, channels: file(.following, typed: .fps2997Drop))?.look, .plain)
        XCTAssertEqual(TimecodeReadout.make(running, elapsed: 0, channels: file(.following))?.look, .plain, "a start that holds no rate")
        XCTAssertEqual(TimecodeReadout.make(running, elapsed: 0, channels: file(.letGo, typed: .fps25))?.look, .plain)
        XCTAssertEqual(TimecodeWording.tooltip(try XCTUnwrap(TimecodeReadout.make(running, elapsed: 0, channels: [:]))), "29.97 drop-frame")
    }

    func test_whatVoiceOverSays() throws {
        let stopped = try XCTUnwrap(TimecodeReadout.make(status(.stopped, "01:04:20:11"), elapsed: 0, channels: [:]))
        XCTAssertEqual(TimecodeWording.spoken(stopped), "Timecode, 01:04:20:11, Stopped")
    }

    /// The channel's event, read: `state`, `startTc` with the rate it was typed at, and `leftMs`.
    func test_theChannelsEvent() throws {
        let text = #"""
        { "topic": "channels", "channel": 1, "state": "playing", "content": { "kind": "media", "ref": "sha256:aa", "label": "a.mov", "endBehavior": "hold",
          "durationMs": 60000, "positionMs": 12000, "timecode": { "state": "runningOn", "startTc": "02:00:00:00", "rate": { "num": 30000, "den": 1001 }, "drop": true, "leftMs": 4200 } } }
        """#
        let event = try XCTUnwrap(JSONValue.parse(Data(text.utf8)).objectValue)
        let code = try XCTUnwrap(ChannelStatus(event: event)?.content?.timecode)
        XCTAssertEqual(code, FileTimecode(state: .runningOn, start: TimecodeStart(label("02:00:00:00"), typedAt: .fps2997Drop), leftMs: 4200))
        let odd = try XCTUnwrap(JSONValue.parse(Data(text.replacingOccurrences(of: "runningOn", with: "dancing").utf8)).objectValue)
        XCTAssertNotNil(ChannelStatus(event: odd)?.content)
        XCTAssertNil(ChannelStatus(event: odd)?.content?.timecode, "a state this build doesn't know")
    }

    /// The strip's cell: its words where the time left stands, and Play or Pause.
    func test_theStripsCell() throws {
        var catalog = Catalog()
        catalog.channels = [Channel(number: 1, label: "Background", uuid: UUID())]
        func cell(_ state: FileTimecode.State, left: Int? = nil) throws -> StripCell {
            let entry = MediaEntry(id: "sha256:aa", path: "a.mov", kind: .video, size: 1)
            return try XCTUnwrap(StripCell.cells(view: .all, selection: StripSelection(), catalog: catalog, channels: file(state, left: left), stackStatus: [:],
                                                 media: [MediaItem(entry: entry)], lists: [:], elapsedMs: { _ in 1200 }).first)
        }
        let words: [FileTimecode.State: (String, StripCell.Button)] = [
            .waiting: ("Waiting", .play), .following: ("Following", .pause), .ended: ("At its end", .play), .runningOn: ("Running on", .pause),
            .frozen: ("No timecode", .play), .letGo: ("Let go", .play),
        ]
        for (state, (said, button)) in words {
            let cell = try cell(state)
            XCTAssertEqual(cell.remaining.map(ShowWording.remaining), said)
            XCTAssertEqual(cell.buttons, [button, .stop, .clear], said)
        }
        XCTAssertEqual(try cell(.runningOn, left: 5000).remaining.map(ShowWording.remaining), "Running on 0:04", "counted down on the app's clock")
        let off = try cell(.off)
        XCTAssertEqual(off.remaining.map(ShowWording.remaining), "Timecode off")
        XCTAssertEqual(off.buttons.first, .play, "held while it is off: Play, as for anything that isn't playing")
    }

    /// The `channels` event of a file that follows, as the engine itself sends it (`EngineContractTests` records it).
    func test_theEnginesOwnEventIsRead() throws {
        let store = ShowStore()
        store.connected(.test())
        store.apply(state: try RecordedAPI.load("state"), now: 0)
        store.apply(event: "channels", try RecordedAPI.event("channels.waits"), now: 0)
        let code = try XCTUnwrap(store.channels[3]?.content?.timecode)
        XCTAssertEqual(code.state, .waiting)
        XCTAssertEqual(code.start.tc, "05:00:00:00")
        XCTAssertEqual(code.start.typedRate, .fps2997Drop)
    }
}
