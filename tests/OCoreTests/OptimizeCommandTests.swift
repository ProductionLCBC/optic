import Foundation
import XCTest
@testable import OCore

/// Spec 13 §8 — the commands beside Spec 8 §2's, as Spec 2 §2, §3 and §6 take
/// them in: `media import "PATH" [original | set]`, `media optimize HASH`,
/// `media original JOB ["FILE"]` and `media cancel JOB ["FILE"]`, as text,
/// objects and OSC, and their form checks; and an audio set's id wherever a
/// media id goes (Spec 13 §9).
final class OptimizeCommandTests: XCTestCase {
    typealias F = FixtureLibrary
    typealias S = AudioSetSample

    static let forms: [(text: String, command: MediaCommand, object: String)] = [
        (#"media import "/Staging/Baptism.mp4" original"#, .importFile(path: "/Staging/Baptism.mp4", as: .original),
         #"{ "as": "original", "cmd": "media.import", "path": "/Staging/Baptism.mp4" }"#),
        (#"media import "/Staging/Walk-in" set"#, .importFile(path: "/Staging/Walk-in", as: .set),
         #"{ "as": "set", "cmd": "media.import", "path": "/Staging/Walk-in" }"#),
        ("media optimize \(F.dawn)", .optimize(id: F.dawn), #"{ "cmd": "media.optimize", "id": "\#(F.dawn)" }"#),
        ("media original j-3c1d9a20", .original(job: "j-3c1d9a20", file: nil), #"{ "cmd": "media.original", "job": "j-3c1d9a20" }"#),
        (#"media original j-3c1d9a20 "Baptism.mp4""#, .original(job: "j-3c1d9a20", file: "Baptism.mp4"),
         #"{ "cmd": "media.original", "file": "Baptism.mp4", "job": "j-3c1d9a20" }"#),
        ("media cancel j-3c1d9a20", .cancel(job: "j-3c1d9a20", file: nil), #"{ "cmd": "media.cancel", "job": "j-3c1d9a20" }"#),
        (#"media cancel j-3c1d9a20 "Day 1/Baptism 2.mp4""#, .cancel(job: "j-3c1d9a20", file: "Day 1/Baptism 2.mp4"),
         #"{ "cmd": "media.cancel", "file": "Day 1/Baptism 2.mp4", "job": "j-3c1d9a20" }"#),
        ("media delete \(S.walkIn)", .delete(id: S.walkIn, files: nil), #"{ "cmd": "media.delete", "id": "\#(S.walkIn)" }"#),
        (#"media undelete \#(S.walkIn) { "files": [] }"#, .undelete(id: S.walkIn, files: []),
         #"{ "cmd": "media.undelete", "files": [], "id": "\#(S.walkIn)" }"#),
    ]

    func parse(_ text: String) -> Result<Command, Rejection> { CommandText.parse(text).map(\.command) }

    func test_everyFormReadsPrintsAndRoundTrips() throws {
        for (text, media, object) in Self.forms {
            let command = Command.media(media)
            XCTAssertEqual(try parse(text).get(), command, text)
            XCTAssertEqual(CommandText.print(command), text)
            XCTAssertEqual(JSONCanonical.line(try JSONCoding.encode(command)), object)
            XCTAssertEqual(try JSONCoding.decode(Command.self, from: try JSONValue.parse(object)), command, text)
        }
        XCTAssertEqual(try parse(#"MEDIA IMPORT "/a.mov" ORIGINAL"#).get(), .media(.importFile(path: "/a.mov", as: .original)), "case is ignored for keywords")
        XCTAssertEqual(try parse("media cancel J-3C1D9A20").get(), .media(.cancel(job: "j-3c1d9a20", file: nil)))
    }

    func test_whatIsntOneOfTheForms() {
        XCTAssertEqual(parse(#"media import "/a.mov" later"#).failure?.reason, .unexpectedToken)
        XCTAssertEqual(parse(#"media import original"#).failure?.reason, .badArgument, "the path first, in quotes")
        XCTAssertEqual(parse("media original").failure?.reason, .missingArgument)
        XCTAssertEqual(parse("media original 3c1d9a20").failure?.reason, .badArgument, "JOB is j- and eight hex digits")
        XCTAssertEqual(parse("media original j-3c1d9a2").failure?.reason, .badArgument)
        XCTAssertEqual(parse("media original j-3c1d9a2z").failure?.reason, .badArgument)
        XCTAssertEqual(parse("media cancel j-3c1d9a20 Baptism.mp4").failure?.reason, .unexpectedToken, "FILE is in quotes")
        XCTAssertEqual(parse("media optimize").failure?.reason, .missingArgument)
        for object in [#"{"cmd": "media.import", "path": "/a", "as": "later"}"#, #"{"cmd": "media.cancel", "job": "nine"}"#, #"{"cmd": "media.optimize"}"#] {
            let command = try? JSONCoding.decode(Command.self, from: JSONValue.parse(object))
            XCTAssertEqual(command?.isInvalid, true, object)
        }
    }

    /// "Their OSC addresses follow Spec 2 §6's rule: `/o/media/optimize` `s:"sha256:…"`."
    func test_overOSC() throws {
        let messages: [(OSCMessage, MediaCommand)] = [
            (OSCMessage("/o/media/optimize", [.string(F.dawn)]), .optimize(id: F.dawn)),
            (OSCMessage("/o/media/import", [.string("/Staging/Walk-in"), .string("set")]), .importFile(path: "/Staging/Walk-in", as: .set)),
            (OSCMessage("/o/media/import", [.string("/Staging/a.mov")]), .importFile(path: "/Staging/a.mov")),
            (OSCMessage("/o/media/original", [.string("j-3c1d9a20"), .string("Baptism.mp4")]), .original(job: "j-3c1d9a20", file: "Baptism.mp4")),
            (OSCMessage("/o/media/cancel", [.string("j-3c1d9a20")]), .cancel(job: "j-3c1d9a20", file: nil)),
        ]
        for (message, media) in messages {
            XCTAssertEqual(OSCMapping.message(for: .media(media)), message)
            XCTAssertEqual(try OSCMapping.command(from: message).get(), .media(media))
        }
        XCTAssertEqual(try OSCMapping.command(from: OSCMessage("/o/media/import", [.string(#""/Staging/a.mov" original"#)])).get(),
                       .media(.importFile(path: "/Staging/a.mov", as: .original)), "one string, the rest of the text form")
    }

    /// Spec 13 §8's table: undo `none` for all four, "passing channel lock".
    func test_noneOfTheFourIsUndoable() {
        for media in [MediaCommand.importFile(path: "/a", as: .set), .optimize(id: F.dawn), .original(job: "j-3c1d9a20", file: nil),
                      .cancel(job: "j-3c1d9a20", file: nil)] {
            XCTAssertFalse(media.isEdit, media.cmd)
            XCTAssertFalse(media.movesFiles, media.cmd)
            XCTAssertEqual(Command.media(media).undoClass, .none, media.cmd)
            XCTAssertEqual(Command.media(media).lockClass, .passes, media.cmd)
            XCTAssertEqual(Command.media(media).logKind, .runtime, media.cmd)
            XCTAssertTrue(MediaCommand.commandNames.contains(media.cmd), media.cmd)
        }
        // Spec 13 §9 — "`media delete set:…` moves no file", and is an edit as any delete is.
        XCTAssertTrue(MediaCommand.delete(id: S.walkIn, files: nil).isEdit)
        XCTAssertFalse(MediaCommand.delete(id: S.walkIn, files: nil).movesFiles)
        XCTAssertTrue(MediaCommand.delete(id: F.dawn, files: nil).movesFiles)
    }

    // MARK: - A set's id where a media id goes (Spec 2 §2)

    func test_aSetsIdGoesWhereverAMediaIdGoes() throws {
        let write = "channel 3 write media \(S.walkIn) loop gain -6"
        let command = try parse(write).get()
        XCTAssertEqual(command.mediaRef, S.walkIn)
        XCTAssertEqual(CommandText.print(command), write)
        XCTAssertEqual(try parse("channel 3 write media SET:5C1E0000-0000-4000-8000-000000000001").get().mediaRef, S.walkIn)
        // "`set:` and an audio set's UUID, never abbreviated".
        XCTAssertEqual(CommandText.parse("channel 3 write media set:5c1e00000000", options: ParseOptions(mediaIDs: [S.walkIn])).map(\.command).failure?.reason,
                       .badArgument)
        XCTAssertEqual(try OSCMapping.command(from: OSCMessage("/o/channel/3/write", [.string("media \(S.walkIn)")])).get().mediaRef, S.walkIn)
    }

    /// Spec 5 §4 as corrected 2026-12-23 — making a set is the one edit that names no item; any other is kept as read and
    /// never runs, so what is printed is always what was meant.
    func test_onlyMakingASetNamesNoItem() throws {
        let create = #"{ "cmd": "edit.create", "object": "media", "value": { "name": "Walk-in", "tracks": ["\#(S.songs[0])"] } }"#
        let made = try JSONCoding.decode(Command.self, from: JSONValue.parse(create))
        XCTAssertFalse(made.isInvalid)
        XCTAssertEqual(try parse(try XCTUnwrap(CommandText.print(made))).get(), made)
        for object in [#"{"cmd": "edit.set", "object": "media", "path": "defaults.gain", "value": -3}"#, #"{"cmd": "edit.delete", "object": "media"}"#] {
            XCTAssertTrue(try JSONCoding.decode(Command.self, from: JSONValue.parse(object)).isInvalid, object)
        }
    }

    // MARK: - What the validator refuses

    func reason(_ text: String, _ roots: (library: Library, machine: Machine) = AudioSetSample.roots()) -> RejectionReason? {
        guard let command = try? parse(text).get() else { return .malformed }
        return CommandValidator.validate(command, guard: nil, context: ValidationContext(library: roots.library, machine: roots.machine))?.reason
    }

    /// Spec 2 §8 as corrected 2026-12-23 — "a write of an audio set has no `in`, `out`, `sync` or timecode, `badValue`
    /// otherwise (Spec 13 §9)".
    func test_aWriteOfASetHasNoTrimsAndNoSync() {
        XCTAssertNil(reason("channel 2 write media \(S.walkIn)"))
        XCTAssertNil(reason("channel 2 write media \(S.walkIn) loop gain -6"))
        XCTAssertNil(reason("channel 2 write media \(S.walkIn) end clear transition 2 5.0 offset 5.0"))
        for option in ["in 0:05", "out 1:00", "sync 40"] {
            XCTAssertEqual(reason("channel 2 write media \(S.walkIn) \(option)"), .badValue, option)
            XCTAssertNil(reason("channel 2 write media \(F.dawn) \(option)"), option)
        }
        XCTAssertEqual(reason("channel 2 write media \(S.evening)"), .unknownMedia)
    }

    /// Spec 13 §9 — "`media replace` and `media optimize` don't take a set (`badValue`)"; §8 — an id neither index holds.
    func test_whichIdsEachCommandTakes() {
        XCTAssertNil(reason("media optimize \(F.dawn)"))
        XCTAssertNil(reason("media delete \(S.walkIn)"))
        XCTAssertEqual(reason("media optimize \(S.walkIn)"), .badValue)
        XCTAssertEqual(reason("media replace \(S.walkIn) \(F.dawn)"), .badValue)
        XCTAssertEqual(reason("media replace \(S.songs[0]) \(S.walkIn)"), .badValue)
        XCTAssertEqual(reason("media delete \(S.evening)"), .unknownObject)
        XCTAssertEqual(reason("media optimize sha256:" + String(repeating: "cd", count: 32)), .unknownObject)
        XCTAssertEqual(reason(#"media import "Staging/a.mov" original"#), .unreadable)
        XCTAssertNil(reason("media original j-3c1d9a20"), "whether the job is there is the engine's to say")
    }
}
