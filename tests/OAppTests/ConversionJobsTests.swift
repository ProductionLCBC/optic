import Foundation
import XCTest
import OCore
@testable import OApp

/// Spec 13 §12, "The app" — "Every row ...; a job begun before the app connected; Go Live, and what takes the offer
/// away; the folder's question": what the app knows of conversions (Spec 13 §5, §7, §8), before any view.
@MainActor
final class ConversionJobsTests: XCTestCase {
    typealias Importing = MediaImportsTests.Importing

    override func setUp() async throws {
        try await MainActor.run { try CatalogFile.install() }
    }

    private let fresh = "sha256:" + String(repeating: "ab", count: 32)
    private let american = Locale(identifier: "en_US")

    private func say(_ test: Importing, _ job: String, _ file: String, _ state: String, op: String = "import", _ more: [String: JSONValue] = [:]) {
        var event: [String: JSONValue] = ["topic": .string("media"), "op": .string(op), "job": .string(job), "file": .string(file), "state": .string(state)]
        event.merge(more) { $1 }
        test.rig.store.apply(event: "media", event, now: test.rig.clock.now)
    }

    private func converting(_ progress: Double, left: Int? = nil, paused: Bool = false) -> [String: JSONValue] {
        var more: [String: JSONValue] = ["for": .array([.string("hdr"), .string("rotated")]), "progress": .number(progress), "paused": .bool(paused)]
        if let left { more["secondsLeft"] = .number(Double(left)) }
        return more
    }

    private func done(_ id: String, _ outcome: String = "imported", _ more: [String: JSONValue] = [:]) -> [String: JSONValue] {
        ["outcome": .string(outcome), "id": .string(id)].merging(more) { $1 }
    }

    /// Something written to a channel meanwhile.
    private func write(_ test: Importing, _ words: String, on channel: Int) {
        test.rig.store.apply(event: "channels", ["topic": .string("channels"), "channel": .number(Double(channel)), "state": .string("showing"),
                                                 "content": .object(["kind": .string("text"), "label": .string(words), "fields": .object(["body": .string(words)])])],
                             now: test.rig.clock.now)
    }

    private func words(_ row: ImportRow?) -> String { row.map { ImportWording.row($0, locale: american) } ?? "" }

    // MARK: - A job's row

    /// Spec 13 §8 — ""Baptism.mov: converting… 42%, about 14 s left", ... and why at its end, "HDR, rotated"; "waiting to
    /// convert" in line; "converting… 42%, paused" while it gives way."
    func test_aRowSaysWhatTheConversionDoesAndWhy() throws {
        let test = try Importing()
        test.imports.importFiles(["/Users/x/Baptism.mov"])
        test.accept(job: "j-1")
        say(test, "j-1", "Baptism.mov", "hashing", ["progress": .number(0.5)])
        XCTAssertFalse(test.imports.rows[0].isConversion)
        say(test, "j-1", "Baptism.mov", "waiting", ["for": .array([.string("hdr"), .string("rotated")])])
        XCTAssertEqual(words(test.imports.rows.first), "Baptism.mov: waiting to convert")
        XCTAssertEqual(ImportWording.reasons(test.imports.rows[0].reasons), "HDR, rotated")
        XCTAssertTrue(test.imports.rows[0].offersOriginal)
        XCTAssertTrue(test.imports.rows[0].canCancel)
        say(test, "j-1", "Baptism.mov", "converting", converting(0))
        XCTAssertEqual(words(test.imports.rows.first), "Baptism.mov: converting… 0%")
        say(test, "j-1", "Baptism.mov", "converting", converting(0.42, left: 14))
        XCTAssertEqual(words(test.imports.rows.first), "Baptism.mov: converting… 42%, about 14 s left")
        say(test, "j-1", "Baptism.mov", "converting", converting(0.42, left: 61))
        XCTAssertEqual(words(test.imports.rows.first), "Baptism.mov: converting… 42%, about 2 min left")
        say(test, "j-1", "Baptism.mov", "converting", converting(0.42, left: 14, paused: true))
        XCTAssertEqual(words(test.imports.rows.first), "Baptism.mov: converting… 42%, paused")
        say(test, "j-1", "Baptism.mov", "copying", ["progress": .number(0.9)])
        XCTAssertFalse(test.imports.rows[0].isConversion, "too late to cancel it or to take the original")
        say(test, "j-1", "Baptism.mov", "done", done(fresh, "imported", ["for": .array([.string("hdr"), .string("rotated")])]))
        XCTAssertEqual(words(test.imports.rows.first), "Baptism.mov: imported")
        test.rig.clock.advance(by: 5.1)
        XCTAssertEqual(test.imports.rows, [])
        XCTAssertEqual(test.rig.sent.count, 1)
    }

    /// Spec 13 §5, "When it fails" — "it comes in as it is, and the row says so ... Otherwise the import is refused".
    func test_aConversionThatFailsIsSaidUntilItIsDismissed() throws {
        let test = try Importing()
        test.imports.importFiles(["/Users/x/Baptism.mov", "/Users/x/Lobby.mp4"])
        test.accept(job: "j-1", at: 0)
        test.accept(job: "j-2", at: 1)
        say(test, "j-1", "Baptism.mov", "converting", converting(0.5))
        say(test, "j-1", "Baptism.mov", "done", done(fresh, "imported", ["note": .string("notConverted")]))
        XCTAssertEqual(words(test.imports.rows.first), "Baptism.mov: couldn’t be converted, brought in as it is")
        say(test, "j-2", "Lobby.mp4", "waiting", ["for": .array([.string("codec")]), "format": .string("av01 video")])
        XCTAssertEqual(ImportWording.reasons(test.imports.rows[1].reasons, format: test.imports.rows[1].unplayable), "AV1")
        say(test, "j-2", "Lobby.mp4", "done", ["outcome": .string("refused"), "reason": .string("convertFailed"), "format": .string("av01 video")])
        XCTAssertEqual(words(test.imports.rows.last), "Lobby.mp4: not imported. Project O can’t play AV1, and it couldn’t be converted.")
        test.rig.clock.advance(by: 60)
        XCTAssertEqual(test.imports.rows.count, 2, "both are for reading")
        test.imports.dismissAll()
        XCTAssertEqual(test.imports.rows, [])
    }

    // MARK: - Use the Original and Cancel

    func test_useTheOriginalAndCancelAreSentForTheOneFile() throws {
        let test = try Importing()
        test.imports.importFiles(["/Users/x/Baptism.mov"])
        test.accept(job: "j-0a1b2c3d")
        let id = test.imports.rows[0].id
        test.imports.useOriginal(row: id)
        XCTAssertEqual(test.rig.sent.count, 1, "nothing to do before it waits or converts")
        say(test, "j-0a1b2c3d", "Baptism.mov", "converting", converting(0.42))
        test.imports.useOriginal(row: id)
        XCTAssertEqual(test.rig.commands.last, ["media original j-0a1b2c3d \"Baptism.mov\""])
        test.imports.cancelFromPool(row: id)
        XCTAssertEqual(test.rig.commands.last, ["media cancel j-0a1b2c3d \"Baptism.mov\""])
        XCTAssertEqual(test.rig.sent.last?.fields["source"], .string("ui"))
        say(test, "j-0a1b2c3d", "Baptism.mov", "done", ["outcome": .string("refused"), "reason": .string("canceled")])
        XCTAssertEqual(words(test.imports.rows.first), "Baptism.mov: canceled")
        test.rig.clock.advance(by: 5.1)
        XCTAssertEqual(test.imports.rows, [], "it was asked for: nothing to dismiss")
    }

    /// Spec 13 §8 — "Use the Original, disabled where the engine can't play it ("Project O can't play AV1")"; and under the
    /// lock the engine refuses both, "as those are".
    func test_useTheOriginalSaysWhyItCannot() throws {
        let test = try Importing()
        test.imports.importFiles(["/Users/x/Lobby.mp4", "/Users/x/Baptism.mov"])
        test.accept(job: "j-1", at: 0)
        test.accept(job: "j-2", at: 1)
        say(test, "j-1", "Lobby.mp4", "waiting", ["for": .array([.string("codec")]), "format": .string("av01 video")])
        say(test, "j-2", "Baptism.mov", "waiting", ["for": .array([.string("heavy")])])
        let lobby = test.imports.rows[0], baptism = test.imports.rows[1]
        XCTAssertEqual(test.imports.cannotUseOriginal(row: lobby), .unplayable(format: "av01 video"))
        XCTAssertEqual(ImportWording.cannotUseOriginal(.unplayable(format: "av01 video")), "Project O can’t play AV1")
        XCTAssertEqual(ImportWording.cannotUseOriginal(.unplayable(format: "wxyz video")), "Project O can’t play wxyz video", "one with no name here, as the engine says it")
        test.imports.useOriginal(row: lobby.id)
        XCTAssertEqual(test.rig.sent.count, 2)
        XCTAssertNil(test.imports.cannotUseOriginal(row: baptism))
        try test.lock()
        XCTAssertEqual(test.imports.cannotUseOriginal(row: baptism), .unavailable(.locked))
        test.imports.useOriginal(row: baptism.id)
        test.imports.cancelFromPool(row: baptism.id)
        XCTAssertEqual(test.rig.sent.count, 2)
    }

    /// Spec 13 §5 — "Cancel on a cue or a strip cell does what it does today: it drops what was to be written there, and the
    /// file still finishes into the pool."
    func test_aCellsCancelLetsGoOfTheFileAndThePoolsEndsIt() throws {
        let test = try Importing()
        let (verse, section) = test.rig.cell(1, 0)
        let key = MediaImports.key(list: Recorded.list42, cue: verse.uuid)
        test.imports.importFile("/Users/x/Baptism.mov", intoCue: verse, in: section, channel: 1)
        test.accept(job: "j-1")
        say(test, "j-1", "Baptism.mov", "converting", converting(0.42, left: 14))
        let note = try XCTUnwrap(test.imports.cueNotes[key])
        XCTAssertEqual(ImportWording.note(note, locale: american), "Baptism.mov: converting… 42%", "the row's words, without the time left")
        XCTAssertEqual(note.row, 1)
        test.imports.cancel(row: 1)
        XCTAssertNil(test.imports.cueNotes[key])
        XCTAssertEqual(test.rig.sent.count, 1, "the conversion goes on")
        XCTAssertTrue(test.imports.rows[0].canCancel, "and can still be ended from the pool")
        say(test, "j-1", "Baptism.mov", "done", done(fresh))
        XCTAssertEqual(test.rig.sent.count, 1, "nothing is written")

        // Ended from the pool, the cue's cell says so and writes nothing.
        test.imports.importFile("/Users/x/Baptism.mov", intoCue: verse, in: section, channel: 1)
        test.accept(job: "j-2")
        say(test, "j-2", "Baptism.mov", "waiting")
        test.imports.cancelFromPool(row: try XCTUnwrap(test.imports.rows.last?.id))
        say(test, "j-2", "Baptism.mov", "done", ["outcome": .string("refused"), "reason": .string("canceled")])
        XCTAssertEqual(test.imports.cueNotes[key], .refused("canceled"))
        test.rig.clock.advance(by: 5.1)
        XCTAssertNil(test.imports.cueNotes[key])
    }

    /// A cue takes the file whenever its conversion ends (Spec 10 §6), converted or not.
    func test_aCueIsWrittenOnceItsFileIsConverted() throws {
        let test = try Importing()
        let (verse, section) = test.rig.cell(1, 0)
        test.imports.importFile("/Users/x/Baptism.mov", intoCue: verse, in: section, channel: 1)
        test.accept(job: "j-1")
        say(test, "j-1", "Baptism.mov", "waiting")
        say(test, "j-1", "Baptism.mov", "converting", converting(0.9))
        XCTAssertEqual(test.rig.sent.count, 1)
        say(test, "j-1", "Baptism.mov", "done", done(fresh))
        XCTAssertEqual(test.rig.commands.last, ["edit list 42 cue \(verse.uuid) channel 1 write media \(fresh) transition 2 1.0 once"])
    }

    // MARK: - Jobs asked for elsewhere, and begun before

    /// "Every job is shown, whoever asked for it."
    func test_aJobFromSomewhereElseHasItsRow() throws {
        let test = try Importing()
        say(test, "j-9", "Lobby.mov", "converting", converting(0.1))
        XCTAssertEqual(words(test.imports.rows.first), "Lobby.mov: converting… 10%")
        XCTAssertTrue(test.imports.rows[0].offersOriginal)
        say(test, "j-9", "Lobby.mov", "done", done(fresh))
        XCTAssertEqual(words(test.imports.rows.first), "Lobby.mov: imported")
        test.rig.clock.advance(by: 5.1)
        XCTAssertEqual(test.imports.rows, [])
    }

    /// While an import of ours waits for its result, another's job is held until it is known whose it is, and neither is lost.
    func test_anothersJobIsToldApartFromOurs() throws {
        let test = try Importing()
        test.imports.importFiles(["/Users/x/Ours.mov"])
        say(test, "j-9", "Theirs.mov", "waiting")
        say(test, "j-1", "Ours.mov", "hashing", ["progress": .number(0)])
        XCTAssertEqual(test.imports.rows.map(\.name), ["Ours.mov"])
        test.accept(job: "j-1")
        XCTAssertEqual(test.imports.rows.map(\.name), ["Ours.mov", "Theirs.mov"])
        XCTAssertEqual(test.imports.rows.map(\.state), [.importing(progress: 0), .waiting])
        // And when ours is refused, what was held shows too.
        test.imports.importFiles(["/Users/x/Bad.mov"])
        say(test, "j-7", "Third.mov", "waiting")
        test.rig.answers[test.rig.answers.count - 1](.result(CommandOutcome(kind: .rejected, rejection: EngineRejection(code: "unreadable", message: ""))))
        XCTAssertEqual(test.imports.rows.map(\.name), ["Ours.mov", "Theirs.mov", "Bad.mov", "Third.mov"])
    }

    /// Spec 13 §8 — "Its answer gains `jobs` ..., so an app that connects in the middle shows them."
    func test_aJobBegunBeforeTheAppConnectedIsShown() throws {
        let test = try Importing()
        var answer = try RecordedAPI.load("media")
        var event: [String: JSONValue] = ["type": .string("event"), "topic": .string("media"), "op": .string("import"), "job": .string("j-5"),
                                          "file": .string("Opener.mov"), "state": .string("converting"), "seq": .number(5)]
        event.merge(converting(0.3, left: 90)) { $1 }
        answer["jobs"] = .array([.object(event)])
        test.rig.store.apply(media: answer)
        XCTAssertEqual(words(test.imports.rows.first), "Opener.mov: converting… 30%, about 2 min left")
        // Asked again, it is the same row.
        test.rig.store.apply(media: answer)
        XCTAssertEqual(test.imports.rows.count, 1)
        say(test, "j-5", "Opener.mov", "converting", converting(0.4))
        XCTAssertEqual(words(test.imports.rows.first), "Opener.mov: converting… 40%")
    }

    /// The connection closed and the engine went on: what was given up is followed again, and what waited on it isn't sent.
    func test_aConversionTheEngineWentOnWithIsFollowedAgain() throws {
        let test = try Importing()
        test.imports.importFiles(["/Users/x/Baptism.mov"])
        test.accept(job: "j-1")
        say(test, "j-1", "Baptism.mov", "converting", converting(0.3))
        test.rig.store.disconnected()
        XCTAssertEqual(test.imports.rows[0].state, .engineAway)
        try test.rig.connect()
        say(test, "j-1", "Baptism.mov", "converting", converting(0.6))
        XCTAssertEqual(words(test.imports.rows.first), "Baptism.mov: converting… 60%")
        XCTAssertEqual(test.imports.rows.count, 1)
    }

    // MARK: - Optimize (Spec 13 §7)

    func test_optimizesRowOffersOnlyCancelAndSaysItIsDone() throws {
        let test = try Importing()
        say(test, "j-2", "Ocean loop.mov", "converting", op: "optimize", ["for": .array([]), "progress": .number(0.2), "paused": .bool(false)])
        let row = try XCTUnwrap(test.imports.rows.first)
        XCTAssertEqual(words(row), "Ocean loop.mov: converting… 20%")
        XCTAssertFalse(row.offersOriginal, "the original stays where it is")
        XCTAssertTrue(row.canCancel)
        say(test, "j-2", "Ocean loop.mov", "done", op: "optimize", done(fresh))
        XCTAssertEqual(words(test.imports.rows.first), "Ocean loop.mov: optimized")
        say(test, "j-3", "Ocean loop.mov", "waiting", op: "optimize")
        say(test, "j-3", "Ocean loop.mov", "done", op: "optimize", ["outcome": .string("refused"), "reason": .string("diskFull")])
        XCTAssertEqual(words(test.imports.rows.last), "Ocean loop.mov: not optimized. The disk is full.")
        XCTAssertTrue(try XCTUnwrap(test.imports.rows.last).staysUntilDismissed)
    }

    // MARK: - A file dropped on a strip cell (Spec 13 §8; OP-13)

    private func dropped(_ test: Importing, on channel: Int = 3, job: String = "j-1") {
        test.imports.importFile("/Users/x/Baptism.mov", liveOn: channel)
        test.accept(job: job)
        say(test, job, "Baptism.mov", "converting", converting(0.9))
    }

    /// "but never goes live by itself after a conversion ... Go Live sends the write the drop would have sent."
    func test_aConvertedFileWaitsForGoLive() throws {
        let test = try Importing()
        dropped(test)
        XCTAssertEqual(test.imports.stripNotes[3].map { ImportWording.note($0, locale: american) }, "Baptism.mov: converting… 90%")
        say(test, "j-1", "Baptism.mov", "done", done(fresh))
        XCTAssertEqual(test.rig.sent.count, 1, "it doesn't go live by itself")
        XCTAssertEqual(test.imports.stripNotes[3], .ready(name: "Baptism.mov"))
        XCTAssertEqual(ImportWording.note(.ready(name: "Baptism.mov")), "Baptism.mov is ready")
        test.rig.clock.advance(by: 600)
        XCTAssertNotNil(test.imports.offers[3], "it waits as long as it takes")
        // A live write works under the lock (Spec 10 §12).
        try test.lock()
        test.imports.goLive(offerOn: 3)
        XCTAssertEqual(test.rig.commands.last, ["channel 3 write media \(fresh)"])
        XCTAssertEqual(test.rig.sent.last?.fields["source"], .string("ui"))
        XCTAssertNil(test.imports.stripNotes[3])
        XCTAssertNil(test.imports.offers[3])
        test.imports.goLive(offerOn: 3)
        XCTAssertEqual(test.rig.sent.count, 2, "once")
    }

    /// "It is so for any file that waited or converted, one brought in with Use the Original among them", a file that only
    /// waited for another's conversion too.
    func test_aFileThatOnlyWaitedIsOfferedToo() throws {
        let test = try Importing()
        test.imports.importFile("/Users/x/Baptism.mov", liveOn: 3)
        test.accept(job: "j-1")
        say(test, "j-1", "Baptism.mov", "waiting")
        say(test, "j-1", "Baptism.mov", "done", done(fresh, "known"))
        XCTAssertNotNil(test.imports.offers[3])
        test.imports.withdraw(offerOn: 3)
        XCTAssertNil(test.imports.stripNotes[3])
        XCTAssertEqual(test.rig.sent.count, 1, "Dismiss sends nothing")
    }

    /// "The offer goes when anything else is written to the channel, or it is cleared."
    func test_whatTakesTheOfferAway() throws {
        let test = try Importing()
        dropped(test)
        say(test, "j-1", "Baptism.mov", "done", done(fresh))
        // Another channel's write, and the same content a second later, leave it.
        write(test, "elsewhere", on: 2)
        XCTAssertNotNil(test.imports.offers[3])
        write(test, "9:41", on: 3)
        XCTAssertNil(test.imports.offers[3])
        XCTAssertNil(test.imports.stripNotes[3])

        // Cleared.
        dropped(test, job: "j-2")
        say(test, "j-2", "Baptism.mov", "done", done(fresh))
        XCTAssertNotNil(test.imports.offers[3])
        test.rig.store.apply(event: "channels", ["topic": .string("channels"), "channel": .number(3), "state": .string("empty"), "content": .null], now: test.rig.clock.now)
        XCTAssertNil(test.imports.offers[3])

        // Another file dropped there takes its place, once it is in: refused, the first is still ready.
        dropped(test, job: "j-3")
        say(test, "j-3", "Baptism.mov", "done", done(fresh))
        test.imports.importFile("/Users/x/Other.txt", liveOn: 3)
        XCTAssertEqual(test.imports.stripNotes[3], .importing(row: try XCTUnwrap(test.imports.rows.last?.id), progress: nil))
        test.accept(job: "j-4")
        say(test, "j-4", "Other.txt", "done", ["outcome": .string("refused"), "reason": .string("unsupported")])
        XCTAssertEqual(test.imports.stripNotes[3], .refused("unsupported"))
        test.rig.clock.advance(by: 5.1)
        XCTAssertEqual(test.imports.stripNotes[3], .ready(name: "Baptism.mov"), "the refusal has had its five seconds")
        test.imports.importFile("/Users/x/Other.mov", liveOn: 3)
        test.accept(job: "j-6")
        let sent = test.rig.sent.count
        say(test, "j-6", "Other.mov", "done", done("sha256:" + String(repeating: "cd", count: 32)))
        XCTAssertEqual(test.rig.sent.count, sent + 1, "a plain import goes live by itself")
        XCTAssertNil(test.imports.offers[3])
        XCTAssertNil(test.imports.stripNotes[3])

        // The channel changed while it was converting: it is said, and nothing is offered.
        dropped(test, on: 1, job: "j-5")
        write(test, "words", on: 1)
        say(test, "j-5", "Baptism.mov", "done", done(fresh))
        XCTAssertNil(test.imports.offers[1])
        XCTAssertEqual(test.imports.stripNotes[1], .notSent(.channelChanged(channel: 1)))
    }

    /// What is said of a cell for a few seconds stands over what waits there, and never takes it away.
    func test_aRefusalLeavesWhatStoodThere() throws {
        let test = try Importing()
        dropped(test)
        say(test, "j-1", "Baptism.mov", "done", done(fresh))
        test.imports.say(.cannot(.dropOnThePool), onChannel: 3)
        XCTAssertEqual(test.imports.stripNotes[3], .cannot(.dropOnThePool))
        test.rig.clock.advance(by: 5.1)
        XCTAssertEqual(test.imports.stripNotes[3], .ready(name: "Baptism.mov"))
        test.imports.withdraw(offerOn: 3)
        XCTAssertNil(test.imports.stripNotes[3])

        let (verse, section) = test.rig.cell(1, 0)
        let key = MediaImports.key(list: Recorded.list42, cue: verse.uuid)
        test.imports.importFile("/Users/x/Baptism.mov", intoCue: verse, in: section, channel: 1)
        test.accept(job: "j-2")
        say(test, "j-2", "Baptism.mov", "converting", converting(0.4))
        test.imports.say(.cannot(.dropOnThePool), onCue: key)
        say(test, "j-2", "Baptism.mov", "converting", converting(0.5))
        XCTAssertEqual(test.imports.cueNotes[key], .cannot(.dropOnThePool), "it is read for its five seconds")
        test.rig.clock.advance(by: 5.1)
        XCTAssertEqual(test.imports.cueNotes[key].map { ImportWording.note($0, locale: american) }, "Baptism.mov: converting… 50%")
    }

    /// Two files for one place: the newer has it, and the one before goes on into the pool alone.
    func test_aSecondFileForTheSamePlaceTakesTheFirstsPlace() throws {
        let test = try Importing()
        dropped(test)
        test.imports.importFile("/Users/x/Other.mov", liveOn: 3)
        test.accept(job: "j-2")
        say(test, "j-1", "Baptism.mov", "done", done(fresh))
        XCTAssertNil(test.imports.offers[3], "the first isn't offered over the second")
        XCTAssertNil(test.imports.rows[0].pending)
        let other = "sha256:" + String(repeating: "cd", count: 32)
        say(test, "j-2", "Other.mov", "done", done(other))
        XCTAssertEqual(test.rig.commands.last, ["channel 3 write media \(other)"])

        let (verse, section) = test.rig.cell(1, 0)
        let sent = test.rig.sent.count
        test.imports.importFile("/Users/x/Baptism.mov", intoCue: verse, in: section, channel: 1)
        test.accept(job: "j-3")
        test.imports.importFile("/Users/x/Loop.mov", intoCue: verse, in: section, channel: 2)
        test.accept(job: "j-4")
        test.imports.importFile("/Users/x/Other.mov", intoCue: verse, in: section, channel: 1)
        test.accept(job: "j-5")
        say(test, "j-5", "Other.mov", "done", done(other))
        say(test, "j-3", "Baptism.mov", "done", done(fresh))
        say(test, "j-4", "Loop.mov", "done", done(fresh))
        XCTAssertEqual(test.rig.commands.suffix(2), [["edit list 42 cue \(verse.uuid) channel 1 write media \(other) transition 2 1.0 once"],
                                                     ["edit list 42 cue \(verse.uuid) channel 2 write media \(fresh)"]],
                       "the last file for each channel, and not the first one after it")
        XCTAssertEqual(test.rig.sent.count, sent + 5)
    }

    /// "The offer goes when anything else is written to the channel": not when the clip there has its end changed, or its file
    /// goes missing.
    func test_aChangeOfWhatPlaysThereLeavesTheOffer() throws {
        let test = try Importing()
        func clip(loop: Bool, missing: Bool = false, ref: String = "sha256:55c8") {
            test.rig.store.apply(event: "channels", ["topic": .string("channels"), "channel": .number(3), "state": .string("playing"), "content": .object([
                "kind": .string("media"), "ref": .string(ref), "label": .string("Ocean.mov"), "missing": .bool(missing), "hasPicture": .bool(true),
                "hasAudio": .bool(false), "loop": .bool(loop), "endBehavior": .string(loop ? "loop" : "hold"), "durationMs": .number(9000), "positionMs": .number(10)])],
                                 now: test.rig.clock.now)
        }
        clip(loop: true)
        dropped(test)
        clip(loop: false)
        say(test, "j-1", "Baptism.mov", "done", done(fresh))
        XCTAssertNotNil(test.imports.offers[3])
        clip(loop: false, missing: true)
        XCTAssertNotNil(test.imports.offers[3])
        clip(loop: false, ref: "sha256:0001")
        XCTAssertNil(test.imports.offers[3])
    }

    /// Spec 10 §6 — the edit "follows the cue by its uuid", whatever the grid has browsed to while the file was converted.
    func test_theListACueIsInIsHeldUntilItsFileHasComeIn() throws {
        let test = try Importing()
        let (verse, section) = test.rig.cell(1, 0)
        test.imports.importFile("/Users/x/Baptism.mov", intoCue: verse, in: section, channel: 1)
        test.accept(job: "j-1")
        say(test, "j-1", "Baptism.mov", "converting", converting(0.2))
        XCTAssertEqual(test.imports.awaitedLists, [Recorded.list42])
        test.rig.model.browse(.list(Recorded.list7))
        XCTAssertEqual(test.rig.held.last?.contains(Recorded.list42), true)
        say(test, "j-1", "Baptism.mov", "done", done(fresh))
        XCTAssertEqual(test.rig.commands.last, ["edit list 42 cue \(verse.uuid) channel 1 write media \(fresh) transition 2 1.0 once"])
        XCTAssertEqual(test.imports.awaitedLists, [])
        // Let go of from its cell, it holds nothing.
        test.imports.importFile("/Users/x/Baptism.mov", intoCue: verse, in: section, channel: 1)
        XCTAssertEqual(test.imports.awaitedLists, [Recorded.list42])
        test.imports.cancel(row: try XCTUnwrap(test.imports.rows.last?.id))
        XCTAssertEqual(test.imports.awaitedLists, [])
    }

    /// What is under way has the header's first rows, a refusal one of its own, and what ended well what is left.
    func test_theHeadersRowsAreInTheOrderTheyAreWanted() throws {
        let test = try Importing()
        func names(_ limit: Int) -> [String] { test.imports.shown(limit: limit).map(\.name) }
        for (job, name) in [("j-1", "Bad 1"), ("j-2", "Bad 2"), ("j-3", "Bad 3")] {
            say(test, job, name, "done", ["outcome": .string("refused"), "reason": .string("unsupported")])
        }
        say(test, "j-4", "Fine", "done", done(fresh))
        XCTAssertEqual(names(3), ["Bad 1", "Bad 2", "Bad 3"])
        for (job, name) in [("j-5", "One"), ("j-6", "Two"), ("j-7", "Three")] { say(test, job, name, "waiting") }
        XCTAssertEqual(names(3), ["One", "Two", "Bad 1"])
        XCTAssertEqual(names(1), ["One"], "a collapsed pool has the one that can still be canceled")
        XCTAssertEqual(Set(names(20)), ["One", "Two", "Three", "Bad 1", "Bad 2", "Bad 3", "Fine"])
        XCTAssertEqual(names(20).last, "Fine")
    }

    /// Spec 13 §9 — a folder is known by its first file that isn't a song: a folder of ten thousand pictures isn't listed on
    /// the way to that.
    func test_aFolderIsReadOnlyAsFarAsItMustBe() throws {
        let test = try Importing()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("songs-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Disc 2"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent(".hidden"), withIntermediateDirectories: true)
        for name in ["a.m4a", "Disc 2/b.m4a", ".DS_Store", ".hidden/c.jpg"] { try Data().write(to: folder.appendingPathComponent(name)) }
        XCTAssertEqual(Set(try XCTUnwrap(test.imports.folderFiles(folder.path) { _ in true })), ["a.m4a", "Disc 2/b.m4a"], "by its path, at any depth, and nothing hidden")
        XCTAssertEqual(test.imports.songs(inFolder: folder.path), 2)
        for number in 0..<50 { try Data().write(to: folder.appendingPathComponent("p\(number).jpg")) }
        XCTAssertNil(test.imports.songs(inFolder: folder.path))
        XCTAssertEqual(test.imports.folderFiles(folder.path) { _ in false }?.count, 1)
        XCTAssertNil(test.imports.folderFiles(folder.path + "/gone") { _ in true }, "one that can't be read isn't an empty one")
    }

    // MARK: - The original later (Spec 13 §5; OP-6)

    /// "When that comes back `known` as the very item being replaced, it stages the file again and sends `media import
    /// "PATH" original` ... Then it sends `media replace`".
    func test_replaceWithTheOriginalBringsTheOriginalBack() throws {
        let test = try Importing()
        let converted = try XCTUnwrap(test.rig.store.media.first?.id)
        test.imports.importFile("/Users/x/Baptism.mov", replacing: converted)
        test.accept(job: "j-1")
        say(test, "j-1", "Baptism.mov", "done", done(converted, "known"))
        XCTAssertEqual(test.stager.staged, ["/Users/x/Baptism.mov", "/Users/x/Baptism.mov"], "the first copy went with its import")
        XCTAssertEqual(test.rig.commands.last, ["media import \"/staging/Baptism.mov\" original"])
        XCTAssertEqual(test.imports.rows.count, 1)
        test.accept(job: "j-2")
        say(test, "j-2", "Baptism.mov", "done", done(fresh))
        XCTAssertEqual(test.rig.commands.last, ["media replace \(converted) \(fresh)"])
        XCTAssertEqual(words(test.imports.rows.first), "Baptism.mov: imported")
    }

    /// The item's own file, chosen to replace it: asked for once more as it is, and then there is nothing to replace.
    func test_replacingAnItemWithItselfSendsNoReplace() throws {
        let test = try Importing()
        let item = try XCTUnwrap(test.rig.store.media.first?.id)
        test.imports.importFile("/Users/x/dawn.mp4", replacing: item)
        test.accept(job: "j-1")
        say(test, "j-1", "dawn.mp4", "done", done(item, "known"))
        test.accept(job: "j-2")
        say(test, "j-2", "dawn.mp4", "done", done(item, "known"))
        XCTAssertEqual(test.rig.sent.count, 2)
        XCTAssertEqual(test.imports.rows.first?.state, .done(known: true))
    }

    // MARK: - A folder of songs (Spec 13 §9; OP-8)

    private func folders(_ test: Importing, _ files: [String: [String]]) {
        test.imports.isFolder = { files[$0] != nil }
        // As far as the first one that says no, as the disk is read.
        test.imports.folderFiles = { path, goesOn in
            let all = files[path] ?? []
            return Array(all.prefix((all.firstIndex { !goesOn($0) } ?? all.count) + 1))
        }
    }

    /// "asks first: "Walk-in: 12 songs", with One Set, the default, and Separate Files (choice OP-8). One Set sends `media
    /// import "PATH" set`."
    func test_aFolderOfSongsAsksOneSetOrSeparateFiles() throws {
        let test = try Importing()
        folders(test, ["/m/Walk-in": ["01 Morning.m4a", "02 Harbor.mp3", "03 Ocean.wav"]])
        var asked: [String] = []
        var answer: (@MainActor (FolderAnswer?) -> Void)?
        test.imports.askFolder = { name, songs, then in
            asked.append("\(name): \(songs)")
            answer = then
        }
        test.imports.importFiles(["/m/Walk-in"])
        XCTAssertEqual(asked, ["Walk-in: 3"])
        XCTAssertEqual(test.rig.sent.count, 0, "nothing until it is answered")
        answer?(.oneSet)
        XCTAssertEqual(test.rig.commands.last, ["media import \"/staging/Walk-in\" set"])
        test.accept(job: "j-1")
        for song in ["Walk-in/01 Morning.m4a", "Walk-in/02 Harbor.mp3"] { say(test, "j-1", song, "done", done(fresh)) }
        say(test, "j-1", "Walk-in", "done", done("set:5c1e0000-0000-4000-8000-000000000001"))
        XCTAssertEqual(words(test.imports.rows.last), "Walk-in: in the pool as an audio set")

        test.imports.importFiles(["/m/Walk-in"])
        answer?(.separateFiles)
        XCTAssertEqual(test.rig.commands.last, ["media import \"/staging/Walk-in\""])
        let sent = test.rig.sent.count
        test.imports.importFiles(["/m/Walk-in"])
        answer?(nil)
        XCTAssertEqual(test.rig.sent.count, sent, "Cancel brings in nothing")
        XCTAssertEqual(asked.count, 3)
    }

    /// "A folder ... that holds two or more files, all of them sound, asks ... Any other folder comes in as files."
    func test_anyOtherFolderComesInAsFiles() throws {
        let test = try Importing()
        folders(test, ["/m/One": ["a.m4a"], "/m/Mixed": ["a.m4a", "b.m4a", "cover.jpg"], "/m/Empty": [], "/m/Two": ["a.mp3", "b.aif"], "/m/Three": ["a.mp3", "b.aif", "c.wav"]])
        var asked: [String] = []
        var answers: [@MainActor (FolderAnswer?) -> Void] = []
        test.imports.askFolder = { name, _, then in
            asked.append(name)
            answers.append(then)
        }
        test.imports.importFiles(["/m/One", "/m/Two", "/m/Mixed", "/m/Three", "/m/Empty", "/m/song.mp3"])
        XCTAssertEqual(test.rig.commands, [["media import \"/staging/One\""], ["media import \"/staging/Mixed\""], ["media import \"/staging/song.mp3\""]])
        XCTAssertEqual(test.imports.rows.filter(\.staysUntilDismissed).map { ImportWording.row($0) }, ["Empty: there’s nothing in the folder"],
                       "nothing would ever be said of it")
        XCTAssertEqual(asked, ["Two"], "one question at a time")
        answers[0](nil)
        XCTAssertEqual(asked, ["Two", "Three"])
        // The lock came on while the question stood: the pool says so.
        try test.lock()
        answers[1](.oneSet)
        XCTAssertEqual(test.rig.sent.count, 3)
        XCTAssertEqual(test.rig.model.notices[.pool], .notSent(.unavailable(.locked)))
    }

    // MARK: - The selected item's details, and an item's needs

    func test_theDetailsSayWhatWasConvertedAndWhenTheSoundEnds() throws {
        func details(_ optimized: MediaOptimized?, sound: Int? = nil, picture: Int? = nil) -> String {
            var item = MediaItem(entry: MediaEntry(id: fresh, path: "imports/Testimony.mov", kind: .video, size: 1, durationMs: 134_000, width: 1080, height: 1920,
                                                   hasAudio: true, codec: "hvc1", optimized: optimized))
            item.soundEndMs = sound
            item.pictureEndMs = picture
            return ImportWording.details(item, locale: american)
        }
        let plain = "Testimony.mov · 1080 × 1920 · 2:14 · hvc1 · sound"
        XCTAssertEqual(details(nil), plain)
        XCTAssertEqual(details(MediaOptimized(from: "", reasons: ["hdr", "rotated"], silenceMs: 800)),
                       plain + " · converted from HDR, rotated · sound ended 0.8 s before the picture, silence added")
        XCTAssertEqual(details(MediaOptimized(from: "", reasons: ["hdr"], silenceMs: 500)), plain + " · converted from HDR", "half a second is not over it")
        XCTAssertEqual(details(MediaOptimized(from: "", reasons: [])), plain + " · converted")
        XCTAssertEqual(details(nil, sound: 133_200, picture: 134_000), plain + " · sound ends 0.8 s before the picture")
        XCTAssertEqual(details(nil, sound: 136_000, picture: 134_000), plain + " · sound ends 2 s after the picture")
        XCTAssertEqual(details(nil, sound: 133_600, picture: 134_000), plain)
    }

    func test_theMediaQuerysNeedsAndEndsAreRead() throws {
        let answer: [String: JSONValue] = ["media": .array([.object([
            "id": .string(fresh), "path": .string("a.mov"), "kind": .string("video"), "size": .number(1), "index": .string("library"), "presence": .string("ok"),
            "needs": .array([.string("rotated"), .string("aReasonOfALaterVersion")]), "soundEndMs": .number(1000), "pictureEndMs": .number(2000),
        ])])]
        let item = try XCTUnwrap(MediaItem.items(answer: answer).items.first)
        XCTAssertEqual(item.needs, [.rotated])
        XCTAssertEqual(item.soundEndMs, 1000)
        XCTAssertEqual(item.pictureEndMs, 2000)
        XCTAssertEqual(ImportWording.tag(.rotated), "Rotated")
        XCTAssertEqual(OptimizeReason.allCases.map(ImportWording.tag),
                       ["HDR", "Wide color", "Rotated", "Interlaced", "Stretched", "Over 4096", "No decoder", "another format", "very large"])
        XCTAssertEqual(MediaUseCount(answer: ["cues": .number(1), "sets": .number(2)]).total, 3)
        XCTAssertEqual(EditWording.uses(MediaUseCount(cues: 1, sets: 2), locale: american), "1 cue and 2 audio sets")
    }
}
