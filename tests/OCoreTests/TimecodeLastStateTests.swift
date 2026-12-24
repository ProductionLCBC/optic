import XCTest
@testable import OCore

/// Spec 9 §4 as corrected 2026-12-23 — `last.json`'s `timecode`: "by channel, the state Spec 12 §5 has a file set to
/// follow in and any time it has left to run on".
final class TimecodeLastStateTests: XCTestCase {
    typealias F = Fixtures

    private func following() -> ShowState {
        var machine = F.machine
        machine.clocks.timecode.input = .ltc(device: "BlackHole2ch_UID", channel: 1)
        let write = Command.channelWrite(ChannelWrite(channel: .number(1), content: .media(
            MediaContent(ref: F.mediaA, timecode: TimecodeSetting(follow: .at(TimecodeStart(tc: "01:00:00:00")))))))
        return project(ShowState.fresh(library: F.library, machine: machine), [write, F.write(2, media: F.mediaB)],
                       context: ProjectionContext(frame: 1, library: F.library, machine: machine, source: CommandSource(kind: .ui))).0
    }

    func test_itRoundTripsAndMeetsTheSchema() throws {
        let kept: [Int: KeptTimecode] = [1: KeptTimecode(state: .following), 2: KeptTimecode(state: .runningOn, leftMs: 4200)]
        let last = LastState(writtenAt: "2026-12-23T09:41:07.002-05:00", playheads: [1: 5000], timecode: kept, state: following())
        let tree = try JSONValue.parse(last.data)
        XCTAssertEqual(tree["timecode"], try JSONValue.parse(Data(#"{ "1": { "state": "following" }, "2": { "state": "runningOn", "leftMs": 4200 } }"#.utf8)))
        XCTAssertEqual(LastState(state: last.state, members: tree.objectValue ?? [:]), last)
        let url = FixtureLibrary.schemasRoot.appendingPathComponent("state.schema.json")
        let schema = try JSONValue.parse(try XCTUnwrap(FileManager.default.contents(atPath: url.path)))
        XCTAssertEqual(MiniSchema.validate(tree, against: schema), [])
        XCTAssertNil(LastState(state: following()).members["timecode"], "written only when a file follows")
    }

    /// What isn't one is left out; a file written before has none.
    func test_whatDoesntRead() throws {
        for text in [#"{ "timecode": { "1": { "state": "dancing" }, "x": { "state": "frozen" }, "2": 5 } }"#, #"{ "timecode": 1 }"#, "{}"] {
            XCTAssertEqual(LastState(state: following(), members: try JSONValue.parse(Data(text.utf8)).objectValue ?? [:]).timecode, [:], text)
        }
        let kept = LastState(state: following(), members: try JSONValue.parse(Data(#"{ "timecode": { "1": { "state": "runningOn", "leftMs": -5 } } }"#.utf8)).objectValue ?? [:])
        XCTAssertEqual(kept.timecode, [1: KeptTimecode(state: .runningOn)])
    }

    /// Handed on for the channels whose file came back and follows.
    func test_whatARestoreHandsOn() {
        var library = F.library
        library.mediaIndex.entries = [F.mediaA, F.mediaB].map { MediaEntry(id: $0, path: $0 + ".mov", kind: .video, size: 1) }
        let last = LastState(playheads: [1: 5000, 2: 100], timecode: [1: KeptTimecode(state: .frozen), 2: KeptTimecode(state: .frozen), 9: KeptTimecode(state: .waiting)],
                             state: following())
        XCTAssertEqual(last.restored(library: library, machine: F.machine, frame: 0, missing: []).timecode, [1: KeptTimecode(state: .frozen)])
        XCTAssertEqual(last.restored(library: library, machine: F.machine, frame: 0, missing: [F.mediaA]).timecode, [:])
    }
}
