import Foundation
import XCTest
import OCore
@testable import OApp

/// Spec 11 §4 and §13 as corrected 2026-12-08 for Area 29 — the browser's forms: every form's command reads back from
/// its text and opens again as the form it came from (G-190), the trees each place offers (G-188, G-189, G-205), the
/// marks (G-187), the search over an object's fields (G-193), and the pickers filled from the queries.
@MainActor
final class CommandFormTests: XCTestCase {
    override func setUp() async throws {
        try await MainActor.run { try CatalogFile.install() }
    }

    // MARK: - The round trip

    /// "`parse(print(x)) == x`", and "Edit opens the palette's browser at the command's form, filled in": for every form,
    /// with the choices it opens with, with every picker at its last choice and every rider on, and with the riders
    /// alone, the command reads back from its text, and opens again at its leaf with the values it was built from.
    func test_everyFormRoundTripsThroughItsTextAndOpensAgainAsItWas() throws {
        let context = try BrowserFixture.context()
        var checked = 0
        for leaf in FormDriver.leaves(CommandCatalog.groups(context: context, scope: .keyBinding)) {
            if case .object(let object) = leaf.kind {
                for action in EditForms.actions(object) {
                    for fill in [FormDriver.Fill.first, .everything] {
                        guard let state = Self.editState(object, action, context, fill) else { continue }
                        checked += roundTrip(state, context, "\(object) \(action) \(fill.last ? "last" : "first")")
                    }
                }
                continue
            }
            for fill in [FormDriver.Fill.first, .everything, FormDriver.Fill(riders: true)] {
                let state = FormDriver.fill(FormDriver.begin(leaf.kind, context), context, fill)
                checked += roundTrip(state, context, "\(leaf.title) \(fill)")
            }
        }
        XCTAssertGreaterThan(checked, 150, "every leaf and every object's actions")
    }

    /// A text write with a named field, and the content that writes nothing.
    func test_aWritesTextFieldsAndNothingRoundTrip() throws {
        let context = try BrowserFixture.context()
        var state = CommandForms.start(.write, context: context)
        state = CommandForms.set("content", .text("text"), in: state, context: context)
        state = CommandForms.set("addField", .bool(true), in: state, context: context)
        state = FormDriver.fill(state, context)
        XCTAssertEqual(FormDriver.command(state, context, "text write").flatMap { CommandText.print($0) },
                       #"channel 1 write text body "Welcome" title "Morning Worship""#)
        XCTAssertEqual(roundTrip(state, context, "text write"), 1)
        state = CommandForms.set("content", .text("empty"), in: state, context: context)
        XCTAssertEqual(FormDriver.command(state, context, "empty write").flatMap { CommandText.print($0) }, "channel 1 write empty")
        XCTAssertEqual(roundTrip(state, context, "empty write"), 1)
    }

    /// Spec 12 §6 — the write's two clauses, `timecode` and `onstop`, each from its row and back again.
    func test_aWritesTimecodeRoundTrips() throws {
        let context = try BrowserFixture.context()
        let start = CommandForms.start(.write, context: context)
        XCTAssertEqual(start.text("follow"), "default")
        // `loose`: typed another way than the form writes it, so the form it opens as again shows the same time in its own.
        func built(_ values: [(String, String)], loose: Bool = false) -> FormResult {
            var state = start
            for (key, value) in values { state = CommandForms.set(key, .text(value), in: state, context: context) }
            if !loose, CommandForms.build(state, context: context).command != nil { XCTAssertEqual(roundTrip(state, context, "\(values)"), 1) }
            return CommandForms.build(state, context: context)
        }
        func words(_ values: [(String, String)], loose: Bool = false) -> String? {
            built(values, loose: loose).command.flatMap { CommandText.print($0) }.map { $0.components(separatedBy: " ").dropFirst(5).joined(separator: " ") }
        }
        XCTAssertEqual(words([]), "")
        XCTAssertEqual(words([("follow", "off")]), "timecode off")
        XCTAssertEqual(words([("follow", "song")]), "timecode song")
        XCTAssertEqual(words([("follow", "song"), ("followOffset", "0:12"), ("onstop", "freeze")]), "timecode song offset 0:12 onstop freeze")
        XCTAssertEqual(words([("follow", "song"), ("followOffset", "12")], loose: true), "timecode song offset 0:12")
        XCTAssertEqual(words([("follow", "at"), ("followAt", "1:2:10:0"), ("onstop", "runOn")], loose: true), "timecode at 01:02:10:00 onstop runon 0:05",
                       "Run On's own first length")
        XCTAssertEqual(words([("follow", "at"), ("followAt", "01:02:10:00 rate 29.97df"), ("onstop", "play")]), "timecode at 01:02:10:00 rate 29.97df onstop play")
        XCTAssertEqual(words([("onstop", "runOn"), ("runOn", "0:20")]), "onstop runon 0:20", "the stop alone: what it follows is the item's")
        XCTAssertEqual(built([("follow", "at")]).problem, "At a Timecode is needed.")
        XCTAssertEqual(built([("follow", "at"), ("followAt", "1:00")]).problem,
                       "“1:00” isn’t a timecode: hours, minutes, seconds and frames, as 03:00:00:00.")
        XCTAssertEqual(built([("onstop", "runOn"), ("runOn", "0.2")]).problem, "A file runs on for half a second to an hour.")
        XCTAssertEqual(built([("end", "loop"), ("follow", "song")]).problem, "A file that follows timecode doesn’t loop")
    }

    /// A playlist's header has a label and a song a start in timecode: the form offers each item its own.
    func test_anItemsFieldsAreItsKinds() throws {
        let context = try BrowserFixture.context()
        let items = try XCTUnwrap(context.catalog.playlist(uuid: Recorded.sunday)?.playlist.items)
        func choices(_ state: FormState) -> [String: Bool] {
            let field = CommandForms.rows(state, context: context).flatMap(\.controls).first { $0.key == "field" }
            guard case .pick(let choices)? = field?.kind else { return [:] }
            return Dictionary(uniqueKeysWithValues: choices.map { ($0.title, $0.canPick) })
        }
        var state = FormDriver.start(.items, .set, context, which: [("playlist", .text(Recorded.sunday)), ("item", .text(items[0].uuid.uuidString.lowercased()))])
        XCTAssertEqual(choices(state), ["Label": true, "Timecode start": false])
        XCTAssertEqual(state.text("value"), "Welcome", "its label as it stands")
        state = CommandForms.set("item", .text(items[1].uuid.uuidString.lowercased()), in: state, context: context)
        XCTAssertEqual(choices(state), ["Label": false, "Timecode start": true])
        XCTAssertEqual(state.text("field"), "timecodeStart")
        XCTAssertEqual(CommandForms.build(state, context: context).command.flatMap { CommandText.print($0) }?.hasSuffix("timecodeStart null"), true, "none")
    }

    /// G-187 — "A command typed with such a part opens with that part dimmed and kept": a write's sync offset, a slide,
    /// and the later commands, which have no form and open with their text at the foot (G-207).
    func test_aLaterPartIsKeptAndALaterCommandOpensWithNoForm() throws {
        let context = try BrowserFixture.context()
        var media = MediaContent(ref: try XCTUnwrap(context.poolItems.first?.id))
        media.syncOffsetMs = 40
        let write = Command.channelWrite(ChannelWrite(channel: .number(2), content: .media(media)))
        let opened = try XCTUnwrap(CommandForms.open(write, context: context))
        XCTAssertEqual(CommandForms.build(opened, context: context).command, write, "the sync offset kept as it was")
        XCTAssertEqual(CommandForms.rows(opened, context: context).first { $0.label == "Sync offset" }?.later, "1.5")
        for later in ["channel 1 freeze on", "history jump 3"] {
            guard case .success(let entry) = CommandText.parse(later) else { return XCTFail("\(later) doesn't parse") }
            XCTAssertNil(CommandForms.open(entry.command, context: context), later)
        }
        let file = MediaTrashedFile(location: try XCTUnwrap(MediaLocation(.mediaRoot, "a.mov")), trash: "/Users/Shared/.Trash/a.mov")
        let record = Command.media(.delete(id: try XCTUnwrap(context.poolItems.first?.id), files: [file]))
        XCTAssertNil(CommandForms.open(record, context: context), "a logged delete carries what it did: no form")
    }

    /// Spec 13 §8 — an import's three ways, a job named as its result gave it, and Optimize on the pool's videos; Spec 13 §9 —
    /// the next song or the one before.
    func test_theMediaCommandsAndTheSongsHaveTheirForms() throws {
        let context = try BrowserFixture.context()
        func text(_ state: FormState) -> String? { CommandForms.build(state, context: context).command.flatMap { CommandText.print($0) } }
        var state = FormDriver.fill(CommandForms.start(.mediaImport, context: context), context)
        XCTAssertEqual(text(state), "media import \"/Users/Shared/Welcome.mov\"")
        state = CommandForms.set("as", .text("original"), in: state, context: context)
        XCTAssertEqual(text(state), "media import \"/Users/Shared/Welcome.mov\" original")
        state = CommandForms.set("as", .text("set"), in: state, context: context)
        XCTAssertEqual(text(state), "media import \"/Users/Shared/Welcome.mov\" set")
        for (kind, verb) in [(CommandLeaf.Kind.mediaOriginal, "original"), (.mediaCancel, "cancel")] {
            var job = CommandForms.start(kind, context: context)
            XCTAssertEqual(CommandForms.build(job, context: context), .needs("Job is needed."))
            job = CommandForms.set("job", .text("12"), in: job, context: context)
            XCTAssertEqual(CommandForms.build(job, context: context).problem, "A job is j- and eight letters and digits, not 12")
            job = CommandForms.set("job", .text(" J-0A1B2C3D "), in: job, context: context)
            XCTAssertEqual(text(job), "media \(verb) j-0a1b2c3d")
            job = CommandForms.set("file", .text("Easter/a.mov"), in: job, context: context)
            XCTAssertEqual(text(job), "media \(verb) j-0a1b2c3d \"Easter/a.mov\"")
        }
        guard case .pick(let videos)? = CommandForms.rows(CommandForms.start(.mediaOptimize, context: context), context: context).first?.controls.first?.kind else {
            return XCTFail("Optimize picks its item")
        }
        XCTAssertTrue(videos.allSatisfy { video in context.media.contains { .text($0.id) == video.value && $0.entry.kind == .video } })
        // Only one it can be asked for: not a converted video, and not one another has replaced.
        XCTAssertGreaterThan(videos.count, 0)
        var after = context
        let first = try XCTUnwrap(after.media.firstIndex { .text($0.id) == videos[0].value })
        after.media[first].entry.optimized = MediaOptimized(from: "sha256:a", reasons: ["hdr"])
        guard case .pick(let left)? = CommandForms.rows(CommandForms.start(.mediaOptimize, context: after), context: after).first?.controls.first?.kind else {
            return XCTFail("Optimize picks its item")
        }
        XCTAssertEqual(left.map(\.value), videos.dropFirst().map(\.value))
        XCTAssertTrue(CommandCatalog.leaf(.mediaOptimize, in: CommandCatalog.groups(context: context, scope: .cue))?.canPick != true,
                      "a cue's palette has nothing that changes the library (G-205)")
        XCTAssertTrue(MacroCheck.changesLibrary(.media(.optimize(id: "sha256:a"))), "it ends in a replace (Spec 13 §7)")
        var song = CommandForms.start(.track, context: context)
        XCTAssertEqual(text(song), "channel 1 skip")
        song = CommandForms.set("direction", .text("back"), in: song, context: context)
        song = CommandForms.set("channel", .text("all"), in: song, context: context)
        XCTAssertEqual(text(song), "channel all back")
    }

    /// Spec 13 §9 — a set's own edits: its songs a picker each, with one more for the next; a write of it has no trims.
    func test_anAudioSetsEditsPickItsSongs() throws {
        let context = try BrowserFixture.context()
        let ids = BrowserFixture.sounds.map(\.id)
        func labels(_ state: FormState) -> [String] { CommandForms.rows(state, context: context).map(\.label).filter { $0.hasPrefix("Song") } }
        var state = FormDriver.start(.audioSets, .set, context)
        state = CommandForms.set("field", .text("tracks"), in: state, context: context)
        XCTAssertEqual(labels(state), ["Song 1", "Song 2", "Song 3"], "the set's two, and a place for the next")
        XCTAssertEqual(state.text("song.0"), ids[0])
        state = CommandForms.set("song.2", .text(ids[2]), in: state, context: context)
        XCTAssertEqual(labels(state).count, 4)
        state = CommandForms.set("song.1", .text(""), in: state, context: context)
        XCTAssertEqual(CommandForms.build(state, context: context).command.flatMap { CommandText.print($0) },
                       "edit media \(ids[3]) tracks [\"\(ids[0])\", \"\(ids[2])\"]", "None in the middle leaves its place out")
        // A song that has gone missing is still the set's: opening the field on it, and adding another, keeps it.
        var gone = context
        for index in gone.media.indices where gone.media[index].id == ids[1] { gone.media[index].presence = "missing" }
        var kept = FormDriver.start(.audioSets, .set, gone)
        kept = CommandForms.set("field", .text("tracks"), in: kept, context: gone)
        kept = CommandForms.set("song.2", .text(ids[2]), in: kept, context: gone)
        XCTAssertEqual(try CommandForms.command(kept, context: gone), .edit(EditCommand(.media(ids[3]), .set(path: "tracks", value: .array(ids.prefix(3).map(JSONValue.string))))))
        // Another set's songs, or another field, start afresh.
        state = CommandForms.set("field", .text("crossfadeMs"), in: state, context: context)
        XCTAssertEqual(state.text("value"), "4")
        XCTAssertNil(state.text("song.0"))
        var write = CommandForms.start(.write, context: context)
        XCTAssertTrue(CommandForms.rows(write, context: context).contains { $0.label == "In" })
        write = CommandForms.set("in", .text("0:05"), in: write, context: context)
        // Spec 12 §5 — nor does a set follow timecode: what a file was set to follow goes with its rows.
        XCTAssertTrue(CommandForms.rows(write, context: context).contains { $0.label == "Timecode" })
        write = CommandForms.set("follow", .text("song"), in: write, context: context)
        let follows = CommandForms.set("media", .text(ids[3]), in: write, context: context)
        XCTAssertFalse(CommandForms.rows(follows, context: context).contains { ["Timecode", "When it stops"].contains($0.label) })
        XCTAssertEqual(CommandForms.build(follows, context: context).command.flatMap { CommandText.print($0) }, "channel 1 write media \(ids[3])")
        // A write opened with a sync offset, whose field is v1.5's: the set it becomes has none to keep.
        let synced = Command.channelWrite(ChannelWrite(channel: .number(1), content: .media(MediaContent(ref: ids[0], syncOffsetMs: 40))))
        write = CommandForms.set("media", .text(ids[3]), in: try XCTUnwrap(CommandForms.open(synced, context: context)), context: context)
        XCTAssertFalse(CommandForms.rows(write, context: context).contains { $0.label == "In" || $0.label == "Sync offset" })
        XCTAssertEqual(CommandForms.build(write, context: context).command.flatMap { CommandText.print($0) }, "channel 1 write media \(ids[3])")
    }

    /// The forms' checks before the engine's: "Duration ... isn't a time", a gain past ±60 dB, a replace with itself, and
    /// a value out of a field's range, each a sentence under the form.
    func test_aFormSaysWhatItNeedsAndWhatIsWrong() throws {
        let context = try BrowserFixture.context()
        let timer = CommandForms.start(.timerSet, context: context)
        XCTAssertEqual(CommandForms.build(timer, context: context), .needs("Duration is needed."))
        XCTAssertEqual(CommandForms.build(CommandForms.set("duration", .text("soon"), in: timer, context: context), context: context).problem,
                       "“soon” isn’t a time: seconds, or minutes and seconds as 1:30.")
        let gain = CommandForms.set("db", .text("90"), in: CommandForms.start(.gain, context: context), context: context)
        XCTAssertNotNil(CommandForms.build(gain, context: context).problem)
        // An item can't replace itself: With offers the pool's others, and follows Item when it is picked there.
        var replace = CommandForms.start(.mediaReplace, context: context)
        XCTAssertNotEqual(replace.values["old"], replace.values["new"])
        replace = CommandForms.set("old", try XCTUnwrap(replace.values["new"]), in: replace, context: context)
        XCTAssertNotEqual(replace.values["old"], replace.values["new"])
        XCTAssertNotNil(CommandForms.build(replace, context: context).command)
        let with = CommandForms.rows(replace, context: context).last?.controls.first
        guard case .pick(let others)? = with?.kind else { return XCTFail("With is a menu") }
        XCTAssertFalse(others.contains { $0.value == replace.values["old"] })
        XCTAssertTrue(others.allSatisfy { if case .text(let id) = $0.value { return id.hasPrefix("sha256:") } else { return false } },
                      "media by hash, no slides (Spec 2 §3)")
        var port = FormDriver.start(.settings, .set, context)
        port = CommandForms.set("field", .text("network.apiPort"), in: port, context: context)
        port = CommandForms.set("value", .text("70000"), in: port, context: context)
        XCTAssertEqual(CommandForms.build(port, context: context).problem, "This takes 1 to 65535.")
    }

    /// The form an edit's object and action open at, filled; nil when the fixture gives it nothing to name.
    static func editState(_ object: EditObject, _ action: EditFormAction, _ context: BrowserContext, _ fill: FormDriver.Fill) -> FormState? {
        guard CommandCoverageTests.sample(object, action, context) != nil else { return nil }
        let start = FormDriver.start(object, action, context, which: CommandCoverageTests.which(object, action, context))
        var tries = [start]
        if action == .set {
            tries = EditFieldList.fields(object).filter(\.canSet).map { CommandForms.set("field", .text($0.path), in: start, context: context) }
        } else if [.insert, .remove, .move].contains(action), !EditForms.ownsMoves(object) {
            tries = EditFieldList.arrays(object).map { CommandForms.set("array", .text($0.path), in: start, context: context) }
        }
        for state in tries {
            let filled = FormDriver.fill(state, context, fill)
            if CommandForms.build(filled, context: context).command != nil { return filled }
        }
        return nil
    }

    /// Prints, parses, opens and builds again; 1 when the form built a command.
    @discardableResult
    func roundTrip(_ state: FormState, _ context: BrowserContext, _ what: String, file: StaticString = #filePath, line: UInt = #line) -> Int {
        guard case .command(let command) = CommandForms.build(state, context: context) else {
            XCTFail("\(what): \(CommandForms.build(state, context: context).problem ?? "")", file: file, line: line)
            return 0
        }
        guard let text = CommandText.print(command) else {
            XCTFail("\(what): no text", file: file, line: line)
            return 0
        }
        guard case .success(let parsed) = CommandText.parse(text) else {
            XCTFail("\(what): \(text) doesn't parse", file: file, line: line)
            return 0
        }
        XCTAssertEqual(parsed.command, command, "\(what): \(text)", file: file, line: line)
        guard let opened = CommandForms.open(command, context: context) else {
            XCTFail("\(what): \(text) opens with no form", file: file, line: line)
            return 0
        }
        XCTAssertEqual(opened.leaf, state.leaf, "\(what): \(text)", file: file, line: line)
        XCTAssertEqual(CommandForms.shown(opened, context: context), CommandForms.shown(state, context: context), "\(what): \(text)", file: file, line: line)
        XCTAssertEqual(CommandForms.build(opened, context: context).command, command, "\(what): \(text)", file: file, line: line)
        return 1
    }

    // MARK: - The trees

    /// G-188 — "A cue's palette offers the same tree without Channels, which are the grid's rows", and without the edits,
    /// the restores, the crash commands and the pool's replace and delete (G-189, G-205).
    func test_aCuesPaletteHasNoChannelsNoEditsAndNothingThatChangesTheLibrary() throws {
        let context = try BrowserFixture.context()
        let cue = CommandCatalog.groups(context: context, scope: .cue)
        XCTAssertEqual(cue.map(\.title), ["Playback", "Stacks and outputs", "Audio", "Macros", "Timers", "Popups", "Media", "System"])
        let kinds = cue.flatMap(\.leaves).map(\.kind)
        for absent: CommandLeaf.Kind in [.write, .clear, .restoreList, .restoreSnapshot, .crashEngine, .crashApp, .hangEngine, .mediaReplace, .mediaDelete,
                                         .object(.settings)] {
            XCTAssertFalse(kinds.contains(absent), "\(absent)")
        }
        let macro = CommandCatalog.groups(context: context, scope: .macro(2))
        XCTAssertEqual(macro.map(\.title), ["Playback", "Channels", "Stacks and outputs", "Audio", "Macros", "Timers", "Popups", "Media", "System",
                                            "Library Edits", "Machine Edits"])
        XCTAssertEqual(CommandCatalog.groups(context: context, scope: .keyBinding).map(\.title), macro.map(\.title),
                       "Spec 10 §11 as corrected — a binding's browser has everything a macro's has")
        XCTAssertEqual(macro.last?.leaves.map(\.title), ["Settings", "Timecode", "Playlists", "Playlist Items", "Stacks", "Stack Slots", "Outputs",
                                                         "Audio Outputs", "Key Bindings", "Inputs"])
    }

    /// G-187 and G-189 — the later ones dimmed with their version and not picked; the crash commands last in System with
    /// a quiet Test tag, and picked; Recursive as before.
    func test_theMarksDimWhatCantBePickedAndTagTheTests() throws {
        let context = try BrowserFixture.context()
        let macro = CommandCatalog.groups(context: context, scope: .macro(1))
        func leaf(_ kind: CommandLeaf.Kind) -> CommandLeaf? { CommandCatalog.leaf(kind, in: macro) }
        for kind: CommandLeaf.Kind in [.historyJump, .freeze, .build, .object(.inputs)] {
            XCTAssertNotNil(leaf(kind)?.mark, "\(kind)")
            XCTAssertEqual(leaf(kind)?.canPick, false, "\(kind)")
        }
        XCTAssertEqual(leaf(.build)?.tag, "v2")
        XCTAssertEqual(leaf(.freeze)?.tag, "v1.5")
        XCTAssertEqual(leaf(.freeze)?.accessibilityTitle, "Freeze, v1.5, not available")
        let system = try XCTUnwrap(macro.first { $0.title == "System" })
        XCTAssertEqual(system.leaves.suffix(3).map(\.kind), [.crashEngine, .crashApp, .hangEngine])
        XCTAssertEqual(system.leaves.suffix(3).map(\.tag), ["Test", "Test", "Test"])
        XCTAssertTrue(system.leaves.suffix(3).allSatisfy(\.canPick))
        XCTAssertEqual(leaf(.macro(1))?.mark, .recursive, "a macro can't call itself")
        XCTAssertEqual(leaf(.macro(1))?.canPick, false)
        XCTAssertNil(leaf(.macro(2))?.mark)
        XCTAssertEqual(leaf(.macro(2))?.detail, "On this Mac", "G-192 — the machine's macros")
        XCTAssertNil(CommandCatalog.leaf(.macro(1), in: CommandCatalog.groups(context: context, scope: .keyBinding))?.mark, "a key is no macro")
    }

    /// G-193 — "The search ... filters the tree by the words typed, in a command's title, an object's actions and its
    /// fields' words and paths, case and accents ignored: "operator lock" finds Settings' Operator Lock".
    func test_theSearchFindsAnObjectByItsFieldsWordsAndPaths() throws {
        let context = try BrowserFixture.context()
        let tree = CommandCatalog.groups(context: context, scope: .macro(2))
        let lock = CommandCatalog.filter(tree, "operator lock", context: context)
        XCTAssertEqual(lock.map(\.title), ["Machine Edits"])
        XCTAssertEqual(lock.first?.leaves.map(\.kind), [.object(.settings)])
        XCTAssertEqual(lock.first?.leaves.first?.hits, [FieldHit(path: "operatorLock.enabled", words: "Operator lock")])
        let path = CommandCatalog.filter(tree, "oscInPort", context: context)
        XCTAssertEqual(path.first?.leaves.first?.hits.map(\.path), ["network.oscInPort"], "the path finds it too")
        XCTAssertEqual(CommandCatalog.filter(tree, "TIMER", context: context).map(\.title), ["Timers", "Machine Edits"],
                       "a group's name finds all of it; Settings' timers by their words")
        XCTAssertEqual(CommandCatalog.filter(tree, "renumber", context: context).flatMap(\.leaves).map(\.title).prefix(2), ["Lists", "Channels"],
                       "an action finds every object that takes it")
        XCTAssertEqual(CommandCatalog.filter(tree, "zzz", context: context), [])
    }

    // MARK: - Pickers from what exists

    /// Spec 9 §6 — "one of its kept versions with its date, from `versions`", "from `snapshots`, each with its time and
    /// reason"; until a query answers, the form has only what it can show.
    func test_theRestoresPickFromTheQueriesAnswers() throws {
        let context = try BrowserFixture.context()
        var restore = CommandForms.start(.restoreList, context: context)
        restore = CommandForms.set("list", .int(42), in: restore, context: context)
        let versions = try XCTUnwrap(context.versions[42])
        guard case .pick(let choices)? = CommandForms.rows(restore, context: context).last?.controls.first?.kind else { return XCTFail("a version picker") }
        XCTAssertEqual(choices.map(\.value), versions.map { .int($0.version) })
        XCTAssertEqual(choices.first?.title, "Version \(versions[0].version)")
        XCTAssertEqual(FormDriver.command(restore, context, "restore").flatMap { CommandText.print($0) }, "system restore list 42 version \(versions[0].version)")
        var waiting = context
        waiting.versions = [:]
        waiting.snapshots = nil
        XCTAssertEqual(CommandForms.rows(CommandForms.start(.restoreList, context: waiting), context: waiting).count, 1, "the list alone until `versions` answers")
        XCTAssertEqual(CommandForms.rows(CommandForms.start(.restoreSnapshot, context: waiting), context: waiting), [])
        let snapshot = CommandForms.start(.restoreSnapshot, context: context)
        XCTAssertEqual(snapshot.values["snapshot"], .text(try XCTUnwrap(context.snapshots?.first?.id)))
    }

    /// G-201 and Spec 11 §4 — "a cue by its list and then its number and label", "an item by its playlist and then its
    /// place", "a slot by its stack and then its channel", "a binding by its key", the pool by its files' names.
    func test_theWhichPickersOfferWhatExists() throws {
        let context = try BrowserFixture.context()
        func choices(_ state: FormState, _ key: String) -> [FormChoice] {
            for row in CommandForms.rows(state, context: context) {
                for control in row.controls where control.key == key { if case .pick(let choices) = control.kind { return choices } }
            }
            return []
        }
        let cues = FormDriver.start(.cues, .set, context, which: [("list", .int(42))])
        XCTAssertEqual(choices(cues, "cue").map(\.title), ["1 Verse 1", "2 Verse 1", "3 Verse 1", "4 Chorus"])
        XCTAssertEqual(choices(cues, "list").map(\.title), ["7 Doxology", "42 Great Is Thy Faithfulness"], "no local copy")
        let slots = FormDriver.start(.slots, .set, context, which: [("stack", .int(2))])
        XCTAssertEqual(choices(slots, "channel").map(\.value), [.int(2), .int(3)])
        let keys = FormDriver.start(.keys, .set, context)
        XCTAssertEqual(choices(keys, "key").map(\.title), ["space", "right", "left", "shift+escape"], "the keyboard's bindings")
        let items = FormDriver.start(.items, .set, context, which: [("playlist", .text(Recorded.sunday))])
        XCTAssertEqual(choices(items, "item").count, 4, "Sunday's items but its local copy")
        let delete = CommandForms.start(.mediaDelete, context: context)
        XCTAssertEqual(choices(delete, "media").count, context.poolItems.count + 1, "and the audio set (Spec 13 §9)")
        let output = FormDriver.start(.outputs, .create, context)
        XCTAssertEqual(choices(output, "device").map(\.title), ["Studio Display", "DeckLink SDI 4K"], "G-200 — the devices the engine reports")
    }

    /// Spec 5 §6 — "Preset 1 and Transitions 1–3 can't be deleted, renumbered or swapped": with one picked, those actions
    /// stay in the menu, dimmed (Spec 10 §4: disabled, not hidden), and one already chosen says why and builds nothing.
    func test_aBuiltInObjectCantBeDeletedRenumberedOrSwapped() throws {
        let context = try BrowserFixture.context()
        func actions(_ state: FormState) -> [String: Bool] {
            for row in CommandForms.rows(state, context: context) {
                for control in row.controls where control.key == "action" {
                    if case .pick(let choices) = control.kind {
                        return Dictionary(uniqueKeysWithValues: choices.compactMap { choice in
                            if case .text(let action) = choice.value { return (action, choice.canPick) } else { return nil }
                        })
                    }
                }
            }
            return [:]
        }
        let picked = FormDriver.start(.transitions, .set, context, which: [("number", .int(2))])
        let menu = actions(picked)
        XCTAssertEqual(menu["delete"], false)
        XCTAssertEqual(menu["renumber"], false)
        XCTAssertEqual(menu["swap"], false)
        XCTAssertEqual(menu["set"], true, "its fields are set as any transition's")
        XCTAssertEqual(menu["duplicate"], true)
        for action in [EditFormAction.delete, .renumber, .swap] {
            let state = FormDriver.start(.transitions, action, context, which: [("number", .int(2))])
            XCTAssertTrue(CommandForms.rows(state, context: context).contains { $0.note == Strings.text(.rejectedProtected) }, "\(action)")
            XCTAssertEqual(CommandForms.build(FormDriver.fill(state, context), context: context), .bad(Strings.text(.rejectedProtected)), "\(action)")
        }
        let preset = FormDriver.start(.presets, .set, context, which: [("number", .int(2))])
        XCTAssertEqual(actions(preset)["delete"], true, "preset 2 is the library's own")
        XCTAssertEqual(actions(FormDriver.start(.presets, .set, context, which: [("number", .int(1))]))["delete"], false)
    }

    /// The titles of the picker under `key` in a form.
    private func titles(_ key: String, _ state: FormState, _ context: BrowserContext) -> [String] {
        for row in CommandForms.rows(state, context: context) {
            for control in row.controls where control.key == key {
                if case .pick(let choices) = control.kind { return choices.map(\.title) }
            }
        }
        return []
    }

    /// Adam's try after the brief — an element that names a channel or a numbered object reads as it once, "1 Background",
    /// not after its place, "1 1 Background"; an element with words of its own keeps its place in front of them.
    func test_anElementNamingAnObjectReadsAsItOnce() throws {
        let context = try BrowserFixture.context()
        let slots = titles("position", FormDriver.start(.stacks, .remove, context, which: [("number", .int(1))]), context)
        XCTAssertEqual(slots.first, "1 Background")
        XCTAssertFalse(slots.contains { $0.hasPrefix("1 1 ") || $0.hasPrefix("2 2 ") }, "\(slots)")
        let commands = titles("position", FormDriver.start(.macros, .remove, context, which: [("number", .int(1))]), context)
        XCTAssertTrue(commands.first?.hasPrefix("1 when ") ?? false, "\(commands)")
    }

    /// G-213, Adam's answer: one edge. Every picker, field, segmented control and check of a form spans the column; only a
    /// number keeps its 72 points, and only words (a unit, a tag, a button, a scope) keep their own width.
    func test_everyControlSpansTheColumnButNumbersAndWords() throws {
        let context = try BrowserFixture.context()
        var found: [String] = []
        func look(_ state: FormState, _ what: String) {
            for row in CommandForms.rows(state, context: context) {
                for control in row.controls {
                    switch (control.kind, control.width) {
                    case (.pick, .full), (.combo, .full), (.segments, .full), (.typed, .full), (.check, .full), (.color, _): break
                    case (.field(_, let numeric), let width) where numeric ? width == .number : width == .full: break
                    case (.unit, .short), (.tag, .short), (.variables, .short), (.addField, .short), (.choose, .short): break
                    // Words after a number may take the rest of its row: a range, "1 to 65535".
                    case (.unit, .full): break
                    // A rider's scope keeps to its words beside its value; so does a lone On before its note.
                    case (.pick, .short) where control.key.hasSuffix("Scope"): break
                    case (.segments(let choices), .short) where choices.count == 1: break
                    default: found.append("\(what) \(control.key): \(control.kind) at \(control.width)")
                    }
                }
            }
        }
        for leaf in FormDriver.leaves(CommandCatalog.groups(context: context, scope: .macro(99))) {
            guard case .object(let object) = leaf.kind else {
                look(FormDriver.fill(FormDriver.begin(leaf.kind, context), context, .everything), leaf.title)
                continue
            }
            for action in EditForms.actions(object) {
                look(FormDriver.fill(FormDriver.start(object, action, context), context), "\(object) \(action)")
            }
        }
        XCTAssertEqual(found, [], "\n" + found.joined(separator: "\n"))
    }
}
