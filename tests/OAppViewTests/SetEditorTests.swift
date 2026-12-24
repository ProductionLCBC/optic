import AppKit
import XCTest
import OCore
@testable import OApp
@testable import OAppUI

/// Spec 13 §9 — Edit Set… and the ways to it, as the window shows them: "the set editor's one group and its undo" (§12), its
/// list by mouse, keyboard and VoiceOver, its chooser, and what is dropped on it. `O_RENDER_DIR` keeps its pictures.
@MainActor
final class SetEditorTests: XCTestCase {
    typealias Rig = DropsViewTests.Rig

    override func setUp() async throws {
        try await MainActor.run { try ViewStrings.install() }
    }

    static func id(_ number: Int) -> String { "sha256:" + String(format: "%064x", 1000 + number) }
    static let walkIn = "set:5c1e0000-0000-4000-8000-000000000001"
    static let songs = ["Morning Light", "Harbor", "Ocean", "Still Waters", "Evening Song"]

    /// The recorded pool with five songs, the last missing, and the set of them the drawing has.
    static func rig(names: [String] = songs) throws -> Rig {
        let rig = try Rig()
        var answer = try ShowWindowTests.Rig.load("media")
        var items = try XCTUnwrap(answer["media"]?.arrayValue)
        let lengths = [228_000, 261_000, 242_000, 310_000, 213_000]
        for (index, name) in names.enumerated() {
            items.append(ConversionViewTests.item(name + ".m4a", ["id": .string(id(index + 1)), "kind": .string("audio"), "codec": .string("aac"),
                                                                  "durationMs": .number(Double(lengths[index % 5])),
                                                                  "presence": .string(index == 4 ? "missing" : "ok")], id: 0))
        }
        items.append(ConversionViewTests.item("", ["id": .string(walkIn), "kind": .string("audioSet"), "name": .string("Walk-in"), "path": .string(""),
                                                   "tracks": .array(names.indices.map { .string(id($0 + 1)) }), "crossfadeMs": .number(4000),
                                                   "defaults": .object(["loop": .bool(true), "defaultChannel": .number(3)]), "durationMs": .number(1_025_000)], id: 0))
        answer["media"] = .array(items)
        rig.store.apply(media: answer)
        rig.view.refreshAll()
        rig.view.layoutSubtreeIfNeeded()
        return rig
    }

    private func opened(_ rig: Rig) throws -> SetEditor {
        let tile = try rig.tile("Walk-in")
        XCTAssertEqual(tile.menuNow?.titles.filter { !$0.hasPrefix("  ") }, ["Fire to Channel 3 Clock", "Fire to…", "Edit Set…", "Delete…"])
        tile.menuNow?.entry("Edit Set…")?.choose()
        let editor = try XCTUnwrap(rig.view.setEditor)
        XCTAssertTrue(rig.view.prompt === editor.panel)
        editor.panel.layoutSubtreeIfNeeded()
        return editor
    }

    // MARK: - The panel

    func test_thePanelShowsTheSetAndSavesWhatChangedAsOneGroup() throws {
        let rig = try Self.rig()
        let editor = try opened(rig)
        XCTAssertEqual(editor.panel.heading.stringValue, "Edit “Walk-in”")
        XCTAssertEqual(editor.name.stringValue, "Walk-in")
        XCTAssertEqual(editor.songs.rows.map(\.name.stringValue), Self.songs)
        XCTAssertEqual(editor.songs.rows.map(\.place.stringValue), ["1", "2", "3", "4", "5"])
        XCTAssertEqual(editor.songs.rows.map(\.length.stringValue), ["3:48", "4:21", "4:02", "5:10", "3:33"])
        XCTAssertEqual(editor.songs.rows.map(\.missing.isHidden), [true, true, true, true, false])
        XCTAssertEqual(editor.crossfade.field.stringValue, "4")
        XCTAssertEqual(editor.ending.selected, 0)
        XCTAssertEqual(editor.channel.titleOfSelectedItem, "3 Clock")
        XCTAssertEqual(editor.length.stringValue, "17:05 with crossfades", "the drawing's own, the missing song left out")
        XCTAssertEqual(Audit.unlabeled(in: editor.panel), [])
        // Nothing changed: Save sends nothing and closes.
        editor.panel.commit()
        XCTAssertEqual(rig.sent.count, 0)
        XCTAssertNil(rig.view.prompt)
        XCTAssertNil(rig.view.setEditor)

        let again = try opened(rig)
        again.songs.rows[4].remove.press()
        again.crossfade.field.stringValue = "2.5"
        again.ending.onSelect?(1)
        again.gain.field.stringValue = "-6"
        again.panel.commit()
        let tracks = (1...4).map { "\"" + Self.id($0) + "\"" }.joined(separator: ", ")
        XCTAssertEqual(rig.commands.last, ["edit media \(Self.walkIn) tracks [\(tracks)]", "edit media \(Self.walkIn) crossfadeMs 2500",
                                           "edit media \(Self.walkIn) defaults.loop false", "edit media \(Self.walkIn) defaults.gain -6"])
        XCTAssertEqual(rig.sent.count, 1, "one group")
        XCTAssertNil(rig.view.prompt)
    }

    func test_whatCannotBeSavedIsSaidInPlace() throws {
        let rig = try Self.rig()
        let editor = try opened(rig)
        editor.name.stringValue = "  "
        editor.panel.commit()
        XCTAssertEqual(editor.panel.shownProblem, "An audio set needs a name.")
        editor.name.stringValue = "Walk-in"
        for (typed, field, words) in [("16", editor.crossfade.field, "A crossfade is 0 to 15 seconds."), ("long", editor.crossfade.field, "A crossfade is 0 to 15 seconds."),
                                      ("-90", editor.gain.field, "The gain is −60 to 60 dB.")] {
            let was = field.stringValue
            field.stringValue = typed
            editor.panel.commit()
            XCTAssertEqual(editor.panel.shownProblem, words)
            field.stringValue = was
        }
        while !editor.songs.rows.isEmpty { editor.songs.rows[0].remove.press() }
        XCTAssertEqual(editor.length.stringValue, "No songs yet")
        editor.panel.commit()
        XCTAssertEqual(editor.panel.shownProblem, "An audio set needs a song.")
        // The lock comes on while it is open.
        try rig.lock()
        editor.add([Self.id(1)])
        editor.panel.commit()
        XCTAssertEqual(editor.panel.shownProblem, UnavailableWording.sentence(for: .locked))
        XCTAssertEqual(rig.sent.count, 0)
        XCTAssertNotNil(rig.view.prompt, "and it stays open with what was done in it")
    }

    // MARK: - The list

    /// "dragged into order": by the mouse from anywhere on its row, by the keyboard, and by VoiceOver's actions.
    func test_songsAreMovedInTheList() throws {
        let rig = try Self.rig()
        let list = try opened(rig).songs
        func names() -> [String] { list.rows.map(\.name.stringValue) }
        let height = SongListView.rowHeight
        list.press(at: height * 0.5)
        XCTAssertEqual(list.selected, 0)
        list.drag(to: height * 0.5 + 2)
        list.letGo()
        XCTAssertEqual(names(), Self.songs, "a click moves nothing")
        list.press(at: height * 0.5)
        list.drag(to: height * 3.1)
        list.letGo()
        XCTAssertEqual(names(), ["Harbor", "Ocean", "Morning Light", "Still Waters", "Evening Song"])
        XCTAssertEqual(list.selected, 2, "it stays chosen where it was let go")
        list.press(at: height * 2.5)
        list.drag(to: height * 20)
        list.letGo()
        XCTAssertEqual(names().last, "Morning Light")
        // ⌥↑ moves it, ↑ only chooses, Delete takes it out.
        list.keyDown(with: try key(126, "\u{F700}", [.option]))
        XCTAssertEqual(names(), ["Harbor", "Ocean", "Still Waters", "Morning Light", "Evening Song"])
        list.keyDown(with: try key(126, "\u{F700}"))
        XCTAssertEqual(list.selected, 2)
        list.keyDown(with: try key(51, "\u{8}"))
        XCTAssertEqual(names(), ["Harbor", "Ocean", "Morning Light", "Evening Song"])
        // VoiceOver: each row says its place, name and length, and has the moves as actions.
        XCTAssertEqual(list.rows[0].accessibilityLabel(), "1, Harbor, 4:21")
        XCTAssertEqual(list.rows[3].accessibilityLabel(), "4, Evening Song, 3:33, missing")
        XCTAssertEqual(list.rows[0].accessibilityCustomActions()?.map(\.name), ["Move Up", "Move Down"])
        XCTAssertEqual(list.rows[0].accessibilityCustomActions()?[1].handler?(), true)
        XCTAssertEqual(names(), ["Ocean", "Harbor", "Morning Light", "Evening Song"])
        XCTAssertEqual(list.rows[0].accessibilityCustomActions()?[0].handler?(), false, "the first has nowhere up to go")
        XCTAssertEqual(list.rows[0].remove.accessibilityLabel(), "Take out Ocean")
    }

    private func key(_ code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil, characters: characters,
                                       charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }

    /// "added with the + row, which opens the media chooser on audio": as many as are picked, in that order; and the panel
    /// comes back with what it held.
    func test_thePlusRowAddsTheSongsPicked() throws {
        let rig = try Self.rig()
        let editor = try opened(rig)
        editor.name.stringValue = "Evening"
        editor.songs.add.press()
        let chooser = try XCTUnwrap(rig.view.prompt)
        XCTAssertFalse(chooser === editor.panel)
        XCTAssertEqual(chooser.heading.stringValue, "Add Songs")
        XCTAssertFalse(chooser.save.isEnabled)
        let picker = try XCTUnwrap(chooser.subviews.compactMap { $0 as? MediaPickerView }.first)
        XCTAssertFalse(picker.tiles.contains { $0.tile.kind != .audio }, "songs, and no set")
        func click(_ name: String, _ clicks: Int = 1) throws { try XCTUnwrap(picker.tiles.first { $0.tile.name == name }).onClick?(clicks, NSEvent()) }
        try click("Ocean.m4a")
        try click("Harbor.m4a")
        try click("Morning Light.m4a")
        try click("Harbor.m4a")
        XCTAssertEqual(picker.picked, [Self.id(3), Self.id(1)])
        XCTAssertEqual(chooser.save.title, "Add 2 Songs")
        chooser.commit()
        XCTAssertTrue(rig.view.prompt === editor.panel)
        XCTAssertTrue(rig.view.setEditor === editor)
        XCTAssertEqual(editor.name.stringValue, "Evening", "what was typed is still there")
        XCTAssertEqual(editor.songs.rows.map(\.name.stringValue), Self.songs + ["Ocean", "Morning Light"])
        // Canceled, it comes back as it was.
        editor.songs.add.press()
        try XCTUnwrap(rig.view.prompt).cancel.press()
        XCTAssertTrue(rig.view.prompt === editor.panel)
        XCTAssertEqual(editor.songs.rows.count, 7)
        // A double-click takes the one song.
        editor.songs.add.press()
        let second = try XCTUnwrap(rig.view.prompt?.subviews.compactMap { $0 as? MediaPickerView }.first)
        let tile = try XCTUnwrap(second.tiles.first { $0.tile.name == "Still Waters.m4a" })
        tile.onClick?(1, NSEvent())
        second.tiles.first { $0.tile.name == "Still Waters.m4a" }?.onClick?(2, NSEvent())
        XCTAssertEqual(editor.songs.rows.last?.name.stringValue, "Still Waters")
        XCTAssertEqual(editor.songs.rows.count, 8)
        editor.panel.cancel.press()
        XCTAssertNil(rig.view.prompt)
        XCTAssertNil(rig.view.setEditor)
        XCTAssertEqual(rig.sent.count, 0, "Cancel sends nothing")
    }

    /// "or by dropping files on the list"; a song's tile from the pool, where it is let go.
    func test_whatIsDroppedOnTheListJoinsIt() throws {
        let rig = try Self.rig()
        let editor = try opened(rig)
        XCTAssertTrue(editor.take(.media(Self.id(3)), at: 0))
        XCTAssertEqual(editor.songs.rows.first?.name.stringValue, "Ocean")
        XCTAssertFalse(editor.take(.media(try rig.tile("dawn.mp4").tile.id), at: 0))
        XCTAssertEqual(editor.panel.shownProblem, "An audio set is made of sound.")
        XCTAssertTrue(editor.take(.files(["/m/Tide.m4a", "/m/clip.mov"]), at: 1))
        XCTAssertEqual(rig.commands, [["media import \"/staging/Tide.m4a\""]], "the video isn't sent")
        XCTAssertEqual(editor.songs.add.title, "+   1 song on its way in")
        rig.accept(job: "j-1")
        rig.media("j-1", file: "Tide.m4a", state: "done", outcome: "imported", id: Self.id(77))
        XCTAssertEqual(editor.songs.rows.last?.name.stringValue, "Tide")
        XCTAssertEqual(editor.songs.rows.last?.missing.isHidden, true)
        XCTAssertEqual(editor.songs.add.title, "+   Add songs")
        // Refused, the row at the list's foot stops waiting for it.
        XCTAssertTrue(editor.take(.files(["/m/Bad.m4a"]), at: 1))
        rig.answers.last?(.result(CommandOutcome(kind: .rejected, rejection: EngineRejection(code: "unreadable", message: ""))))
        XCTAssertEqual(editor.songs.add.title, "+   Add songs")
    }

    // MARK: - The ways to it

    /// "An audio tile's menu has Add to Set ▸, with each set and New Set…. File ▸ New Audio Set… opens the editor on an empty
    /// one, and nothing is made until it is saved."
    func test_theOtherWaysToASet() throws {
        let rig = try Self.rig()
        let song = try rig.tile("Harbor.m4a")
        song.menuNow?.entry("Walk-in")?.choose()
        XCTAssertEqual(rig.commands.last?.first?.hasPrefix("edit media \(Self.walkIn) tracks ["), true)
        song.menuNow?.entry("New Set…")?.choose()
        let editor = try XCTUnwrap(rig.view.setEditor)
        XCTAssertEqual(editor.panel.heading.stringValue, "New Audio Set")
        XCTAssertEqual(editor.songs.rows.map(\.name.stringValue), ["Harbor"])
        editor.name.stringValue = "Prelude"
        editor.panel.commit()
        XCTAssertEqual(rig.sent.count, 2)
        XCTAssertEqual(rig.commands.last?.first?.hasPrefix("edit media create {"), true)
        rig.view.newSet()
        XCTAssertEqual(rig.view.setEditor?.songs.rows.count, 0)
        rig.view.setEditor?.panel.cancel.press()
        XCTAssertEqual(rig.sent.count, 2)
        try rig.lock()
        rig.view.newSet()
        XCTAssertNil(rig.view.setEditor)
        XCTAssertEqual(rig.model.notices[.pool], .notSent(.unavailable(.locked)))
    }

    /// Edit mode's Media tab has the same menus, without what goes to air.
    func test_editModesMediaTabOpensItToo() throws {
        let rig = try Self.rig()
        rig.model.editing.open()
        rig.model.editing.show(tab: .media)
        rig.view.layoutSubtreeIfNeeded()
        let browser = rig.view.browser
        XCTAssertEqual(browser.itemMenu(for: Self.walkIn, at: nil).titles, ["Edit Set…", "Delete…"])
        browser.itemMenu(for: Self.walkIn, at: nil).entry("Edit Set…")?.choose()
        XCTAssertNotNil(rig.view.setEditor)
        let dawn = try XCTUnwrap(rig.store.media.first { $0.entry.path.hasSuffix("dawn.mp4") }).id
        browser.itemMenu(for: dawn, at: nil).entry("Optimize")?.choose()
        XCTAssertEqual(rig.commands.last, ["media optimize \(dawn)"])
    }

    // MARK: - The command browser's forms (Spec 11 §4, with Area 33's)

    /// Drawn for a look: every row starts and ends at the column's edges, in a longer language too.
    func test_theBrowsersNewFormsDraw() throws {
        for (suffix, transform) in [("", nil), ("-longer", Pseudolanguage.longer)] as [(String, ((String) -> String)?)] {
            Strings.transform = transform
            defer { Strings.transform = nil }
            let rig = try Self.rig()
            let kinds: [(CommandLeaf.Kind, String?, String)] = [(.track, nil, "track"), (.mediaImport, nil, "import"), (.mediaOriginal, nil, "original"), (.mediaOptimize, nil, "optimize"),
                                                                (.object(.audioSets), "tracks", "set-songs"), (.object(.audioSets), "crossfadeMs", "set-crossfade")]
            for (kind, field, name) in kinds {
                let (panel, browser) = CommandBrowser.panel(model: rig.model, scope: .macro(99), action: "Add") { _ in }
                panel.finish()
                XCTAssertTrue(browser.select(kind, field: field), name)
                panel.layoutSubtreeIfNeeded()
                let cut = Audit.all(NSTextField.self, in: browser).filter { $0.superview !== browser.outline && !$0.isDescendant(of: browser.outline) && Audit.isCutOff($0) && !$0.isEditable }
                XCTAssertEqual(cut.map(\.stringValue).filter { !$0.contains("sha256") && !$0.contains("set:") }, [], name + suffix)
                try Shots.alone(panel, "33-form-" + name + suffix)
            }
        }
    }

    // MARK: - Every language, and pictures

    func test_thePanelHoldsALongerLanguageAndDraws() throws {
        for (suffix, transform) in [("", nil), ("-longer", Pseudolanguage.longer)] as [(String, ((String) -> String)?)] {
            Strings.transform = transform
            defer { Strings.transform = nil }
            let rig = try Self.rig()
            rig.view.editSet(Self.walkIn, at: rig.view.pool)
            let editor = try XCTUnwrap(rig.view.setEditor)
            editor.songs.press(at: SongListView.rowHeight * 2.5)
            editor.songs.letGo()
            editor.panel.layoutSubtreeIfNeeded()
            XCTAssertEqual(Audit.all(NSTextField.self, in: editor.panel).filter(Audit.isCutOff).map(\.stringValue), [], suffix)
            try Shots.alone(editor.panel, "33-set-editor" + suffix)
            rig.view.closePrompt()
            rig.view.newSet()
            let new = try XCTUnwrap(rig.view.setEditor)
            new.panel.commit()
            try Shots.alone(new.panel, "33-set-editor-new" + suffix)
            new.songs.add.press()
            let chooser = try XCTUnwrap(rig.view.prompt)
            let picker = try XCTUnwrap(chooser.subviews.compactMap { $0 as? MediaPickerView }.first)
            picker.tiles[0].onClick?(1, NSEvent())
            picker.tiles[2].onClick?(1, NSEvent())
            try Shots.alone(chooser, "33-set-chooser" + suffix)
            rig.view.closePrompt()
        }
    }
}
