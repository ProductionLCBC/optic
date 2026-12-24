import Foundation
import XCTest
import OCore
@testable import OApp

/// Spec 13 §9 in the app — Edit Set…'s draft and what its Save sends, checked with the editor the engine checks edits with;
/// the menus of a video, a song and a set (§8, §9); and songs dropped on the panel's list.
@MainActor
final class AudioSetAppTests: XCTestCase {
    typealias Rig = ShowModelTests.Rig

    override func setUp() async throws {
        try await MainActor.run { try CatalogFile.install() }
    }

    nonisolated static func song(_ number: Int) -> String { "sha256:" + String(format: "%064x", 1000 + number) }
    static let walkIn = "set:5c1e0000-0000-4000-8000-000000000001"

    /// Four songs of 200 s, the second trimmed to 100, the last only on this Mac, and a set of the first three.
    static func pool(set: MediaEntry? = nil) -> [MediaItem] {
        let names = ["Morning Light", "Harbor", "Ocean", "Local"]
        var items = names.enumerated().map { index, name in
            MediaItem(entry: MediaEntry(id: song(index + 1), path: "imports/\(name).m4a", kind: .audio, size: 1, durationMs: 200_000, hasAudio: true, codec: "aac",
                                        defaults: index == 1 ? MediaDefaults(trimInMs: 50_000, trimOutMs: 150_000) : MediaDefaults()),
                      index: index == 3 ? "machine" : "library")
        }
        items.append(MediaItem(entry: set ?? walkInEntry()))
        return items
    }

    static func walkInEntry(_ defaults: MediaDefaults = MediaDefaults(loop: true)) -> MediaEntry {
        MediaEntry(id: walkIn, path: "", kind: .audioSet, size: 0, hasAudio: true, defaults: defaults, folder: "imports", name: "Walk-in",
                   tracks: [song(1), song(2), song(3)], crossfadeMs: 4000)
    }

    /// Applies a draft's commands in turn, as the engine would, and hands back the set.
    private func applied(_ sending: Sending?, to set: MediaEntry? = nil) throws -> MediaEntry? {
        var (library, machine) = try BrowserFixture.roots()
        for item in Self.pool(set: set) where item.id != Self.walkIn || set != nil {
            if item.index == "library" { library.mediaIndex.add(item.entry) } else { machine.mediaLocal.add(item.entry) }
        }
        let before = Set(library.mediaIndex.entries.map(\.id))
        for command in try XCTUnwrap(sending).commands {
            guard case .edit(let edit) = command else { XCTFail("not an edit"); return nil }
            switch LibraryEditor.apply(edit, library: library, machine: machine, context: EditContext(today: "2026-12-24", timestamp: "2026-12-24T12:00:00Z", passcode: .set)) {
            case .success(let outcomes):
                for outcome in outcomes { (library, machine) = (outcome.library, outcome.machine) }
            case .failure(let rejection):
                XCTFail("\(CommandText.print(command) ?? "") — \(rejection.reason) \(rejection.message)")
                return nil
            }
        }
        return library.mediaIndex.entries.first { set == nil ? !before.contains($0.id) : $0.id == Self.walkIn }
    }

    // MARK: - The draft

    /// "File ▸ New Audio Set… opens the editor on an empty one"; "Save waits for a name and a song"; one `edit media create`.
    func test_aNewSetIsOneEditTheEngineTakes() throws {
        var draft = SetDraft()
        XCTAssertEqual(draft.end, .loop, "Loop, which a new set has (OP-10)")
        XCTAssertEqual(draft.crossfadeMs, 4000)
        XCTAssertEqual(draft.refusal, .noName)
        draft.name = "  Walk-in "
        XCTAssertEqual(draft.refusal, .noSong)
        XCTAssertNil(draft.sending)
        draft.add([Self.song(1), Self.song(3), Self.song(1)])
        draft.gain = -6
        draft.channel = 3
        draft.crossfadeMs = 2500
        let sending = try XCTUnwrap(draft.sending)
        XCTAssertFalse(sending.group)
        let made = try XCTUnwrap(try applied(sending))
        XCTAssertEqual([made.name, made.folder], ["Walk-in", "imports"])
        XCTAssertEqual(made.tracks, [Self.song(1), Self.song(3), Self.song(1)], "the same one twice, if wanted")
        XCTAssertEqual(made.crossfadeMs, 2500)
        XCTAssertEqual(made.defaults, MediaDefaults(loop: true, gain: -6, defaultChannel: 3))
        for (end, defaults) in [(EndBehavior.hold, MediaDefaults()), (.clear, MediaDefaults(end: EndAction(action: .clear)))] {
            var other = SetDraft(songs: [Self.song(1)])
            other.name = "Set"
            other.end = end
            XCTAssertEqual(try applied(other.sending)?.defaults, defaults, "\(end)")
        }
    }

    /// "Save ... sends what changed as one group: `edit media set:… name "Walk-in"`, `edit media set:… tracks […]`, `edit media
    /// set:… crossfadeMs 4000` and its `defaults`."
    func test_editingASetSendsWhatChangedAsOneGroup() throws {
        let entry = Self.walkInEntry()
        var draft = SetDraft(entry)
        XCTAssertNil(draft.sending, "nothing changed: nothing is sent")
        draft.name = "Walk-in, evening"
        XCTAssertEqual(draft.sending?.text, ["edit media \(Self.walkIn) name \"Walk-in, evening\""])
        draft.move(from: 2, toSlot: 0)
        draft.crossfadeMs = 0
        draft.end = .hold
        draft.gain = 3
        draft.channel = 2
        let sending = try XCTUnwrap(draft.sending)
        XCTAssertTrue(sending.group, "one group, so one Undo")
        XCTAssertEqual(sending.commands.count, 6)
        let made = try XCTUnwrap(try applied(sending, to: entry))
        XCTAssertEqual(made.name, "Walk-in, evening")
        XCTAssertEqual(made.tracks, [Self.song(3), Self.song(1), Self.song(2)])
        XCTAssertEqual(made.crossfadeMs, 0)
        XCTAssertEqual(made.defaults, MediaDefaults(gain: 3, defaultChannel: 2))
        XCTAssertEqual(HistoryKind.of(text: sending.text[0]), .rename)
        XCTAssertEqual(EditedObject.of(text: sending.text[0], catalog: nil, media: Self.pool()), .media("Walk-in"))
        // Made again by a redo, which names the id it had, before the pool has it.
        let again = #"edit media set:5c1e0000-0000-4000-8000-000000000009 create {"name":"Prelude","tracks":["\#(Self.song(1))"]}"#
        XCTAssertEqual(EditedObject.of(text: again, catalog: nil, media: Self.pool()), .media("Prelude"))
    }

    /// Between the three ends, each way: a clear's own transition stays while Clear does, and nothing of it once another end
    /// is chosen.
    func test_eachChangeOfItsEndIsWhatTheEngineKeeps() throws {
        let clear = EndAction(action: .clear, transition: TransitionSetting(ref: 2, ms: 5000), offsetMs: 5000)
        let starts: [(EndBehavior, MediaDefaults)] = [(.loop, MediaDefaults(loop: true)), (.hold, MediaDefaults()), (.clear, MediaDefaults(end: clear))]
        for (from, defaults) in starts {
            for to in [EndBehavior.loop, .hold, .clear] {
                let entry = Self.walkInEntry(defaults)
                var draft = SetDraft(entry)
                XCTAssertEqual(draft.end, from)
                draft.end = to
                if from == to {
                    XCTAssertNil(draft.sending, "\(from) as it was")
                    continue
                }
                let made = try XCTUnwrap(try applied(draft.sending, to: entry))
                XCTAssertEqual(SetDraft(made).end, to, "\(from) to \(to)")
                XCTAssertEqual(made.defaults.end, to == .clear ? EndAction(action: .clear) : nil, "\(from) to \(to)")
            }
        }
    }

    func test_songsAreMovedTakenOutAndCounted() {
        var draft = SetDraft(songs: ["a", "b", "c", "d"])
        XCTAssertTrue(draft.move(from: 0, toSlot: 3))
        XCTAssertEqual(draft.songs, ["b", "c", "a", "d"])
        XCTAssertTrue(draft.move(from: 3, toSlot: 0))
        XCTAssertEqual(draft.songs, ["d", "b", "c", "a"])
        XCTAssertFalse(draft.move(from: 1, toSlot: 1), "where it is")
        XCTAssertFalse(draft.move(from: 1, toSlot: 2), "where it is")
        XCTAssertFalse(draft.move(from: 9, toSlot: 0))
        draft.remove(at: 1)
        draft.remove(at: 7)
        XCTAssertEqual(draft.songs, ["d", "c", "a"])
        draft.add(["x", "y"], at: 1)
        XCTAssertEqual(draft.songs, ["d", "x", "y", "c", "a"])
    }

    /// Each row's name and length, "missing" where a song isn't there, and the set's length with its crossfades.
    func test_theRowsAndTheLengthFollowThePool() {
        let draft = SetDraft(Self.walkInEntry())
        var pool = Self.pool()
        XCTAssertEqual(draft.rows(pool), [.init(name: "Morning Light", lengthMs: 200_000, isMissing: false), .init(name: "Harbor", lengthMs: 100_000, isMissing: false),
                                          .init(name: "Ocean", lengthMs: 200_000, isMissing: false)])
        XCTAssertEqual(draft.lengthMs(pool), 500_000 - 3 * 4000, "with Loop, to where the first song starts again")
        var hold = draft
        hold.end = .hold
        XCTAssertEqual(hold.lengthMs(pool), 500_000 - 2 * 4000)
        pool[1].presence = "missing"
        XCTAssertEqual(draft.rows(pool)[1].isMissing, true)
        XCTAssertEqual(hold.lengthMs(pool), 400_000 - 4000)
        // Replaced, it is what replaced it.
        pool[1].presence = "ok"
        pool[1].replacedBy = Self.song(4)
        XCTAssertEqual(draft.rows(pool)[1], .init(name: "Local", lengthMs: 200_000, isMissing: false))
        // One that has just come in has its name before the pool is read again; one nothing knows of is missing.
        var fresh = SetDraft(songs: ["sha256:gone"])
        fresh.add(["sha256:new"], name: "New song")
        XCTAssertEqual(fresh.rows([]).map(\.name), ["sha256:gone", "New song"])
        XCTAssertEqual(fresh.rows([]).map(\.isMissing), [true, false])
        XCTAssertNil(fresh.lengthMs([]))
        // The tile counts the same.
        pool[0].presence = "missing"
        XCTAssertEqual(MediaPool.tiles(pool, filter: MediaPool.Filter()).first { $0.id == Self.walkIn }?.missingSongs, 1)
    }

    // MARK: - The menus (Spec 13 §8, §9)

    private func menu(_ item: MediaItem, media: [MediaItem] = AudioSetAppTests.pool(), masters: Unavailable? = nil, machine: Unavailable? = nil) throws -> [MenuEntry] {
        Menus.tile(item, dropChannel: nil, channels: try Recorded.catalog().channels, media: media, cannotSend: nil, cannotEditMasters: masters, cannotEditMachine: machine)
    }

    private func entry(_ kind: MenuEntry.Kind, in menu: [MenuEntry]) throws -> MenuEntry {
        try XCTUnwrap(menu.first { $0.kind == kind } ?? menu.flatMap(\.children).first { $0.kind == kind }, "\(kind)")
    }

    /// "Optimize is in every video's menu, after Defaults…, disabled on a converted one, where it says Already Optimized, and
    /// on a library item while masters are read-only."
    func test_aVideosMenuHasOptimize() throws {
        var video = MediaItem(entry: MediaEntry(id: Self.song(9), path: "a.mov", kind: .video, size: 1))
        XCTAssertEqual(try menu(video).map(\.kind), [.fireToMenu, .separator, .defaults, .optimize, .replace, .reveal, .separator, .deleteMedia])
        XCTAssertTrue(try entry(.optimize, in: menu(video)).isEnabled)
        XCTAssertEqual(try entry(.optimize, in: menu(video, masters: .readOnlyMasters)).reason, .unavailable(.readOnlyMasters))
        XCTAssertEqual(try entry(.optimize, in: menu(video, masters: .locked, machine: .locked)).reason, .unavailable(.locked))
        video.replacedBy = Self.song(8)
        XCTAssertEqual(try entry(.optimize, in: menu(video)).reason, .replaced)
        XCTAssertEqual(EditWording.reason(.replaced), "A newer file took its place.")
        video.replacedBy = nil
        video.presence = "missing"
        XCTAssertEqual(try entry(.optimize, in: menu(video)).reason, .missing)
        video.presence = "ok"
        video.entry.optimized = MediaOptimized(from: "", reasons: [])
        let already = try entry(.alreadyOptimized, in: menu(video))
        XCTAssertFalse(already.isEnabled)
        XCTAssertEqual(EditWording.title(already), "Already Optimized")
        XCTAssertFalse(try menu(MediaItem(entry: MediaEntry(id: "i", path: "a.png", kind: .image, size: 1))).contains { $0.kind == .optimize })
    }

    /// "An audio tile's menu has Add to Set ▸, with each set and New Set…"; a library set never takes a song only this Mac has.
    func test_aSongsMenuAddsItToASet() throws {
        let pool = Self.pool()
        let song = try menu(pool[2])
        XCTAssertEqual(song.map(\.kind), [.fireToMenu, .separator, .defaults, .addToSetMenu, .replace, .reveal, .separator, .deleteMedia])
        let sets = try entry(.addToSetMenu, in: song)
        XCTAssertEqual(sets.children.map(\.kind), [.addToSet(Self.walkIn), .separator, .newSet])
        XCTAssertEqual(sets.children.map(EditWording.title), ["Walk-in", "", "New Set…"])
        XCTAssertTrue(sets.children.allSatisfy(\.isEnabled))
        XCTAssertEqual(try entry(.addToSet(Self.walkIn), in: menu(pool[3])).reason, .onlyOnThisMac)
        XCTAssertEqual(try entry(.addToSet(Self.walkIn), in: menu(pool[2], masters: .readOnlyMasters)).reason, .unavailable(.readOnlyMasters))
        XCTAssertTrue(try entry(.newSet, in: menu(pool[2], masters: .readOnlyMasters)).isEnabled, "one made here is this Mac's")
        XCTAssertEqual(try entry(.newSet, in: menu(pool[2], masters: .locked, machine: .locked)).reason, .unavailable(.locked))
        XCTAssertEqual(try entry(.addToSetMenu, in: menu(pool[2], media: [pool[2]])).children.map(\.kind), [.newSet])
    }

    /// "`tracks` names audio items": what isn't sound is refused here, where the engine would refuse the whole Save with it.
    func test_onlySoundJoinsASet() throws {
        let rig = try rig()
        let dawn = try XCTUnwrap(rig.store.media.first { $0.entry.path.hasSuffix("dawn.mp4") }).id
        var draft = try XCTUnwrap(rig.model.draft(ofSet: Self.walkIn))
        XCTAssertEqual(rig.model.cannotAdd(song: dawn, to: draft), .notSound)
        XCTAssertEqual(rig.model.cannotAdd(song: dawn, to: SetDraft()), .notSound, "nor a new one")
        XCTAssertEqual(EditWording.reason(.notSound), "An audio set is made of sound.")
        rig.model.add(song: dawn, toSet: Self.walkIn)
        XCTAssertEqual(rig.model.notices[.pool], .notSent(.notSound))
        draft.add([dawn])
        XCTAssertEqual(draft.added, [dawn])
        XCTAssertEqual(rig.model.save(draft), .notSound)
        XCTAssertEqual(rig.sent.count, 0)
        // One that has only just come in, and isn't in the pool's list yet, goes with it.
        var fresh = SetDraft(songs: ["sha256:new"])
        fresh.name = "Prelude"
        XCTAssertNil(rig.model.save(fresh))
        XCTAssertEqual(rig.sent.count, 1)
    }

    /// What the engine refuses all the same is told to whoever saved, who still has the draft.
    func test_aSaveTheEngineRefusesIsToldToThePanel() throws {
        let rig = try rig()
        var draft = try XCTUnwrap(rig.model.draft(ofSet: Self.walkIn))
        draft.name = "Evening"
        var told: [EngineRejection] = []
        XCTAssertNil(rig.model.save(draft) { told.append($0) })
        let rejection = EngineRejection(code: "unknownReference", message: "")
        rig.answers.last?(.result(CommandOutcome(kind: .rejected, rejection: rejection)))
        XCTAssertEqual(told, [rejection])
        XCTAssertNil(rig.model.notices[.pool])
        XCTAssertNil(rig.model.save(draft))
        rig.answers.last?(.result(CommandOutcome(kind: .rejected, rejection: rejection)))
        XCTAssertEqual(rig.model.notices[.pool], .rejected(rejection))
    }

    /// Two songs added one after the other, before the pool has been read again: the second goes after the first.
    func test_aSecondSongAddedAtOnceGoesAfterTheFirst() throws {
        let rig = try rig()
        func tracks(_ numbers: [Int]) -> [String] { ["edit media \(Self.walkIn) tracks [\(numbers.map { "\"" + Self.song($0) + "\"" }.joined(separator: ", "))]"] }
        rig.model.add(song: Self.song(1), toSet: Self.walkIn)
        rig.model.add(song: Self.song(2), toSet: Self.walkIn)
        XCTAssertEqual(rig.commands, [tracks([1, 2, 3, 1]), tracks([1, 2, 3, 1, 2])])
        // Refused, it is forgotten; and so it is once the pool has been read.
        rig.answers.last?(.result(CommandOutcome(kind: .rejected, rejection: EngineRejection(code: "locked", message: ""))))
        rig.model.add(song: Self.song(3), toSet: Self.walkIn)
        XCTAssertEqual(rig.commands.last, tracks([1, 2, 3, 3]))
        rig.store.apply(media: try answer())
        rig.model.add(song: Self.song(1), toSet: Self.walkIn)
        XCTAssertEqual(rig.commands.last, tracks([1, 2, 3, 1]))
    }

    /// The set changed in the library while its panel was open: what wasn't changed here follows it, and neither loses the
    /// other's songs.
    func test_aDraftFollowsTheSet() throws {
        var entry = Self.walkInEntry()
        var draft = SetDraft(entry)
        XCTAssertFalse(draft.hasChanges)
        XCTAssertFalse(draft.follow(entry))
        entry.tracks?.append(Self.song(1))
        entry.name = "Evening"
        XCTAssertTrue(draft.follow(entry))
        XCTAssertEqual(draft.songs, [1, 2, 3, 1].map(Self.song))
        XCTAssertEqual(draft.name, "Evening")
        XCTAssertFalse(draft.hasChanges)
        // Changed here too: one added there comes at the end, one taken out there goes, and the order here stays.
        draft.move(from: 2, toSlot: 0)
        draft.crossfadeMs = 1000
        XCTAssertTrue(draft.hasChanges)
        entry.tracks = [2, 3, 1, 4].map(Self.song)
        entry.crossfadeMs = 9000
        entry.defaults.gain = -3
        XCTAssertTrue(draft.follow(entry))
        XCTAssertEqual(draft.songs, [3, 1, 2, 4].map(Self.song))
        XCTAssertEqual(draft.crossfadeMs, 1000, "changed here")
        XCTAssertEqual(draft.gain, -3)
        XCTAssertEqual(draft.sending?.text.count, 2, "the order and the crossfade, and nothing taken back: \(draft.sending?.text ?? [])")
        XCTAssertFalse(SetDraft(songs: ["a"]).hasChanges, "a new one as it opened")
    }

    /// "A set's menu has Edit Set… in place of Defaults…"; it has no file to replace or to show.
    func test_aSetsMenu() throws {
        let set = try XCTUnwrap(Self.pool().last)
        XCTAssertEqual(try menu(set).map(\.kind), [.fireToMenu, .separator, .editSet, .separator, .deleteMedia])
        XCTAssertEqual(EditWording.title(try entry(.editSet, in: menu(set))), "Edit Set…")
        XCTAssertEqual(try entry(.editSet, in: menu(set, masters: .locked)).reason, .unavailable(.locked))
    }

    // MARK: - What the menus send

    private func rig() throws -> Rig {
        let rig = try Rig()
        rig.store.apply(media: try answer())
        return rig
    }

    private func answer() throws -> [String: JSONValue] {
        var answer = try RecordedAPI.load("media")
        var items = try XCTUnwrap(answer["media"]?.arrayValue)
        for item in Self.pool() {
            guard case .object(var members) = try JSONCoding.encode(item.entry) else { continue }
            members["index"] = .string(item.index)
            members["presence"] = .string("ok")
            items.append(.object(members))
        }
        answer["media"] = .array(items)
        return answer
    }

    func test_optimizeAndAddToSetSendTheirCommands() throws {
        let rig = try rig()
        let dawn = try XCTUnwrap(rig.store.media.first { $0.entry.path.hasSuffix("dawn.mp4") }).id
        rig.model.optimize(media: dawn)
        XCTAssertEqual(rig.commands.last, ["media optimize \(dawn)"])
        rig.answers.last?(.result(CommandOutcome(kind: .rejected, rejection: EngineRejection(code: "badValue", message: ""))))
        XCTAssertEqual(rig.model.notices[.pool], .rejected(EngineRejection(code: "badValue", message: "")))
        rig.model.add(song: Self.song(1), toSet: Self.walkIn)
        XCTAssertEqual(rig.commands.last, ["edit media \(Self.walkIn) tracks [\"\(Self.song(1))\", \"\(Self.song(2))\", \"\(Self.song(3))\", \"\(Self.song(1))\"]"])
        let sent = rig.sent.count
        rig.model.add(song: Self.song(4), toSet: Self.walkIn)
        XCTAssertEqual(rig.sent.count, sent)
        XCTAssertEqual(rig.model.notices[.pool], .notSent(.onlyOnThisMac))
        // Saving a set the lock came down on is refused in place.
        var draft = try XCTUnwrap(rig.model.draft(ofSet: Self.walkIn))
        draft.name = "Evening"
        XCTAssertNil(rig.model.save(draft))
        XCTAssertEqual(rig.commands.last, ["edit media \(Self.walkIn) name \"Evening\""])
        var engine = try RecordedAPI.event("engine")
        engine["lock"] = .bool(true)
        rig.store.apply(event: "engine", engine, now: rig.clock.now)
        XCTAssertEqual(rig.model.save(draft), .unavailable(.locked))
        XCTAssertEqual(rig.model.save(SetDraft(songs: ["a"])), .unavailable(.locked))
        rig.model.optimize(media: dawn)
        XCTAssertEqual(rig.sent.count, sent + 1)
    }

    // MARK: - Songs dropped on the panel's list

    /// "or by dropping files on the list": in the order they were dropped, a folder's songs as the Finder lists them, whichever
    /// comes in first, and from the place they were let go at.
    func test_songsDroppedOnTheListJoinItInTheirOrder() throws {
        let test = try MediaImportsTests.Importing()
        test.imports.isFolder = { $0 == "/m/More" }
        test.imports.folderFiles = { _, _ in ["Two.mp3", "10 Last.mp3", "Disc 2/One.mp3", "9 First.mp3", "cover.jpg"] }
        var came: [String] = []
        let ticket = test.imports.openSongs { id, name, place in came.append("\(name) \(id.suffix(1)) at \(place)") }
        XCTAssertNil(test.imports.importSongs(["/m/Tide.m4a", "/m/More", "/m/Bad.m4a", "/m/End.m4a"], at: 2, for: ticket))
        XCTAssertEqual(test.rig.commands.map { $0[0] }, ["Tide.m4a", "9 First.mp3", "10 Last.mp3", "One.mp3", "Two.mp3", "Bad.m4a", "End.m4a"].map { "media import \"/staging/\($0)\"" },
                       "the folder's cover stays out")
        XCTAssertEqual(test.imports.songsComing(for: ticket), 7)
        XCTAssertFalse(test.imports.rows[0].canCancel, "there is nothing in the pool's row to cancel")
        for index in 0..<7 { test.accept(job: "j-\(index + 1)", at: index) }
        func done(_ job: Int, _ file: String) { test.media("j-\(job)", file: file, state: "done", outcome: "imported", id: "sha256:\(job)") }
        done(3, "10 Last.mp3")
        done(7, "End.m4a")
        XCTAssertEqual(came, [], "those before them are still on their way")
        done(1, "Tide.m4a")
        done(2, "9 First.mp3")
        XCTAssertEqual(came, ["Tide 1 at 2", "9 First 2 at 3", "10 Last 3 at 4"])
        XCTAssertEqual(test.imports.songsComing(for: ticket), 4)
        test.media("j-6", file: "Bad.m4a", state: "done", outcome: "refused", reason: "unreadable")
        done(4, "One.mp3")
        test.imports.closeSongs(ticket)
        done(5, "Two.mp3")
        XCTAssertEqual(came.count, 4, "the panel has closed")
        XCTAssertEqual(test.imports.rows.last { $0.name == "Two.mp3" }?.state, .done(known: false), "the song is in the pool all the same")
        XCTAssertEqual(test.rig.sent.count, 7)
    }

    /// A folder with no song in it, and a file that turns out to be something else, leave the list waiting for nothing.
    func test_whatIsNoSongLeavesTheListWaitingForNothing() throws {
        let test = try MediaImportsTests.Importing()
        test.imports.isFolder = { $0 == "/m/Pictures" }
        test.imports.folderFiles = { _, _ in ["cover.jpg"] }
        var came = 0
        let ticket = test.imports.openSongs { _, _, _ in came += 1 }
        XCTAssertNil(test.imports.importSongs(["/m/Pictures"], at: 0, for: ticket))
        XCTAssertEqual(test.imports.songsComing(for: ticket), 0)
        let dawn = try XCTUnwrap(test.rig.store.media.first { $0.entry.kind == .video }).id
        test.imports.importSongs(["/m/what is this"], at: 0, for: ticket)
        test.accept(job: "j-1")
        test.media("j-1", file: "what is this", state: "done", outcome: "known", id: dawn)
        XCTAssertEqual(came, 0)
        XCTAssertEqual(test.imports.songsComing(for: ticket), 0)
        XCTAssertEqual(test.rig.sent.count, 1)
    }
}
