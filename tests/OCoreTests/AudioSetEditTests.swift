import Foundation
import XCTest
@testable import OCore

/// Spec 13 §9 — making, editing and deleting an audio set as edits: "`edit
/// media create {"name": "Walk-in", "tracks": […]}`. The engine picks the
/// UUID, the log keeps it, and the inverse removes the set"; "Save sends what
/// changed as one group ... All are undone as one step"; "`media delete
/// set:…` moves no file. The entry keeps `deletedAt` ... and undo brings it
/// back." And Spec 5 §3, §4 and §6 as corrected for it.
final class AudioSetEditTests: XCTestCase {
    typealias F = FixtureLibrary
    typealias S = AudioSetSample

    static func create(_ name: String = "Evening", _ tracks: [Int] = [3, 0], _ more: String = "") -> String {
        let list = tracks.map { "\"\(S.songs[$0])\"" }.joined(separator: ", ")
        return "edit media create { \(more)\"name\": \"\(name)\", \"tracks\": [\(list)] }"
    }

    var picked: String { MediaID.set(Edits.pick(1)) }

    // MARK: - Making one

    func test_createMakesASetTheEnginePicksTheIdOf() throws {
        var edits = S.edits()
        let outcome = try XCTUnwrap(edits.apply(Self.create()).first)
        let made = try XCTUnwrap(edits.library.mediaIndex.entry(picked))
        XCTAssertEqual(made.kind, .audioSet)
        XCTAssertEqual(made.name, "Evening")
        XCTAssertEqual(made.tracks, [S.songs[3], S.songs[0]])
        XCTAssertEqual(made.crossfadeMs, 4000, "4,000 at first")
        XCTAssertEqual(made.defaults, MediaDefaults(loop: true), "Loop, which a new set has (choice OP-10)")
        XCTAssertEqual(made.folder, "imports", "where an import goes, when the edit names none")
        XCTAssertEqual(made.path, "")
        XCTAssertEqual(made.size, 0)
        XCTAssertNil(made.durationMs)
        XCTAssertTrue(made.hasAudio)
        XCTAssertEqual(made.addedAt, "2026-12-23T15:00:00Z")
        XCTAssertEqual(outcome.changes, [LibraryChange(object: "media", address: ["media": .string(picked)])])
        // "the log keeps it, and the inverse removes the set".
        XCTAssertEqual(outcome.logged.address, .media(picked))
        XCTAssertEqual(outcome.inverse, EditCommand(.media(picked), .delete))
        edits.undo([outcome])
        XCTAssertNil(edits.library.mediaIndex.entry(picked), "gone, not marked deleted")
        // Run again as logged, it is the same set.
        _ = try edits.run(outcome.logged, restoring: true).get()
        XCTAssertEqual(edits.library.mediaIndex.entry(picked), made)
    }

    /// The plan's reading — "`edit media create` also takes the crossfade, the folder and the defaults, so a new set saves
    /// as one edit."
    func test_createTakesTheRestOfASetToo() throws {
        var edits = S.edits()
        edits.apply("edit media create { \"crossfadeMs\": 0, \"defaults\": { \"defaultChannel\": 2, \"end\": { \"action\": \"clear\" }, "
            + "\"gain\": -6, \"loop\": false }, \"folder\": \"imports/Evenings\", \"name\": \"  Evening \", \"tracks\": [\"\(S.songs[3])\"] }")
        let made = try XCTUnwrap(edits.library.mediaIndex.entry(picked))
        XCTAssertEqual(made.crossfadeMs, 0)
        XCTAssertEqual(made.name, "Evening", "spaces around it dropped, as a playlist's title's are")
        XCTAssertEqual(made.folder, "imports/Evenings")
        XCTAssertEqual(made.defaults, MediaDefaults(loop: false, gain: -6, defaultChannel: 2, end: EndAction(action: .clear)))
        edits.apply(Self.create("Quiet", [3], "\"defaults\": { \"gain\": -12 }, "))
        XCTAssertEqual(edits.library.mediaIndex.entry(MediaID.set(Edits.pick(2)))?.defaults, MediaDefaults(loop: true, gain: -12), "it still loops")
        assertRoundTripOnSets([Self.create()])
        assertRoundTripOnSets([Self.create("Evening", [0, 0, 1])])
    }

    func test_whatCreateRefuses() {
        var edits = S.edits()
        func refused(_ text: String, _ reason: RejectionReason, _ why: String = "", line: UInt = #line) {
            XCTAssertEqual(edits.refuse(text, line: line)?.reason, reason, why, line: line)
        }
        refused("edit media create", .badValue, "a name and a song")
        refused("edit media create { \"tracks\": [\"\(S.songs[0])\"] }", .badValue, "a name")
        refused(Self.create("  "), .badValue)
        refused("edit media create { \"name\": \"Evening\" }", .badValue, "a song")
        refused(Self.create("Evening", []), .badValue, "an empty list")
        refused("edit media create { \"name\": \"Evening\", \"tracks\": [7] }", .badValue)
        refused("edit media create { \"name\": \"Evening\", \"tracks\": [\"song\"] }", .badValue)
        refused("edit media create { \"name\": \"Evening\", \"tracks\": [\"\(F.dawn)\"] }", .badValue, "a video isn't a song")
        refused("edit media create { \"name\": \"Evening\", \"tracks\": [\"\(S.walkIn)\"] }", .badValue, "nor is a set")
        refused("edit media create { \"name\": \"Evening\", \"tracks\": [\"sha256:\(String(repeating: "cd", count: 32))\"] }", .unknownReference)
        refused(Self.create("Evening", [0], "\"crossfadeMs\": 15001, "), .badValue)
        refused(Self.create("Evening", [0], "\"crossfadeMs\": -1, "), .badValue)
        refused(Self.create("Evening", [0], "\"crossfadeMs\": 1.5, "), .badValue)
        refused(Self.create("Evening", [0], "\"shuffle\": true, "), .unknownPath)
        refused(Self.create("Evening", [0], "\"defaults\": { \"trimInMs\": 500 }, "), .badValue)
        refused(Self.create("Evening", [0], "\"defaults\": { \"defaultChannel\": 99 }, "), .unknownReference)
        refused("edit media \(S.walkIn) create { \"name\": \"Evening\", \"tracks\": [\"\(S.songs[0])\"] }", .duplicate)
        refused("edit media \(F.dawn) create { \"name\": \"Evening\", \"tracks\": [\"\(S.songs[0])\"] }", .badValue, "only a set is created")
    }

    // MARK: - Which index (Spec 13 §9)

    /// "A new set goes into the library index on a machine that may write it, and into the machine index when any of its
    /// songs is only on this machine."
    func test_whereANewSetGoes() throws {
        var edits = S.edits()
        let local = "sha256:" + String(repeating: "abcd", count: 16)
        edits.machine.mediaLocal.add(MediaEntry(id: local, path: "Local.m4a", kind: .audio, size: 10, durationMs: 30_000, hasAudio: true))
        edits.apply(Self.create())
        XCTAssertNotNil(edits.library.mediaIndex.entry(MediaID.set(Edits.pick(1))))
        edits.apply("edit media create { \"name\": \"Mine\", \"tracks\": [\"\(S.songs[0])\", \"\(local)\"] }")
        XCTAssertNil(edits.library.mediaIndex.entry(MediaID.set(Edits.pick(2))))
        XCTAssertNotNil(edits.machine.mediaLocal.entry(MediaID.set(Edits.pick(2))))
        // "A library set never names such a song, since other campuses don't have it: adding one is refused with `unknownReference`."
        XCTAssertEqual(edits.refuse("edit media \(S.walkIn) tracks [\"\(S.songs[0])\", \"\(local)\"]")?.reason, .unknownReference)
        edits.apply("edit media \(MediaID.set(Edits.pick(2))) tracks [\"\(local)\", \"\(S.songs[1])\"]")

        // Where the masters are read-only it is the machine's own, naming the library's songs; the library's sets stay as they are.
        var readOnly = S.edits(writable: false)
        readOnly.apply(Self.create())
        XCTAssertNotNil(readOnly.machine.mediaLocal.entry(MediaID.set(Edits.pick(1))))
        XCTAssertEqual(readOnly.refuse("edit media \(S.walkIn) name \"Pre-service\"")?.reason, .readOnlyLibrary)
        readOnly.apply("edit media \(MediaID.set(Edits.pick(1))) name \"Pre-service\"")
        // The lock refuses it as it does every edit.
        edits.machine.settings.operatorLock.enabled = true
        XCTAssertEqual(edits.refuse(Self.create())?.reason, .operatorLock)
    }

    // MARK: - Editing one

    func test_itsNameSongsAndCrossfadeAreSet() throws {
        var edits = S.edits()
        let named = try XCTUnwrap(edits.apply("edit media \(S.walkIn) name \"Pre-service\"").first)
        XCTAssertEqual(named.inverse, EditCommand(.media(S.walkIn), .set(path: "name", value: .string("Walk-in"))))
        XCTAssertEqual(named.changes, [LibraryChange(object: "media", address: ["media": .string(S.walkIn)], paths: ["name"])])
        edits.apply("edit media \(S.walkIn) tracks [\"\(S.songs[2])\", \"\(S.songs[2])\", \"\(S.songs[3])\"]")
        edits.apply("edit media \(S.walkIn) crossfadeMs 0")
        let set = try XCTUnwrap(edits.library.mediaIndex.entry(S.walkIn))
        XCTAssertEqual(set.name, "Pre-service")
        XCTAssertEqual(set.tracks, [S.songs[2], S.songs[2], S.songs[3]], "the same one twice if wanted")
        XCTAssertEqual(set.crossfadeMs, 0)
        XCTAssertTrue(try XCTUnwrap(edits.apply("edit media \(S.walkIn) crossfadeMs 0").first).isNoop)
        assertRoundTripOnSets(["edit media \(S.walkIn) name \"Pre-service\"", "edit media \(S.walkIn) tracks [\"\(S.songs[3])\"]",
                               "edit media \(S.walkIn) crossfadeMs 15000", "edit media \(S.walkIn) defaults.gain -3",
                               "edit media \(S.walkIn) defaults.loop false", "edit media \(S.walkIn) defaults.end { \"action\": \"clear\" }",
                               "edit media \(S.walkIn) defaults.defaultChannel 2"])
    }

    func test_whatAnEditOfASetRefuses() {
        var edits = S.edits()
        func refused(_ rest: String, _ reason: RejectionReason, _ why: String = "", line: UInt = #line) {
            XCTAssertEqual(edits.refuse("edit media \(S.walkIn) \(rest)", line: line)?.reason, reason, why, line: line)
        }
        refused("name \"\"", .badValue)
        refused("name 7", .badValue)
        refused("unset name", .badValue)
        refused("tracks []", .badValue, "a set has at least one song")
        refused("unset tracks", .badValue)
        refused("tracks \"\(S.songs[0])\"", .badValue)
        refused("tracks [\"\(F.dawn)\"]", .badValue)
        refused("tracks [\"sha256:\(String(repeating: "cd", count: 32))\"]", .unknownReference)
        refused("crossfadeMs 15001", .badValue)
        refused("crossfadeMs null", .badValue)
        refused("unset crossfadeMs", .badValue)
        // "Its trims, grade, sync offset, thumbnail frame and timecode can't be set: `badValue`".
        for field in ["trimInMs 500", "trimOutMs 9000", "grade 1", "syncOffsetMs 40", "thumbnailMs 0", "timecode { \"follow\": \"song\" }"] { refused("defaults.\(field)", .badValue, field) }
        refused("folder \"imports\"", .readOnlyField)
        refused("durationMs 5", .readOnlyField)
        refused("shuffle true", .unknownPath)
        refused("delete", .badValue, "media delete is the media command")
        // The parts of a set are a set's alone.
        XCTAssertEqual(edits.refuse("edit media \(F.dawn) name \"Dawn\"")?.reason, .unknownPath)
        XCTAssertEqual(edits.refuse("edit media \(S.songs[0]) tracks [\"\(S.songs[1])\"]")?.reason, .unknownPath)
    }

    /// Spec 8 §5 — an offset is "no longer than the item's `durationMs`", which for a set is worked out: 200, 120 and 90 s,
    /// each start 4 s before the last end, is 402 s.
    func test_anEndActionsOffsetIsHeldToTheSetsLength() {
        var edits = S.edits()
        edits.apply("edit media \(S.walkIn) defaults.end { \"action\": \"clear\", \"offsetMs\": 402000 }")
        XCTAssertEqual(edits.refuse("edit media \(S.walkIn) defaults.end { \"action\": \"clear\", \"offsetMs\": 402001 }")?.reason, .badValue)
    }

    /// A list keeps a song that has gone since: an edit never adds a broken reference, and never has to remove one first.
    func test_aSongThatWentMayStayInTheList() throws {
        var edits = S.edits()
        let ghost = "sha256:" + String(repeating: "cd", count: 32)
        let at = try XCTUnwrap(edits.library.mediaIndex.position(of: S.walkIn))
        edits.library.mediaIndex.entries[at].tracks?.append(ghost)
        edits.library.mediaIndex.replaced[S.songs[1]] = F.dawn
        edits.apply("edit media \(S.walkIn) tracks [\"\(ghost)\", \"\(S.songs[1])\", \"\(S.songs[0])\"]")
        XCTAssertEqual(edits.library.mediaIndex.entry(S.walkIn)?.tracks, [ghost, S.songs[1], S.songs[0]])
        XCTAssertEqual(edits.refuse(Self.create("Evening", [1]))?.reason, .badValue, "but a new list can't take what isn't sound now")
    }

    func assertRoundTripOnSets(_ texts: [String], file: StaticString = #filePath, line: UInt = #line) {
        var edits = S.edits()
        let before = edits.documents
        var outcomes: [EditOutcome] = []
        for text in texts { outcomes += edits.apply(text, file: file, line: line) }
        XCTAssertFalse(outcomes.contains(where: \.isNoop), file: file, line: line)
        edits.undo(outcomes, file: file, line: line)
        XCTAssertEqual(edits.documents.library, before.library, "\(texts)", file: file, line: line)
        XCTAssertEqual(edits.documents.machine, before.machine, "\(texts)", file: file, line: line)
    }
}

/// Spec 13 §9 — a set through the runner: one step for the group Save sends,
/// a delete that moves nothing and comes back, what is on air, and a song
/// replaced under it.
final class AudioSetRunnerTests: XCTestCase {
    typealias F = FixtureLibrary
    typealias S = AudioSetSample

    var library = Library(), machine = Machine()
    var state = ShowState()
    var history = UndoHistory()
    var onAir: Set<String> = []
    var groups = 0

    override func setUp() {
        (library, machine) = S.roots()
        state = ShowState.fresh(library: library, machine: machine)
        history = UndoHistory()
        onAir = []
    }

    @discardableResult
    func send(_ texts: [String], source: SourceKind = .ui, missing: Set<String> = []) -> Result<RunOutcome, Rejection> {
        groups += 1
        let commands = texts.compactMap { try? CommandText.parse($0).get() }
        XCTAssertEqual(commands.count, texts.count, "\(texts)")
        let group = CommandGroup(id: GroupID(String(format: "g-%08x", groups)), source: CommandSource(kind: source), commands: commands)
        let context = ProjectionContext(frame: 100, library: library, machine: machine, missing: missing, source: CommandSource(kind: source))
        let onAir = self.onAir
        let result = CommandRunner.run(group, state: state, context: context, editing: EditContext(state: state, timestamp: "2026-12-23T15:00:00Z"),
                                       media: { command, _ in
            if case .delete(let id, _) = command, onAir.contains(id) { return .failure(Rejection(reason: .onAir, message: "on air")) }
            return .success(nil)
        }, history: history)
        if case .success(let outcome) = result {
            (library, machine, state, history) = (outcome.library, outcome.machine, outcome.state, outcome.history)
        }
        return result
    }

    func reason(_ result: Result<RunOutcome, Rejection>) -> RejectionReason? {
        if case .failure(let rejection) = result { return rejection.reason }
        return nil
    }

    func test_whatSaveSendsIsOneStep() throws {
        let before = library
        _ = try send(["edit media \(S.walkIn) name \"Pre-service\"", "edit media \(S.walkIn) tracks [\"\(S.songs[3])\"]",
                      "edit media \(S.walkIn) crossfadeMs 2000", "edit media \(S.walkIn) defaults.gain -3"]).get()
        XCTAssertEqual(library.mediaIndex.entry(S.walkIn)?.tracks, [S.songs[3]])
        _ = try send(["undo"]).get()
        XCTAssertEqual(library, before)
        _ = try send(["redo"]).get()
        XCTAssertEqual(library.mediaIndex.entry(S.walkIn)?.name, "Pre-service")
    }

    func test_aCreateIsUndoneAndRunAgain() throws {
        let outcome = try send([AudioSetEditTests.create()]).get()
        let made = try XCTUnwrap(library.mediaIndex.entries.first { $0.name == "Evening" })
        XCTAssertEqual(outcome.executed.first?.result, .ok)
        _ = try send(["undo"]).get()
        XCTAssertNil(library.mediaIndex.entry(made.id))
        _ = try send(["redo"]).get()
        XCTAssertEqual(library.mediaIndex.entry(made.id), made)
        // Written to a channel since, it can't be taken away under it (Spec 5 §6, check 7).
        _ = try send(["channel 2 write media \(made.id)"]).get()
        XCTAssertEqual(reason(send(["undo"])), .onAir)
        XCTAssertNotNil(library.mediaIndex.entry(made.id))
    }

    /// One Save that shortens the list and the clear's offset: the undo puts the longer offset back before the songs that
    /// give it room are there again.
    func test_aSaveThatShortensASetAndItsOffsetIsUndoneWhole() throws {
        library.mediaIndex.entries[library.mediaIndex.position(of: S.walkIn)!].defaults = MediaDefaults(end: EndAction(action: .clear, offsetMs: 120_000))
        let before = library
        _ = try send(["edit media \(S.walkIn) tracks [\"\(S.songs[2])\"]", "edit media \(S.walkIn) defaults.end { \"action\": \"clear\", \"offsetMs\": 10000 }"]).get()
        _ = try send(["undo"]).get()
        XCTAssertEqual(library, before)
        _ = try send(["redo"]).get()
        XCTAssertEqual(library.mediaIndex.entry(S.walkIn)?.defaults.end?.offsetMs, 10_000)
    }

    /// Spec 5 §6 — an undo "puts back exactly what was there": what a hand edit left out of a set, or out of range, too.
    func test_whatAHandEditLeftComesBackOnUndo() throws {
        let at = try XCTUnwrap(library.mediaIndex.position(of: S.walkIn))
        library.mediaIndex.entries[at].name = nil
        library.mediaIndex.entries[at].crossfadeMs = nil
        library.mediaIndex.entries[at].tracks = nil
        for crossfade in [nil, 20_000] {
            library.mediaIndex.entries[at].crossfadeMs = crossfade
            let before = library
            _ = try send(["edit media \(S.walkIn) name \"Walk-in\"", "edit media \(S.walkIn) tracks [\"\(S.songs[2])\"]", "edit media \(S.walkIn) crossfadeMs 2000"]).get()
            XCTAssertEqual(library.mediaIndex.entry(S.walkIn)?.crossfadeMs, 2000)
            _ = try send(["undo"]).get()
            XCTAssertEqual(library, before, "\(crossfade ?? 0)")
            _ = try send(["redo"]).get()
            XCTAssertEqual(library.mediaIndex.entry(S.walkIn)?.name, "Walk-in")
            _ = try send(["undo"]).get()
        }
    }

    /// "Deleting one, `media delete set:…`, moves no file. The entry keeps `deletedAt`, as any deleted item does, and undo
    /// brings it back."
    func test_aDeleteAppliesAtOnceAndComesBack() throws {
        let before = library.mediaIndex.entry(S.walkIn)
        let outcome = try send(["media delete \(S.walkIn)"]).get()
        XCTAssertEqual(outcome.executed.map(\.result), [.ok])
        XCTAssertEqual(outcome.parked, [])
        XCTAssertEqual(library.mediaIndex.entry(S.walkIn)?.deletedAt, "2026-12-23T15:00:00Z")
        XCTAssertEqual(library.mediaIndex.entry(S.walkIn)?.tracks, before?.tracks)
        XCTAssertEqual(try send(["media delete \(S.walkIn)"]).get().executed.map(\.result), [.noop])
        _ = try send(["undo"]).get()
        XCTAssertEqual(library.mediaIndex.entry(S.walkIn), before)
        _ = try send(["redo"]).get()
        XCTAssertTrue(library.mediaIndex.entry(S.walkIn)?.isDeleted == true)
        _ = try send(["undo"]).get()
        // Held by a macro it applies with its group too: there is no file to wait for.
        let held = try send(["media delete \(S.walkIn)"], source: .macro).get()
        XCTAssertEqual(held.parked, [])
        XCTAssertEqual(held.executed.map(\.result), [.ok])
    }

    func test_aSetOnAirAndALockedOrReadOnlyStationRefuseADelete() throws {
        onAir = [S.walkIn]
        XCTAssertEqual(reason(send(["media delete \(S.walkIn)"])), .onAir)
        onAir = []
        machine.settings.libraryMode = .readOnlyMasters
        XCTAssertEqual(reason(send(["media delete \(S.walkIn)"])), .readOnlyLibrary)
        machine.settings.libraryMode = .writable
        machine.settings.operatorLock.enabled = true
        XCTAssertEqual(reason(send(["media delete \(S.walkIn)"])), .operatorLock)
        XCTAssertEqual(reason(send(["media optimize \(F.dawn)"])), .operatorLock, "refused under the operator lock as those are")
        XCTAssertEqual(reason(send(["media cancel j-3c1d9a20"])), .operatorLock)
        XCTAssertNil(library.mediaIndex.entry(S.walkIn)?.deletedAt)
    }

    // MARK: - A song replaced (Spec 8 §6 as corrected 2026-12-23)

    /// "`media replace` of a song rewrites the sets that name it", every place it is in the list.
    func test_replacingASongRewritesTheSets() throws {
        library.mediaIndex.entries[library.mediaIndex.position(of: S.walkIn)!].tracks = [S.songs[0], S.songs[1], S.songs[0]]
        machine.mediaLocal.add(S.set(S.evening, "Evening", [S.songs[0]]))
        let before = (library, machine)
        let outcome = try send(["media replace \(S.songs[0]) \(S.songs[3])"]).get()
        XCTAssertEqual(library.mediaIndex.entry(S.walkIn)?.tracks, [S.songs[3], S.songs[1], S.songs[3]])
        XCTAssertEqual(machine.mediaLocal.entry(S.evening)?.tracks, [S.songs[3]], "the machine's own set too")
        let line = try XCTUnwrap(outcome.executed.first)
        guard case .media(.replace(_, _, let record?)) = line.command else { return XCTFail("the logged replace") }
        XCTAssertEqual(record.refs.map(\.path), ["tracks.0", "tracks.2", "tracks.0"])
        XCTAssertEqual(record.refs.first?.object, "media")
        XCTAssertEqual(record.refs.first?.address, ["media": .string(S.walkIn)])
        XCTAssertTrue(line.changes.contains(LibraryChange(object: "media", address: ["media": .string(S.walkIn)], paths: ["tracks"])))
        XCTAssertEqual(try CommandText.parse(try XCTUnwrap(CommandText.print(line.command))).get().command, line.command)
        _ = try send(["undo"]).get()
        XCTAssertEqual(library, before.0)
        XCTAssertEqual(machine, before.1)
    }

    /// A set the library holds never comes to name a song only this machine has: it follows the mapping instead.
    func test_aLibrarySetIsntRewrittenToNameTheMachinesOwnSong() throws {
        let local = "sha256:" + String(repeating: "abcd", count: 16)
        machine.mediaLocal.add(MediaEntry(id: local, path: "Local.m4a", kind: .audio, size: 10, durationMs: 30_000, hasAudio: true))
        _ = try send(["media replace \(S.songs[0]) \(local)"]).get()
        XCTAssertEqual(library.mediaIndex.entry(S.walkIn)?.tracks, Array(S.songs.prefix(3)))
        XCTAssertEqual(MediaResolver.resolve(S.songs[0], library: library, machine: machine)?.id, local, "and still plays it here")
    }

    /// "Deleting a song counts the sets that use it: `mediaUse` gains `sets`."
    func test_theUseQueryCountsSets() {
        machine.mediaLocal.add(S.set(S.evening, "Evening", [S.songs[0], S.songs[0]]))
        XCTAssertEqual(MediaUse.of(S.songs[0], library: library, machine: machine), MediaUse(sets: 2), "each set once")
        XCTAssertEqual(MediaUse.of(S.songs[3], library: library, machine: machine), MediaUse())
        XCTAssertEqual(MediaUse(cues: 1, sets: 2).total, 3)
        XCTAssertEqual(MediaUse(sets: 2).fields["sets"], .number(2))
        library.mediaIndex.replaced[S.songs[1]] = S.songs[3]
        XCTAssertEqual(MediaUse.of(S.songs[3], library: library, machine: machine), MediaUse(sets: 1), "through a map, what plays")
        library.mediaIndex.entries[library.mediaIndex.position(of: S.walkIn)!].deletedAt = "2026-12-23T15:00:00Z"
        XCTAssertEqual(MediaUse.of(S.songs[2], library: library, machine: machine), MediaUse(), "a deleted set uses nothing")
        // A cue that plays a set uses the set.
        library.lists[0].cues[0].commands.append(GuardedCommand(.channelWrite(ChannelWrite(channel: .number(2), content: .media(MediaContent(ref: S.evening))))))
        XCTAssertEqual(MediaUse.of(S.evening, library: library, machine: machine), MediaUse(cues: 1))
    }
}
