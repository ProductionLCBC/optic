import AppKit
import SwiftUI
import XCTest
import OCore
@testable import OApp
@testable import OAppUI

/// Spec 12 §7 — timecode in the window: the top bar's readout, a file that follows in the strip and on the Transport tab,
/// the media inspector's two rows, and what VoiceOver says of each.
@MainActor
final class TimecodeViewTests: XCTestCase {
    typealias Rig = DropsViewTests.Rig

    override func setUp() async throws {
        try await MainActor.run { try ViewStrings.install() }
    }

    private func frame(_ part: NSView, in root: NSView) -> NSRect { part.convert(part.bounds, to: root) }

    // MARK: - The top bar

    /// "**The top bar** has the readout while this Mac has an input, in its center ... and a click sends `timecode follow
    /// toggle`".
    func test_theReadoutShowsWithAnInputInTheBarsCenterAndAClickSwitches() throws {
        let rig = try Rig()
        let bar = rig.view.topBar
        XCTAssertTrue(bar.timecode.isHidden, "no input on this Mac")
        rig.timecode("running", "01:02:11:08", rate: .fps25)
        XCTAssertFalse(bar.timecode.isHidden)
        XCTAssertEqual(bar.timecode.digits, "01:02:11:08")
        XCTAssertEqual(bar.timecode.frame.midX, bar.bounds.midX, accuracy: 1)
        XCTAssertEqual(bar.timecode.frame.height, Kit.Height.regular)
        XCTAssertEqual(bar.timecode.toolTip, "25")
        XCTAssertEqual(bar.timecode.accessibilityRole(), .checkBox)
        XCTAssertEqual(bar.timecode.accessibilityLabel(), "Timecode, 01:02:11:08")
        XCTAssertEqual(bar.timecode.accessibilityValue() as? Int, 1)
        bar.timecode.press()
        XCTAssertEqual(rig.commands.last, ["timecode follow toggle"])
        rig.timecode("running", "01:02:11:08", rate: .fps25, on: false)
        XCTAssertEqual(bar.timecode.accessibilityLabel(), "Timecode, Timecode off")
        XCTAssertEqual(bar.timecode.accessibilityValue() as? Int, 0)
        // "but for "Microphone not allowed"", which opens the Settings page.
        var opened = 0
        bar.onTimecodeSettings = { opened += 1 }
        rig.timecode("notAllowed")
        let before = rig.sent.count
        bar.timecode.press()
        XCTAssertEqual(opened, 1)
        XCTAssertEqual(rig.sent.count, before)
        rig.timecode("noInput", input: .null)
        XCTAssertTrue(bar.timecode.isHidden)
    }

    /// The digits run at the display's pace between the engine's events, and nothing beside them moves or is made again.
    func test_theDigitsRunAndNothingElseMoves() throws {
        let rig = try Rig()
        let bar = rig.view.topBar
        rig.timecode("running", "01:02:11:08", rate: .fps25)
        let place = bar.timecode.frame, parts = bar.subviews.map(ObjectIdentifier.init), frames = bar.subviews.map(\.frame)
        for _ in 0..<30 {
            rig.clock.advance(by: 0.0404)
            bar.stepTimecode()
            bar.layoutSubtreeIfNeeded()
        }
        XCTAssertEqual(bar.timecode.digits, "01:02:12:13")
        XCTAssertEqual(bar.timecode.frame, place)
        XCTAssertEqual(bar.subviews.map(ObjectIdentifier.init), parts)
        XCTAssertEqual(bar.subviews.map(\.frame), frames)
    }

    /// In edit mode it stands to the page picker's right, which holds still while timecode comes and goes.
    func test_inEditModeItStandsRightOfThePagePicker() throws {
        let rig = try Rig()
        rig.view.enterEdit()
        let bar = rig.view.topBar
        rig.timecode("silent")
        let picker = bar.pagePicker.frame
        for (state, tc) in [("silent", nil), ("running", "01:02:11:08"), ("stopped", "01:04:20:11"), ("absent", nil)] as [(String, String?)] {
            rig.timecode(state, tc, rate: tc == nil ? nil : .fps25)
            XCTAssertEqual(bar.pagePicker.frame, picker, state)
            XCTAssertEqual(bar.timecode.frame.minX, picker.maxX + Kit.rowGap, state)
        }
    }

    /// The narrowest window: the readout gives way to the right before the live position is cut short, and nothing overlaps.
    func test_inTheNarrowestWindowNothingOverlaps() throws {
        let rig = try Rig()
        rig.view.frame = NSRect(x: 0, y: 0, width: 1180, height: 760)
        rig.model.browse(.list("a9f00000-0000-4000-8000-000000000007"))
        for edit in [false, true] {
            if edit { rig.view.enterEdit() }
            rig.timecode("stopped", "01:04:20:11", rate: .fps25)
            let bar = rig.view.topBar
            let shown = bar.subviews.filter { !$0.isHidden && $0.frame.width > 1 && $0.frame.height < bar.bounds.height - 4 }
            for part in shown where part !== bar.timecode {
                XCTAssertFalse(part.frame.insetBy(dx: 1, dy: 0).intersects(bar.timecode.frame), "\(type(of: part)) \(part.frame) over \(bar.timecode.frame), edit \(edit)")
            }
            XCTAssertLessThanOrEqual(bar.timecode.frame.maxX, bar.bounds.maxX)
        }
    }

    // MARK: - A file that follows

    /// Each state in the strip's cell and at the Transport title's right; "It shows Play while a file waits, is frozen, is at
    /// its end or is let go, else Pause"; "the scrubber, Start, Back and Ahead are disabled while a file is waiting or
    /// following, and work in every other state".
    func test_eachStateInTheStripAndOnTheTransportTab() throws {
        let rig = try Rig()
        rig.view.frame = NSRect(x: 0, y: 0, width: 1440, height: 1100)
        rig.timecode("running", "01:01:00:00", rate: .fps25)
        rig.view.tabs.show(.transport)
        rig.model.selectOnly(1)
        let transport = rig.view.tabs.transport
        let cases: [(String, Int?, words: String, plays: Bool, placed: Bool)] = [
            ("waiting", nil, "Waiting", true, true), ("following", nil, "Following", false, true), ("ended", nil, "At its end", true, false),
            ("runningOn", 4_200, "Running on 0:05", false, false), ("runningOn", nil, "Running on", false, false), ("frozen", nil, "No timecode", true, false),
            ("letGo", nil, "Let go", true, false), ("off", nil, "Timecode off", true, false),
        ]
        for (state, left, words, plays, placed) in cases {
            rig.file(state, left: left)
            let cell = try rig.stripCell(1)
            XCTAssertEqual(cell.remaining.stringValue, words)
            XCTAssertEqual(transport.timecodeState.stringValue, words)
            XCTAssertFalse(transport.timecodeState.isHidden)
            XCTAssertEqual(transport.playPause.accessibilityLabel(), plays ? "Play" : "Pause", state)
            XCTAssertEqual(transport.scrubber.isEnabled, !placed, state)
            for button in [transport.start, transport.back, transport.ahead] { XCTAssertEqual(button.isEnabled, !placed, state) }
            XCTAssertTrue(transport.playPause.isEnabled && transport.stop.isEnabled, state)
            XCTAssertEqual(transport.keepPlaying.isHidden, left == nil, "only while it runs on for a set time")
            XCTAssertFalse(transport.loop.isEnabled, "a file that follows doesn't loop")
            let end = left == nil ? frame(transport.timecodeState, in: transport).maxX : frame(transport.keepPlaying, in: transport).maxX - transport.keepPlaying.wordsInset
            XCTAssertEqual(end, transport.bounds.width, accuracy: 0.6, "\(state): at the tab's edge")
            XCTAssertLessThanOrEqual(transport.header.frame.maxX, transport.timecodeState.frame.minX)
        }
        XCTAssertTrue(rig.view.tabs.transport.shownControls.allSatisfy { $0.accessibilityLabel()?.isEmpty == false })
        // Keep Playing sends `play`; the middle button does what it says.
        rig.file("runningOn", left: 4_200)
        transport.keepPlaying.press()
        XCTAssertEqual(rig.commands.last, ["channel 1 play"])
        transport.playPause.press()
        XCTAssertEqual(rig.commands.last, ["channel 1 pause"])
        rig.file("letGo")
        transport.playPause.press()
        XCTAssertEqual(rig.commands.last, ["channel 1 play"], "back to following")
        // A plain file again: the tab as it was before Area 30.
        rig.file(nil)
        XCTAssertTrue(transport.timecodeState.isHidden)
        XCTAssertTrue(transport.loop.isEnabled)
        XCTAssertTrue(transport.scrubber.isEnabled)
        XCTAssertEqual(transport.header.frame.width, transport.bounds.width)
    }

    /// The time left to run on counts down between the events, the title's end standing still.
    func test_theTimeLeftCountsDown() throws {
        let rig = try Rig()
        rig.view.frame = NSRect(x: 0, y: 0, width: 1440, height: 1100)
        rig.timecode("silent")
        rig.view.tabs.show(.transport)
        rig.model.selectOnly(1)
        rig.file("runningOn", left: 8_000)
        let transport = rig.view.tabs.transport
        XCTAssertEqual(transport.timecodeState.stringValue, "Running on 0:08")
        let place = transport.timecodeState.frame
        rig.clock.advance(by: 3)
        rig.settle()
        XCTAssertEqual(transport.timecodeState.stringValue, "Running on 0:05")
        XCTAssertEqual(transport.timecodeState.frame, place)
    }

    // MARK: - The media inspector

    private func content(_ rig: Rig, _ setting: TimecodeSetting?, loop: Bool = false) throws -> (PromptView, MediaInspectorView) {
        var media = MediaContent(ref: try rig.tile("mountains.mp4").tile.id)
        media.timecode = setting
        media.loop = loop
        let panel = EditPopovers.content(model: rig.model, machineRoot: rig.view.machineRoot, draft: ContentDraft(kind: .media, fields: [("body", "")], media: media))
        return (panel, try XCTUnwrap(panel.subviews.compactMap { $0 as? MediaInspectorView }.first))
    }

    private func choose(_ popup: NSPopUpButton, _ title: String) {
        popup.selectItem(withTitle: title)
        _ = popup.sendAction(popup.action, to: popup.target)
    }

    /// Every choice shows its own words, in a cue's popover and in Defaults…: the line between the default and the choices
    /// is never what a pop-up shows.
    func test_everyChoiceShowsItsWords() throws {
        let rig = try Rig()
        let follows: [(TimecodeFollow?, String)] = [(nil, "Item’s Default (Off)"), (.off, "Off"), (.song(offsetMs: 0), "With the Song"),
                                                     (.at(TimecodeStart(tc: "01:00:00:00")), "At a Timecode")]
        for (follow, words) in follows {
            XCTAssertEqual(try content(rig, follow.map { TimecodeSetting(follow: $0) }).1.follow.titleOfSelectedItem, words)
        }
        let stops: [(TimecodeStop?, String)] = [(nil, "Item’s Default (Play)"), (.freeze, "Freeze"), (.runOn(ms: 5_000), "Run On"), (.play, "Keep Playing")]
        for (stop, words) in stops {
            XCTAssertEqual(try content(rig, TimecodeSetting(follow: .song(offsetMs: 0), stop: stop)).1.stop.titleOfSelectedItem, words)
        }
        XCTAssertEqual(try content(rig, nil, loop: true).1.endAction.titleOfSelectedItem, "Loop", "Loop's own words, not the line over it")
    }

    /// "**Timecode**: Off, With the Song and the offset, or At a Timecode and the label. **When it stops**: ... disabled while
    /// the file doesn't follow"; "At the end's Loop is disabled".
    func test_theTwoRowsEnableWhatTheirChoicesTake() throws {
        let rig = try Rig()
        let (panel, inspector) = try content(rig, nil)
        XCTAssertFalse(inspector.stop.isEnabled)
        XCTAssertEqual(inspector.stop.toolTip, "Only for a file that follows timecode")
        XCTAssertFalse(inspector.followField.isEnabled)
        let loop = try XCTUnwrap(inspector.endAction.menu?.items.first { $0.title == "Loop" })
        XCTAssertTrue(loop.isEnabled)
        choose(inspector.follow, "With the Song")
        XCTAssertTrue(inspector.stop.isEnabled)
        XCTAssertTrue(inspector.followField.isEnabled)
        XCTAssertFalse(inspector.afterStart.isHidden)
        XCTAssertFalse(loop.isEnabled)
        XCTAssertEqual(loop.toolTip, "A file that follows timecode doesn’t loop")
        XCTAssertFalse(inspector.stopField.isEnabled, "only Run On takes a time")
        choose(inspector.stop, "Run On")
        XCTAssertTrue(inspector.stopField.isEnabled)
        XCTAssertEqual(inspector.stopField.stringValue, "0:05.00")
        XCTAssertFalse(inspector.thenFreezes.isHidden)
        choose(inspector.follow, "At a Timecode")
        XCTAssertTrue(inspector.afterStart.isHidden)
        XCTAssertEqual(inspector.followField.placeholderString, "00:00:00:00")
        XCTAssertEqual(inspector.followField.accessibilityLabel(), "The timecode it starts at")
        // The two rows on the inspector's own columns, 12 apart.
        panel.finish()
        panel.layoutSubtreeIfNeeded()
        inspector.layoutSubtreeIfNeeded()
        let rows = [inspector.startsField, inspector.follow, inspector.stop].map(\.frame)
        for (above, below) in zip(rows, rows.dropFirst()) { XCTAssertEqual(below.minY, above.maxY + Kit.rowGap) }
        XCTAssertEqual(inspector.follow.frame.minX, inspector.labelColumn)
        XCTAssertEqual(inspector.stop.frame, inspector.follow.frame.offsetBy(dx: 0, dy: Kit.rowGap + Kit.Height.regular))
        XCTAssertEqual(inspector.stopField.frame.minX, inspector.followField.frame.minX)
        XCTAssertEqual(Audit.unlabeled(in: inspector), [])
    }

    /// Defaults… sends what follows as one part of its group, and At a Timecode with none typed holds the panel open.
    func test_defaultsSendsWhatTheFileFollows() throws {
        let rig = try Rig()
        try XCTUnwrap(try rig.tile("mountains.mp4").menuNow?.entry("Defaults…")).choose()
        let made = try XCTUnwrap(rig.view.defaultsPanel)
        let id = try rig.tile("mountains.mp4").tile.id
        choose(made.inspector.follow, "At a Timecode")
        made.panel.commit()
        XCTAssertNotNil(rig.view.defaultsPanel, "one is needed")
        XCTAssertEqual(rig.sent.filter { $0.type == "commands" || $0.type == "command" }.count, 0)
        rig.timecode("running", "01:02:11:08", rate: .fps2997Drop)
        made.inspector.followField.stringValue = "1:2:10:0"
        choose(made.inspector.stop, "Freeze")
        XCTAssertEqual(made.inspector.stop.titleOfSelectedItem, "Freeze")
        made.inspector.followField.stringValue = "1:2:10:0"
        made.panel.commit()
        XCTAssertEqual(rig.commands.last?.count, 1)
        XCTAssertEqual(rig.commands.last?.first,
                       #"edit media \#(id) defaults.timecode { "drop": true, "follow": "at", "rate": { "den": 1001, "num": 30000 }, "stop": "freeze", "tc": "01:02:10:00" }"#,
                       "with the rate being read when it was typed")
        XCTAssertNil(rig.view.defaultsPanel)
    }

    /// Spec 11 §4 as corrected 2026-12-24 — "On a screen too short for one, the picture gives up the height that is missing, and
    /// nothing else moves".
    func test_onAShortScreenThePictureGivesUpItsHeight() throws {
        let rig = try Rig()
        let (panel, inspector) = try content(rig, nil)
        panel.finish()
        inspector.layoutSubtreeIfNeeded()
        let whole = panel.frame.height, rows = inspector.stop.frame.minY - inspector.picture.frame.maxY
        XCTAssertEqual(inspector.picture.frame.height, 270)
        panel.room = whole - 60
        panel.finish()
        inspector.layoutSubtreeIfNeeded()
        XCTAssertEqual(panel.frame.height, whole - 60)
        XCTAssertEqual(inspector.picture.frame.height, 210)
        XCTAssertEqual(inspector.stop.frame.minY - inspector.picture.frame.maxY, rows, "the rows under it as they were")
        panel.room = whole
        panel.finish()
        inspector.layoutSubtreeIfNeeded()
        XCTAssertEqual(inspector.picture.frame.height, 270)
        XCTAssertEqual(panel.frame.height, whole)
        // As the window opens one, on a laptop's screen and on one shorter still, where it keeps 120.
        for (room, height) in [(800, 184), (600, 120)] as [(CGFloat, CGFloat)] {
            rig.view.panelRoom = { _ in room }
            try XCTUnwrap(try rig.tile("mountains.mp4").menuNow?.entry("Defaults…")).choose()
            let made = try XCTUnwrap(rig.view.defaultsPanel)
            made.panel.layoutSubtreeIfNeeded()
            made.inspector.layoutSubtreeIfNeeded()
            XCTAssertEqual(made.inspector.picture.frame.height, height, "\(room)")
            rig.view.closePrompt()
        }
    }

    // MARK: - Longer languages

    /// Spec 10 §18 — "under the accented pseudolanguage and one 40% longer, nothing is clipped": the readout, the Transport
    /// tab's state, the inspector's two rows and the start form, every word of the app's own shown whole.
    func test_nothingIsClippedUnderEitherPseudolanguage() throws {
        let plain: (String) -> String = { $0 }
        defer { try? ViewStrings.install() }
        for (index, transform) in [plain, Pseudolanguage.accented, Pseudolanguage.longer].enumerated() {
            try ViewStrings.install(transform: transform)
            func check(_ view: NSView, _ what: String) {
                view.layoutSubtreeIfNeeded()
                for button in Audit.all(FlatButton.self, in: view) where button.frame.width > 0 && !button.isHidden {
                    XCTAssertTrue(button.titleFits, "\"\(button.title)\" is clipped (\(what), \(index))")
                }
                for inspector in Audit.all(MediaInspectorView.self, in: view) {
                    // Item's Default names the item's own after it, and may be cut in a longer language: its tooltip has it whole.
                    for popup in [inspector.follow, inspector.stop] where index < 2 || !popup.dimsTitle {
                        XCTAssertLessThanOrEqual(popup.fitting.width, popup.frame.width, "\"\(popup.titleOfSelectedItem ?? "")\" is clipped (\(what), \(index))")
                    }
                }
                for label in Audit.all(NSTextField.self, in: view)
                where !label.isEditable && label.tag != Kit.mayTruncate && label.maximumNumberOfLines == 1 && label.frame.width > 0 && !label.isHidden && label.alphaValue > 0 {
                    XCTAssertFalse(Audit.isCutOff(label), "\"\(label.stringValue)\" is clipped: \(label.frame.width) of \(Kit.width(of: label)) points (\(what), \(index))")
                }
                for field in Audit.all(NSTextField.self, in: view) where field.isEditable && field.frame.width > 0 {
                    let words = field.placeholderAttributedString?.size().width ?? 0
                    XCTAssertLessThanOrEqual(ceil(words) + 8, max(8, field.frame.width), "a placeholder is clipped (\(what), \(index))")
                }
            }
            let rig = try Rig()
            rig.view.frame = NSRect(x: 0, y: 0, width: 1440, height: 1100)
            rig.view.tabs.show(.transport)
            rig.model.selectOnly(1)
            for (state, tc) in [("silent", nil), ("absent", nil), ("notAllowed", nil), ("stopped", "01:04:20:11")] as [(String, String?)] {
                rig.timecode(state, tc, rate: tc == nil ? nil : .fps25)
                let bar = rig.view.topBar
                XCTAssertGreaterThanOrEqual(bar.timecode.frame.width, bar.timecode.fitting.width)
                XCTAssertLessThanOrEqual(bar.timecode.frame.maxX, bar.bounds.maxX)
            }
            for (state, left) in [("waiting", nil), ("following", nil), ("ended", nil), ("frozen", nil), ("runningOn", 4_000), ("off", nil)] as [(String, Int?)] {
                rig.file(state, left: left)
                check(rig.view.tabs, "the Transport tab, \(state)")
            }
            for (follow, stop) in [(nil, nil), (.off, nil), (.song(offsetMs: 12_000), .runOn(ms: 5_000)), (.at(TimecodeStart(tc: "01:02:10:00")), .play)]
                as [(TimecodeFollow?, TimecodeStop?)] {
                let (panel, inspector) = try content(rig, TimecodeSetting(follow: follow, stop: stop))
                panel.finish()
                check(panel, "the content popover, \(String(describing: follow))")
                if index < 2 { XCTAssertEqual(inspector.afterStart.alphaValue, 1, "its words have their room") }
            }
            let place = SongStartForm.Place.list(uuid: "a", number: 1)
            for (otherwise, typed) in [(.hour(2), nil), (.songsOwn(TimecodeStart(tc: "05:00:00:00")), "03:00:00:00"), (.place, "03:00:00:00"), (.hour(2), "3")]
                as [(SongStartForm.Otherwise, String?)] {
                let made = SongStartPanel.make(SongStartForm(place: place, own: nil, otherwise: otherwise), model: rig.model)
                if let typed {
                    made.field.stringValue = typed
                    made.field.onType?()
                }
                check(made.panel, "the start form, \(otherwise)")
                if let lead = made.panel.lead { XCTAssertLessThanOrEqual(lead.frame.maxX, made.panel.cancel.frame.minX) }
            }
        }
    }
}
