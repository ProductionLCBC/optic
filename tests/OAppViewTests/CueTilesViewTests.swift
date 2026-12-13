import AppKit
import XCTest
import OCore
@testable import OApp
@testable import OAppUI

/// Spec 10 §6 as corrected 2026-12-06 (Area 24) — the grid's header and View
/// menu for the cells' size and Changes Only: "the size slider (below), and
/// the View menu: chips, trigger glyph, notes, Compact, which drops the
/// thumbnails, and Changes Only (below), which is disabled while Compact is on.
/// While Changes Only is on and Compact off, a quiet "Changes only" tag follows
/// the count." Spec 10 §4's spacing rule for the header's row.
@MainActor
final class CueTilesViewTests: XCTestCase {
    typealias Rig = DropsViewTests.Rig

    override func setUp() async throws {
        try await MainActor.run { try ViewStrings.install() }
    }

    func test_theGridsViewMenuHoldsChangesOnlyDisabledUnderCompact() throws {
        let rig = try Rig()
        let grid = rig.view.grid
        var menu = grid.viewMenu()
        XCTAssertEqual(menu.items.map(\.title), ["Chips", "Triggers", "Notes", "Section Names", "", "Compact", "Changes Only"])
        let changes = try XCTUnwrap(menu.items.last)
        XCTAssertTrue(changes.isEnabled)
        XCTAssertEqual(changes.state, .off)
        XCTAssertTrue(grid.changesTag.isHidden, "no tag while it is off")
        menu.performActionForItem(at: menu.items.count - 1)
        XCTAssertTrue(rig.model.settings.changesOnly)
        rig.view.layoutSubtreeIfNeeded()
        XCTAssertFalse(grid.changesTag.isHidden, "the tag while it is on")
        XCTAssertEqual(grid.changesTag.accessibilityLabel() ?? grid.changesTag.text, "Changes only")
        menu = grid.viewMenu()
        XCTAssertEqual(menu.items.last?.state, .on)
        // Compact drops the pictures: Changes Only is disabled, its tag goes, and the setting is kept for later.
        rig.model.change { $0.showsThumbnails = false }
        menu = grid.viewMenu()
        XCTAssertEqual(menu.items.first { $0.title == "Compact" }?.state, .on)
        XCTAssertEqual(menu.items.last?.isEnabled, false)
        XCTAssertTrue(grid.changesTag.isHidden)
        XCTAssertTrue(rig.model.settings.changesOnly)
        XCTAssertFalse(rig.model.settings.showsChangesOnly)
    }

    /// The cells of the grid's first list, and how many of them stand on its first row.
    private func firstRow(_ grid: GridView) -> (cells: [CueCellView], count: Int) {
        let first = grid.document.cells.first?.section.listUuid
        let cells = grid.document.cells.filter { $0.section.listUuid == first }
        let top = cells.first?.frame.minY
        return (cells, cells.filter { $0.frame.minY == top }.count)
    }

    /// The first row, laid out at the number a row: as many cells as the number (the fixture's first list is longer),
    /// each the width that fills the row, the last one ending within a point a cell of the right margin.
    private func assertFillsTheRow(_ grid: GridView, columns: Int, _ what: String, line: UInt = #line) {
        let width = Double(grid.scroll.contentSize.width)
        let (cells, count) = firstRow(grid)
        XCTAssertEqual(count, columns, "\(what): \(columns) a row", line: line)
        let cellWidth = CGFloat(CueTileSize.width(columns: columns, gridWidth: width))
        XCTAssertTrue(cells.allSatisfy { $0.frame.width == cellWidth }, "\(what): each \(cellWidth) wide", line: line)
        let rowEnd = cells.prefix(count).map(\.frame.maxX).max() ?? 0
        XCTAssertLessThan(CGFloat(width) - 12 - rowEnd, CGFloat(columns), "\(what): the row reaches the right margin", line: line)
        XCTAssertGreaterThanOrEqual(CGFloat(width) - 12 - rowEnd, 0, "\(what): and stays inside it", line: line)
    }

    /// Spec 10 §6 as corrected 2026-12-13 (G-215 to G-218) — "The size slider in the grid's header chooses the number,
    /// from two a row to as many as fit at 180 points or wider in the grid as it stands, four at first ... The slider
    /// moves only from one number to the next, a mark under its track at each ..., and so do a pinch on the grid, one
    /// number for each quarter it opens or closes, the slider's arrow keys while it has the focus, and View ▸ Larger
    /// Cues ..., one fewer a row, and Smaller Cues (⌘−), one more, as far as the range allows" (the keys tested in
    /// `EntryTests`).
    func test_theSliderAPinchAndTheMenusChooseTheNumberARow() throws {
        let rig = try Rig()
        let grid = rig.view.grid
        rig.view.layoutSubtreeIfNeeded()
        let most = CueTileSize.most(gridWidth: Double(grid.scroll.contentSize.width))
        XCTAssertGreaterThanOrEqual(most, 4, "the rig's grid has room for four a row at 180")
        XCTAssertEqual(rig.model.mostCueColumns, most)
        XCTAssertEqual(rig.model.shownCueColumns, 4, "four at first")
        assertFillsTheRow(grid, columns: 4, "at first")
        // The slider: its value the number with its sign turned, so two a row, the largest, is at its right end.
        XCTAssertEqual(grid.size.doubleValue, -4)
        XCTAssertEqual(grid.size.minValue, -Double(most))
        XCTAssertEqual(grid.size.maxValue, -2)
        XCTAssertEqual(grid.size.numberOfTickMarks, most - 1, "a mark at each number")
        XCTAssertTrue(grid.size.allowsTickMarkValuesOnly, "no in-between")
        XCTAssertTrue(grid.size.isEnabled)
        // Each mark drawn under the head's middle at its number (G-217), the most a row at the left.
        let cell = try XCTUnwrap(grid.size.cell as? KitSliderCell)
        let flipped = grid.size.isFlipped
        let centers = cell.markCenters(in: grid.size.bounds)
        XCTAssertEqual(centers.count, most - 1)
        for (index, columns) in (CueTileSize.fewest...most).reversed().enumerated() {
            grid.size.doubleValue = -Double(columns)
            XCTAssertEqual(cell.knobRect(flipped: flipped).midX, centers[index], accuracy: 1, "the mark for \(columns) a row")
        }
        grid.size.doubleValue = -4
        XCTAssertEqual(grid.size.accessibilityLabel(), "Cue size")
        XCTAssertEqual(grid.size.accessibilityValueDescription(), "4 cues a row")
        // A drag lands on a mark: the value between two numbers is taken to the nearer.
        grid.size.doubleValue = -2.8
        XCTAssertEqual(grid.size.doubleValue, -3, "AppKit holds the head to the marks")
        _ = grid.size.sendAction(grid.size.action, to: grid.size.target)
        XCTAssertEqual(rig.model.settings.cueColumns, 3)
        XCTAssertEqual(grid.size.accessibilityValueDescription(), "3 cues a row", "VoiceOver's value follows")
        rig.view.layoutSubtreeIfNeeded()
        assertFillsTheRow(grid, columns: 3, "from the slider")
        // The arrow keys step one mark.
        grid.size.moveLeft(nil)
        XCTAssertEqual(rig.model.settings.cueColumns, 4, "left: smaller cells, one more a row")
        grid.size.moveRight(nil)
        XCTAssertEqual(rig.model.settings.cueColumns, 3)
        // A pinch: a fifth opened is no step yet, past a quarter one, larger.
        rig.model.pinchBegan()
        rig.model.pinchCues(by: 0.1)
        rig.model.pinchCues(by: 0.1)
        XCTAssertEqual(rig.model.settings.cueColumns, 3)
        rig.model.pinchCues(by: 0.1)
        XCTAssertEqual(rig.model.settings.cueColumns, 2, "one fewer a row")
        XCTAssertFalse(rig.model.canEnlargeCues, "Larger Cues is disabled at two a row")
        rig.model.largerCues()
        XCTAssertEqual(rig.model.settings.cueColumns, 2, "as far as the range allows")
        rig.view.layoutSubtreeIfNeeded()
        assertFillsTheRow(grid, columns: 2, "two a row")
        XCTAssertEqual(grid.size.doubleValue, -2, "the slider follows")
        // The menus step one number; the range holds them.
        rig.model.smallerCues()
        XCTAssertEqual(rig.model.settings.cueColumns, 3)
        for _ in 0..<10 { rig.model.smallerCues() }
        XCTAssertEqual(rig.model.settings.cueColumns, most, "as many as fit at 180, no more")
        XCTAssertFalse(rig.model.canShrinkCues)
        rig.view.layoutSubtreeIfNeeded()
        assertFillsTheRow(grid, columns: most, "the most a row")
        XCTAssertGreaterThanOrEqual(rig.model.shownCueWidth, 180)
        rig.model.largerCues()
        XCTAssertEqual(rig.model.settings.cueColumns, most - 1)
        rig.model.setCueColumns(most + 3)
        XCTAssertEqual(rig.model.settings.cueColumns, most, "a number past the range is held to it")
        // Reset Layout puts back four a row and full pictures.
        rig.model.change { $0.changesOnly = true }
        rig.model.resetLayout()
        XCTAssertEqual(rig.model.settings.cueColumns, 4)
        XCTAssertFalse(rig.model.settings.changesOnly)
        rig.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(grid.size.doubleValue, -4)
    }

    /// "When the window or a column's divider changes the grid's width, the number stays and the cells grow or shrink
    /// to fill the row (G-215); where that would take them under 180 points the row holds as many as fit at 180 or
    /// wider ..., and the number chosen comes back as the grid widens again. `view.json` keeps the number chosen."
    func test_theNumberStaysThroughAResizeAndFewerShowWhere180WontFit() throws {
        let rig = try Rig()
        let grid = rig.view.grid
        rig.view.layoutSubtreeIfNeeded()
        rig.model.setCueColumns(3)
        rig.view.layoutSubtreeIfNeeded()
        let wide = rig.model.shownCueWidth
        assertFillsTheRow(grid, columns: 3, "at the standard right column")
        // The right column widened to its most: the grid narrows, the number stays and the cells shrink to fill it.
        rig.model.resize { $0.rightColumnWidth = ViewSettings.rightWidth.max }
        rig.view.layoutSubtreeIfNeeded()
        XCTAssertLessThan(rig.model.shownCueWidth, wide)
        assertFillsTheRow(grid, columns: 3, "the grid narrowed")
        XCTAssertEqual(grid.size.doubleValue, -3)
        // The most a row chosen; the narrower grid holds fewer at 180, so fewer show and the slider shows them.
        rig.model.resize { $0.rightColumnWidth = ViewSettings.rightWidth.standard }
        rig.view.layoutSubtreeIfNeeded()
        let most = rig.model.mostCueColumns
        rig.model.setCueColumns(most)
        rig.model.resize { $0.rightColumnWidth = ViewSettings.rightWidth.max }
        rig.view.layoutSubtreeIfNeeded()
        let fewer = CueTileSize.fitting(gridWidth: Double(grid.scroll.contentSize.width))
        XCTAssertLessThan(fewer, most, "the narrower grid holds fewer at 180")
        XCTAssertEqual(rig.model.shownCueColumns, fewer)
        assertFillsTheRow(grid, columns: fewer, "fewer where 180 won't fit")
        XCTAssertEqual(rig.model.settings.cueColumns, most, "the number chosen is kept")
        XCTAssertEqual(grid.size.doubleValue, -Double(fewer), "the slider shows the number shown, at its left end")
        XCTAssertEqual(grid.size.minValue, -Double(fewer))
        XCTAssertFalse(rig.model.canShrinkCues)
        // Back again: the number chosen comes back.
        rig.model.resize { $0.rightColumnWidth = ViewSettings.rightWidth.standard }
        rig.view.layoutSubtreeIfNeeded()
        assertFillsTheRow(grid, columns: most, "widened again")
        XCTAssertEqual(grid.size.doubleValue, -Double(most))
    }

    /// Spec 10 §4, "Spacing" — the header's row 12 from the panel's top and sides; "the controls of a row 8 apart,
    /// groups of controls 12": the search field, then the size slider and View, which go together; all on one middle.
    func test_theHeadersRowKeepsTheSpacingRule() throws {
        let rig = try Rig()
        rig.model.change { $0.changesOnly = true }
        rig.view.layoutSubtreeIfNeeded()
        let grid = rig.view.grid
        XCTAssertEqual(grid.view.frame.maxX, grid.bounds.width - 12)
        XCTAssertEqual(grid.view.frame.minY, 12)
        XCTAssertEqual(grid.size.frame.maxX + 8, grid.view.frame.minX, "the slider 8 before View")
        XCTAssertEqual(grid.search.frame.maxX + 12, grid.size.frame.minX, "the search field 12 before the slider")
        XCTAssertEqual(grid.changesTag.frame.minX, grid.detail.frame.maxX + 8, "the tag 8 after the count")
        for control in [grid.search, grid.size, grid.view, grid.changesTag] as [NSView] {
            XCTAssertEqual(control.frame.midY, grid.view.frame.midY, accuracy: 0.5, "\(type(of: control)) on the row's middle")
        }
    }
}
