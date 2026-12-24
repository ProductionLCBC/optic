import AppKit
import XCTest
import OCore
@testable import OApp
@testable import OAppUI

/// Spec 12 §7 — a song's start in the left column: dim at its item's row, and Timecode Start…, from an item's menu and a
/// list's.
@MainActor
final class SongStartViewTests: XCTestCase {
    typealias Rig = EditsViewTests.Rig

    override func setUp() async throws {
        try await MainActor.run { try ViewStrings.install() }
    }

    private let sunday = "b1a70000-0000-4000-8000-000000000001"

    private func starts(_ rig: Rig, _ item: Int, _ tc: String, uses: Bool = true, list: String? = nil) throws -> [String: JSONValue] {
        let playlist = try XCTUnwrap(rig.model.store.catalog?.playlist(uuid: sunday)?.playlist)
        return ["starts": .array([.object(["item": .string(playlist.items[item - 1].uuid.uuidString.lowercased()), "uses": .bool(uses),
                                           "start": .object(["tc": .string(tc)]), "from": .string("place"),
                                           "list": list.map { .object(["tc": .string($0)]) } ?? .null, "hour": .number(2)])])]
    }

    /// Opens the form from a row's menu and answers its question.
    private func form(_ rig: Rig, _ row: RowView, answer: [String: JSONValue]) throws -> PromptView {
        try XCTUnwrap(row.makeMenu?()?.entry("Timecode Start…")).choose()
        rig.answers.last?(.answer(answer))
        return try XCTUnwrap(rig.view.prompt)
    }

    func test_anItemsRowSaysItsStartDimAtItsRight() throws {
        let rig = try Rig()
        rig.expand(sunday)
        let row = try rig.playlistRow("Great Is Thy Faithfulness")
        XCTAssertNil(row.content.trailing)
        rig.base.store.apply(starts: try starts(rig, 2, "01:00:00:00"), playlist: sunday)
        rig.view.layoutSubtreeIfNeeded()
        let shown = try rig.playlistRow("Great Is Thy Faithfulness")
        XCTAssertTrue(shown === row, "in place")
        XCTAssertEqual(shown.content.trailing, "01:00:00:00")
        XCTAssertTrue(shown.content.spoken.hasSuffix("Timecode, 01:00:00:00"), shown.content.spoken)
        // A song that uses none says nothing.
        rig.base.store.apply(starts: try starts(rig, 2, "01:00:00:00", uses: false), playlist: sunday)
        rig.view.layoutSubtreeIfNeeded()
        XCTAssertNil(try rig.playlistRow("Great Is Thy Faithfulness").content.trailing)
    }

    func test_theFormAsDrawn() throws {
        let rig = try Rig()
        rig.expand(sunday)
        let panel = try form(rig, try rig.playlistRow("Great Is Thy Faithfulness"), answer: try starts(rig, 2, "02:00:00:00"))
        let field = try XCTUnwrap(panel.firstField as? TypedField)
        XCTAssertEqual(field.placeholderAttributedString?.string, "Hour 2, by its place")
        XCTAssertEqual(panel.frame.size, NSSize(width: 300, height: 124))
        XCTAssertEqual(field.frame, NSRect(x: 12, y: 44, width: 276, height: 28))
        let clear = try XCTUnwrap(panel.lead)
        XCTAssertFalse(clear.isEnabled, "none is set")
        XCTAssertEqual(clear.frame.minX + clear.wordsFrame.minX, 12, accuracy: 0.6, "a borderless button is placed by its words")
        XCTAssertEqual(panel.save.frame.maxX, 288)
        XCTAssertEqual(panel.save.title, "Set")

        // Typing says what it would be without it; the panel grows a line, and its popover with it.
        var sizes: [NSSize] = []
        panel.onResize = { sizes.append($0) }
        field.stringValue = "3:00"
        field.onType?()
        XCTAssertEqual(panel.shownProblem, "Write it as 03:00:00:00")
        XCTAssertEqual(panel.problem.textColor, Palette.live)
        XCTAssertFalse(panel.save.isEnabled)
        XCTAssertEqual(panel.problem.frame, NSRect(x: 12, y: 76, width: 276, height: 16))
        XCTAssertEqual(sizes, [NSSize(width: 300, height: 144)])
        let before = rig.sent.count
        panel.commit()
        XCTAssertEqual(rig.sent.count, before, "nothing can be set")
        field.stringValue = "3:00:00:00"
        field.onType?()
        XCTAssertEqual(panel.shownProblem, "Without it: hour 2, by its place")
        XCTAssertEqual(panel.problem.textColor, Palette.dimText)
        XCTAssertTrue(panel.save.isEnabled)

        var closed = 0
        panel.onClose = { closed += 1 }
        field.onReturn?()
        XCTAssertEqual(rig.commands.last?.count, 1)
        XCTAssertTrue(rig.commands.last?.first?.hasSuffix("timecodeStart { \"tc\": \"03:00:00:00\" }") == true, "\(rig.commands.last ?? [])")
        XCTAssertEqual(closed, 1)
    }

    func test_aListsStartIsSetFromItsMenuInTheLibrary() throws {
        let rig = try Rig()
        rig.view.layoutSubtreeIfNeeded()
        rig.model.toggle(folder: "Hymns")
        rig.view.layoutSubtreeIfNeeded()
        let row = try XCTUnwrap(rig.view.left.library.rows.first { $0.title.stringValue == "Great Is Thy Faithfulness" })
        try XCTUnwrap(row.makeMenu?()?.entry("Timecode Start…")).choose()
        let panel = try XCTUnwrap(rig.view.prompt)
        let field = try XCTUnwrap(panel.firstField as? TypedField)
        XCTAssertEqual(field.placeholderAttributedString?.string, "By its place in a playlist")
        field.stringValue = "05:00:00:00"
        field.onType?()
        panel.save.onPress?()
        XCTAssertEqual(rig.commands.last, ["edit list 42 timeline.start { \"tc\": \"05:00:00:00\" }"])
    }
}
