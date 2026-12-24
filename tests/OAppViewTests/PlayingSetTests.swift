import AppKit
import SwiftUI
import XCTest
import OCore
@testable import OApp
@testable import OAppUI

/// Spec 13 §9 — an audio set as it plays, "the strip and Transport tab in each state" (§12); a set in a cue; the folder's
/// question; and §8's switch in Settings. `O_RENDER_DIR` keeps the pictures.
@MainActor
final class PlayingSetTests: XCTestCase {
    typealias Rig = DropsViewTests.Rig

    override func setUp() async throws {
        try await MainActor.run { try ViewStrings.install() }
    }

    private let starts = [0, 224_000, 481_000, 719_000, 1_025_000, 1_238_000, 1_494_000, 1_730_000, 1_984_000, 2_220_000, 2_452_000, 2_680_000]

    /// The drawing's own: the third of twelve songs, 9:58 into 48:12 with 1:52 of the song to go.
    private func play(_ rig: Rig, on channel: Int = 3, state: String = "playing", position: Int = 598_000, place: Int = 3, label: String = "Ocean",
                      start: Int = 481_000, end: Int = 710_000, loop: Bool = true, set: String = "Walk-in") {
        let content: [String: JSONValue] = [
            "kind": .string("media"), "ref": .string(SetEditorTests.walkIn), "label": .string(set), "missing": .bool(false), "hasPicture": .bool(false),
            "hasAudio": .bool(true), "loop": .bool(loop), "endBehavior": .string(loop ? "loop" : "hold"), "durationMs": .number(2_892_000),
            "positionMs": .number(Double(position)), "songStarts": .array(starts.map { .number(Double($0)) }),
            "song": .object(["place": .number(Double(place)), "of": .number(12), "label": .string(label), "ref": .string("sha256:c902"),
                             "startMs": .number(Double(start)), "endMs": .number(Double(end))]),
        ]
        rig.store.apply(event: "channels", ["topic": .string("channels"), "channel": .number(Double(channel)), "state": .string(state), "content": .object(content)],
                        now: rig.clock.now)
        rig.view.layoutSubtreeIfNeeded()
    }

    // MARK: - The strip

    /// "the line that names what is on the channel says "Ocean · 3 of 12 · Walk-in". Its buttons gain Next Song, after Play or
    /// Pause; its menu, Next Song and Previous Song."
    func test_theStripNamesTheSongAndMovesToTheNext() throws {
        let rig = try SetEditorTests.rig()
        play(rig)
        let cell = try rig.stripCell(3)
        XCTAssertEqual(cell.kind.stringValue, "Audio set")
        XCTAssertEqual(cell.detail.stringValue, "Ocean · 3 of 12 · Walk-in")
        XCTAssertFalse(cell.setGlyph.isHidden)
        XCTAssertEqual(cell.buttons.map(\.title), ["Pause", "Next Song", "Stop", "Clear"])
        XCTAssertEqual(cell.spoken, "Channel 3 Clock, Audio set, “Ocean”, song 3 of 12 in “Walk-in”, in stack 2")
        cell.buttons[1].press()
        XCTAssertEqual(rig.commands.last, ["channel 3 skip"])
        let menu = cell.menuNow
        XCTAssertEqual(Array(menu.titles.prefix(2)), ["Next Song", "Previous Song"])
        menu.entry("Previous Song")?.choose()
        XCTAssertEqual(rig.commands.last, ["channel 3 back"])
        // The next song changes the line, and leaves the buttons as they are.
        let buttons = cell.buttons
        play(rig, position: 720_000, place: 4, label: "Still Waters", start: 719_000, end: 1_029_000)
        XCTAssertEqual(cell.detail.stringValue, "Still Waters · 4 of 12 · Walk-in")
        XCTAssertTrue(zip(buttons, cell.buttons).allSatisfy { $0 === $1 })
        // A song of its own has neither.
        rig.store.apply(event: "channels", ["topic": .string("channels"), "channel": .number(3), "state": .string("playing"), "content": .object([
            "kind": .string("media"), "ref": .string(SetEditorTests.id(3)), "label": .string("Ocean.m4a"), "missing": .bool(false), "hasPicture": .bool(false),
            "hasAudio": .bool(true), "loop": .bool(false), "endBehavior": .string("hold"), "durationMs": .number(242_000), "positionMs": .number(0)])], now: rig.clock.now)
        let alone = try rig.stripCell(3)
        XCTAssertEqual(alone.buttons.map(\.title), ["Pause", "Stop", "Clear"])
        XCTAssertFalse(alone.menuNow.titles.contains("Next Song"))
        XCTAssertTrue(alone.setGlyph.isHidden)
    }

    // MARK: - The Transport tab

    private func transport(_ rig: Rig) throws -> TransportView {
        // Tall enough for the tabbed panel to stand open (Spec 10 §4).
        rig.view.frame = NSRect(x: 0, y: 0, width: 1440, height: 1100)
        rig.view.tabs.show(.transport)
        rig.model.selectOnly(3)
        rig.view.refreshAll()
        rig.view.layoutSubtreeIfNeeded()
        return rig.view.tabs.transport
    }

    /// "at the right of its title, "Ocean · 3 of 12 · −1:52", the last the time left in the song, so the tab keeps its height; a
    /// mark on the scrubber where each song starts; and in the row of buttons Previous Song in place of Start, and Next Song
    /// after Ahead."
    func test_theTransportTabShowsTheSongItsMarksAndItsButtons() throws {
        let rig = try SetEditorTests.rig()
        play(rig)
        let tab = try transport(rig)
        XCTAssertEqual(tab.header.stringValue, "3 Clock · Walk-in")
        XCTAssertEqual(tab.song.stringValue, "Ocean · 3 of 12 · −1:52")
        XCTAssertEqual(tab.song.frame.maxX, tab.bounds.width)
        XCTAssertLessThanOrEqual(tab.header.frame.maxX, tab.song.frame.minX)
        XCTAssertEqual(tab.shownControls.prefix(6).map(\.title), ["Previous Song", "Back 10 seconds", "Pause", "Ahead 10 seconds", "Next Song", "Stop"])
        XCTAssertEqual(Audit.unlabeled(in: tab), [])
        XCTAssertEqual(tab.scrubber.marks.count, 11, "one for each song but the first, which starts where the track does")
        let track = tab.scrubber.track
        XCTAssertEqual(tab.scrubber.marks[1].midX, track.minX + 481.0 / 2892 * track.width, accuracy: 0.01)
        XCTAssertTrue(tab.scrubber.marks.allSatisfy { $0.minY >= track.maxY && tab.scrubber.bounds.contains($0) })
        // The rows stand where a clip's do, the buttons in the middle and inside the tab.
        let row = tab.shownControls.prefix(6)
        XCTAssertEqual(Set(row.map(\.frame.minY)), [TransportView.buttonsY])
        XCTAssertEqual(row[0].frame.minX, tab.bounds.width - row[5].frame.maxX, accuracy: 1)
        XCTAssertGreaterThanOrEqual(row[0].frame.minX, 0)

        tab.nextSong.press()
        XCTAssertEqual(rig.commands.last, ["channel 3 skip"])
        tab.previousSong.press()
        XCTAssertEqual(rig.commands.last, ["channel 3 back"])
        // The time left counts between the engine's words, and stands still paused.
        rig.clock.advance(by: 2)
        tab.update()
        XCTAssertEqual(tab.song.stringValue, "Ocean · 3 of 12 · −1:50")
        play(rig, state: "paused", position: 600_000)
        rig.clock.advance(by: 5)
        tab.update()
        XCTAssertEqual(tab.song.stringValue, "Ocean · 3 of 12 · −1:50")
        // Under the lock of no engine, all of it is disabled.
        rig.store.disconnected()
        tab.update()
        XCTAssertFalse(tab.nextSong.isEnabled)
        XCTAssertFalse(tab.previousSong.isEnabled)
    }

    /// Come round: the last song plays out over the first, past the start of the set again (Spec 13 §9, "At the end").
    func test_theLastSongsTimeLeftCrossesTheStartOfTheSet() throws {
        let rig = try SetEditorTests.rig()
        play(rig, position: 1_000, place: 12, label: "Benediction", start: 2_680_000, end: 2_896_000)
        XCTAssertEqual(try transport(rig).song.stringValue, "Benediction · 12 of 12 · −0:03")
        play(rig, position: 2_880_000, place: 12, label: "Benediction", start: 2_680_000, end: 2_896_000)
        XCTAssertEqual(try transport(rig).song.stringValue, "Benediction · 12 of 12 · −0:16")
    }

    /// A long song's name gives way before its place and its time left; a clip after a set has its own row again.
    func test_aLongNameKeepsThePlaceAndTheTime() throws {
        let rig = try SetEditorTests.rig()
        play(rig, label: "Great Is Thy Faithfulness (Instrumental, Extended Piano Version)", set: "Christmas Eve walk-in and prelude")
        let tab = try transport(rig)
        XCTAssertTrue(tab.song.stringValue.hasPrefix("Great Is"), tab.song.stringValue)
        XCTAssertTrue(tab.song.stringValue.hasSuffix("… · 3 of 12 · −1:52"), tab.song.stringValue)
        XCTAssertEqual(tab.song.accessibilityLabel(), "Great Is Thy Faithfulness (Instrumental, Extended Piano Version) · 3 of 12 · −1:52", "whole to VoiceOver")
        XCTAssertFalse(Audit.isCutOff(tab.song))
        XCTAssertGreaterThan(tab.header.frame.width, 100)
        rig.store.apply(event: "channels", ["topic": .string("channels"), "channel": .number(3), "state": .string("playing"), "content": .object([
            "kind": .string("media"), "ref": .string("sha256:a"), "label": .string("clip.mov"), "missing": .bool(false), "hasPicture": .bool(true),
            "hasAudio": .bool(true), "loop": .bool(false), "endBehavior": .string("hold"), "durationMs": .number(242_000), "positionMs": .number(0)])], now: rig.clock.now)
        tab.update()
        tab.layoutSubtreeIfNeeded()
        XCTAssertTrue(tab.song.isHidden)
        XCTAssertEqual(tab.header.frame.width, tab.bounds.width)
        XCTAssertEqual(tab.shownControls.prefix(5).map(\.title), ["Start", "Back 10 seconds", "Pause", "Ahead 10 seconds", "Stop"])
        XCTAssertEqual(tab.scrubber.marks, [])
    }

    // MARK: - A cue (Spec 13 §9, "A cue takes a set as it takes a song")

    func test_theContentPopoverOfASetHasItsEndAndGainAndNoTrims() throws {
        let rig = try SetEditorTests.rig()
        rig.view.enterEdit()
        rig.view.layoutSubtreeIfNeeded()
        rig.model.editing.click(cue: 1, row: .channel(1))
        func popover(_ media: MediaContent) throws -> PromptView {
            let panel = EditPopovers.content(model: rig.model, machineRoot: nil, draft: ContentDraft(kind: .media, fields: [("body", "")], media: media))
            panel.layoutSubtreeIfNeeded()
            return panel
        }
        var held = MediaContent(ref: SetEditorTests.walkIn)
        let panel = try popover(held)
        XCTAssertTrue(Audit.all(MediaInspectorView.self, in: panel).isEmpty, "no trims, no thumbnail")
        let atEnd = try XCTUnwrap(Audit.all(PickerPopUp.self, in: panel).first)
        XCTAssertEqual(atEnd.itemTitles, ["Item’s Default (Loop)", "Loop", "Hold", "Clear"])
        XCTAssertEqual(atEnd.indexOfSelectedItem, 0)
        let gain = try XCTUnwrap(Audit.all(UnitFieldRow.self, in: panel).first)
        XCTAssertEqual(gain.field.placeholderString, "0")
        XCTAssertEqual(Audit.unlabeled(in: panel), [])
        try Shots.alone(panel, "33-cue-set")
        func written() -> String { rig.commands.filter { !$0.isEmpty }.last?.first ?? "" }
        panel.commit()
        XCTAssertTrue(written().contains("channel 1 write media \(SetEditorTests.walkIn)"), written())
        XCTAssertFalse(written().contains("gain"), written())
        atEnd.selectItem(at: 2)
        gain.field.stringValue = "-9"
        panel.commit()
        XCTAssertTrue(written().contains("end hold"), written())
        XCTAssertTrue(written().contains("gain -9"), written())
        gain.field.stringValue = "loud"
        panel.commit()
        XCTAssertEqual(panel.shownProblem, "The gain is −60 to 60 dB.")
        // One that already says so opens on it.
        held.end = EndAction(action: .clear)
        held.gain = 3
        let again = try popover(held)
        XCTAssertEqual(Audit.all(PickerPopUp.self, in: again).first?.titleOfSelectedItem, "Clear")
        XCTAssertEqual(Audit.all(UnitFieldRow.self, in: again).first?.field.stringValue, "3")
    }

    /// Switched to Text and back, the popover has what was chosen in it, as any other item's has.
    func test_theContentPopoverOfASetKeepsWhatWasChosen() throws {
        let rig = try SetEditorTests.rig()
        rig.view.enterEdit()
        rig.model.editing.click(cue: 1, row: .channel(1))
        let draft = ContentDraft(kind: .media, fields: [("body", "")], media: MediaContent(ref: SetEditorTests.walkIn, gain: -2))
        var shown: [PromptView] = []
        let panel = EditPopovers.content(model: rig.model, machineRoot: nil, draft: draft) { shown.append($0) }
        try XCTUnwrap(Audit.all(PickerPopUp.self, in: panel).first).selectItem(at: 2)
        let gain = try XCTUnwrap(Audit.all(UnitFieldRow.self, in: panel).first)
        gain.field.stringValue = "-9"
        try XCTUnwrap(Audit.all(SegmentedView.self, in: panel).first).onSelect?(0)
        XCTAssertEqual(draft.kind, .text)
        XCTAssertEqual(draft.media?.gain, -9)
        XCTAssertEqual(draft.media?.end?.action, .hold)
        try XCTUnwrap(Audit.all(SegmentedView.self, in: try XCTUnwrap(shown.last)).first).onSelect?(1)
        let back = try XCTUnwrap(shown.last)
        XCTAssertEqual(Audit.all(PickerPopUp.self, in: back).first?.titleOfSelectedItem, "Hold")
        XCTAssertEqual(Audit.all(UnitFieldRow.self, in: back).first?.field.stringValue, "-9")
    }

    // MARK: - The folder's question (Spec 13 §9; OP-8)

    func test_theFoldersQuestionIsASheetWithOneSetAsItsDefault() throws {
        let store = MemoryRootsStore()
        store.roots = nil
        let controller = AppController(rootsStore: store, launcher: NoLauncher(), connector: NoConnector(), executable: URL(fileURLWithPath: "/nowhere/oengine"))
        var alerts: [(alert: NSAlert, answer: @MainActor (NSApplication.ModalResponse) -> Void)] = []
        controller.presentAlert = { alert, _, answer in alerts.append((alert, answer)) }
        var answers: [FolderAnswer?] = []
        for _ in 0..<3 { controller.askFolder(name: "Walk-in", songs: 12) { answers.append($0) } }
        let alert = try XCTUnwrap(alerts.first?.alert)
        XCTAssertEqual(alert.messageText, "Walk-in: 12 songs")
        XCTAssertEqual(alert.buttons.map(\.title), ["One Set", "Separate Files", "Cancel"])
        XCTAssertEqual(alert.buttons.map(\.keyEquivalent), ["\r", "", "\u{1B}"])
        for (index, response) in [NSApplication.ModalResponse.alertFirstButtonReturn, .alertSecondButtonReturn, .alertThirdButtonReturn].enumerated() { alerts[index].answer(response) }
        XCTAssertEqual(answers, [.oneSet, .separateFiles, nil])
    }

    // MARK: - Settings ▸ Media (Spec 13 §8)

    func test_settingsHasTheSwitch() throws {
        let rig = try ShowWindowTests.Rig()
        let observer = SettingsObserver(model: rig.model, clock: SystemAppClock())
        XCTAssertEqual(rig.model.store.catalog?.settings?.optimizesOnImport, true, "on where a Mac's settings don't say")
        observer.commit("optimizeOnImport", SettingsEdits.machine("optimizeOnImport", .bool(false)))
        XCTAssertEqual(rig.commands.last, ["edit machine optimizeOnImport false"])
        observer.page = .media
        let host = NSHostingView(rootView: SettingsView(observer: observer).environment(\.colorScheme, .dark))
        host.frame = NSRect(x: 0, y: 0, width: 920, height: 640)
        try Shots.keep(host, host, "33-settings-media")
    }

    // MARK: - Pictures

    func test_theStatesDraw() throws {
        for (suffix, transform) in [("", nil), ("-longer", Pseudolanguage.longer)] as [(String, ((String) -> String)?)] {
            Strings.transform = transform
            defer { Strings.transform = nil }
            let rig = try SetEditorTests.rig()
            play(rig)
            let tab = try transport(rig)
            XCTAssertFalse(Audit.isCutOff(tab.song), suffix)
            try Shots.keep(rig.view, rig.view.tabs, "33-transport-set" + suffix)
            try Shots.keep(rig.view, try rig.stripCell(3), "33-strip-set" + suffix)
        }
    }
}
