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

    static func song(_ number: Int) -> String { "sha256:" + String(format: "%064x", 1000 + number) }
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
        var answer = try RecordedAPI.load("media")
        var items = try XCTUnwrap(answer["media"]?.arrayValue)
        for item in Self.pool() {
            guard case .object(var members) = try JSONCoding.encode(item.entry) else { continue }
            members["index"] = .string(item.index)
            members["presence"] = .string("ok")
            items.append(.object(members))
        }
        answer["media"] = .array(items)
        rig.store.apply(media: answer)
        return rig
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

    /// "or by dropping files on the list": each joins as it comes in, a folder's too, while the panel is open.
    func test_songsDroppedOnTheListJoinItAsTheyComeIn() throws {
        let test = try MediaImportsTests.Importing()
        test.imports.isFolder = { $0 == "/m/More" }
        var came: [String] = []
        let ticket = test.imports.openSongs { id, name in came.append(name + " " + id.suffix(1)) }
        XCTAssertNil(test.imports.importSongs(["/m/Tide.m4a", "/m/More"], for: ticket))
        XCTAssertEqual(test.rig.commands, [["media import \"/staging/Tide.m4a\""], ["media import \"/staging/More\""]])
        XCTAssertEqual(test.imports.songsComing(for: ticket), 2)
        XCTAssertFalse(test.imports.rows[0].canCancel, "there is nothing in the pool's row to cancel")
        test.accept(job: "j-1", at: 0)
        test.accept(job: "j-2", at: 1)
        test.media("j-1", file: "Tide.m4a", state: "done", outcome: "imported", id: "sha256:1")
        test.media("j-2", file: "More/One.mp3", state: "done", outcome: "known", id: "sha256:2")
        test.media("j-2", file: "More/Two.mp3", state: "copying", progress: 0.5)
        XCTAssertEqual(came, ["Tide 1", "One 2"])
        XCTAssertEqual(test.imports.songsComing(for: ticket), 1)
        test.imports.closeSongs(ticket)
        test.media("j-2", file: "More/Two.mp3", state: "done", outcome: "imported", id: "sha256:3")
        XCTAssertEqual(came.count, 2, "the panel has closed")
        XCTAssertEqual(test.imports.rows.last?.state, .done(known: false), "the song is in the pool all the same")
        XCTAssertEqual(test.rig.sent.count, 2)
    }
}
