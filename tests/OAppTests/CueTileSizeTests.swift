import XCTest
@testable import OApp

/// Spec 10 §6 as corrected 2026-12-13 (G-215 to G-218), "The cells' size" —
/// "Every cue cell has one width, the same for every list, chosen as a number
/// of cells a row: the cells fill the row from margin to margin, 12 apart, in
/// whole points, the point or two the division leaves going at the right. The
/// size slider in the grid's header chooses the number, from two a row to as
/// many as fit at 180 points or wider in the grid as it stands, four at first
/// ... The slider moves only from one number to the next ..., and so do a
/// pinch on the grid, one number for each quarter it opens or closes, the
/// slider's arrow keys while it has the focus, and View ▸ Larger Cues ..., one
/// fewer a row, and Smaller Cues (⌘−), one more, as far as the range allows."
final class CueTileSizeTests: XCTestCase {
    /// The grid at 1440 by 900 is 796 wide; with the window full screen on the iMac, 1596.
    func test_theNumberRunsFromTwoToAsManyAsFitAt180() {
        XCTAssertEqual(CueTileSize.least, 180, "180 since Adam's answer of 2026-12-06, in place of 160")
        XCTAssertEqual(CueTileSize.fewest, 2, "two a row the largest since his word after his try of Area 24")
        XCTAssertEqual(CueTileSize.standard, 4, "four at first (G-216)")
        XCTAssertEqual(CueTileSize.most(gridWidth: 796), 4, "the grid at 1440 by 900: two, three or four a row")
        XCTAssertEqual(CueTileSize.most(gridWidth: 1596), 8, "the grid with the window full screen on the iMac")
        XCTAssertEqual(CueTileSize.most(gridWidth: 300), 2, "never under two: the slider keeps one number")
        XCTAssertEqual(CueTileSize.fitting(gridWidth: 300), 1, "a grid too narrow for two at 180 holds one")
        XCTAssertEqual(CueTileSize.fitting(gridWidth: .nan), 1)
        // The most a row fit at 180 or wider, and one more doesn't.
        for width in [400.0, 796, 797, 1000, 1596, 2350] {
            let most = CueTileSize.most(gridWidth: width)
            XCTAssertGreaterThanOrEqual(CueTileSize.width(columns: most, gridWidth: width), 180, "at \(width)")
            XCTAssertLessThan((width - 24 - Double(most) * 12) / Double(most + 1), 180, "at \(width)")
        }
    }

    /// "the cells fill the row from margin to margin, 12 apart, in whole points, the point or two the division leaves
    /// going at the right".
    func test_theCellsFillTheRowInWholePoints() {
        XCTAssertEqual(CueTileSize.width(columns: 2, gridWidth: 796), 380, "about 380 points at 1440 by 900")
        XCTAssertEqual(CueTileSize.width(columns: 3, gridWidth: 796), 249, "three a row are 249")
        XCTAssertEqual(CueTileSize.width(columns: 4, gridWidth: 796), 184, "and four 184")
        XCTAssertEqual(CueTileSize.width(columns: 2, gridWidth: 1596), 780, "about 780 full screen on the iMac")
        for width in stride(from: 400.0, through: 2400, by: 7) {
            for columns in 1...CueTileSize.most(gridWidth: width) {
                let cell = CueTileSize.width(columns: columns, gridWidth: width)
                XCTAssertEqual(cell, cell.rounded(), "whole points")
                let row = Double(columns) * cell + Double(columns - 1) * 12
                let left = width - 24 - row
                XCTAssertGreaterThanOrEqual(left, 0, "\(columns) a row at \(width) fit")
                XCTAssertLessThan(left, Double(columns), "\(columns) a row at \(width): under a point a cell is left over")
            }
        }
        XCTAssertEqual(CueTileSize.width(columns: 1, gridWidth: 150), 180, "never under 180")
        XCTAssertEqual(CueTileSize.width(columns: 3, gridWidth: .infinity), 180)
    }

    /// "`view.json` keeps the number chosen": from two to a ceiling no screen's grid reaches.
    func test_theNumberChosenIsHeldToItsRange() {
        XCTAssertEqual(CueTileSize.clamped(0), 2)
        XCTAssertEqual(CueTileSize.clamped(-3), 2)
        XCTAssertEqual(CueTileSize.clamped(12), 12, "a number a wide screen allows is kept")
        XCTAssertEqual(CueTileSize.clamped(900), CueTileSize.ceiling)
        XCTAssertEqual(CueTileSize.clamped(6, gridWidth: 796), 4, "the slider, a pinch or a menu hold it to the grid's range")
        XCTAssertEqual(CueTileSize.clamped(1, gridWidth: 796), 2)
    }

    /// "where that would take them under 180 points the row holds as many as fit at 180 or wider (one in a grid too
    /// narrow for two, never under 180), and the number chosen comes back as the grid widens again".
    func test_theRowShowsTheNumberChosenOrAsManyAsFit() {
        XCTAssertEqual(CueTileSize.shownColumns(6, gridWidth: 1596), 6)
        XCTAssertEqual(CueTileSize.shown(6, gridWidth: 1596), 252)
        XCTAssertEqual(CueTileSize.shownColumns(6, gridWidth: 796), 4, "a narrower grid: as many as fit at 180")
        XCTAssertEqual(CueTileSize.shown(6, gridWidth: 796), 184)
        XCTAssertEqual(CueTileSize.shownColumns(3, gridWidth: 796), 3, "the number stays as the grid narrows")
        XCTAssertEqual(CueTileSize.shown(3, gridWidth: 700), 217, "and the cells shrink to fill the row")
        XCTAssertEqual(CueTileSize.shown(3, gridWidth: 900), 284, "or grow")
        XCTAssertEqual(CueTileSize.shownColumns(2, gridWidth: 300), 1, "too narrow for two: one")
        XCTAssertEqual(CueTileSize.shown(2, gridWidth: 300), 276, "filling the row")
        XCTAssertEqual(CueTileSize.shown(2, gridWidth: 150), 180, "never under 180")
    }

    /// "View ▸ Larger Cues ..., one fewer a row, and Smaller Cues (⌘−), one more, as far as the range allows".
    func test_theMenusStepOneNumber() {
        XCTAssertEqual(CueTileSize.larger(4, gridWidth: 796), 3)
        XCTAssertEqual(CueTileSize.larger(2, gridWidth: 796), 2, "as far as the range allows")
        XCTAssertEqual(CueTileSize.smaller(3, gridWidth: 796), 4)
        XCTAssertEqual(CueTileSize.smaller(4, gridWidth: 796), 4)
        XCTAssertEqual(CueTileSize.smaller(4, gridWidth: 1596), 5, "a wider grid lets it grow")
    }

    /// "a pinch on the grid, one number for each quarter it opens or closes (G-218)".
    func test_aPinchStepsOneNumberAQuarter() {
        XCTAssertEqual(CueTileSize.pinchStep, 0.25)
        var travel = 0.0
        var steps = 0
        for _ in 0..<2 {
            let next = CueTileSize.pinch(travel: travel, by: 0.1)
            travel = next.travel
            steps += next.steps
        }
        XCTAssertEqual(steps, 0, "a fifth opened is no step yet")
        let third = CueTileSize.pinch(travel: travel, by: 0.1)
        XCTAssertEqual(third.steps, 1, "past a quarter: one step, larger")
        XCTAssertEqual(third.travel, 0.05, accuracy: 1e-9, "the rest kept toward the next")
        XCTAssertEqual(CueTileSize.pinch(travel: 0, by: 0.6).steps, 2, "a wide pinch steps two")
        XCTAssertEqual(CueTileSize.pinch(travel: 0, by: -0.3).steps, -1, "closing: smaller")
        XCTAssertEqual(CueTileSize.pinch(travel: 0.1, by: -0.2).steps, 0, "opening and closing cancel")
        XCTAssertEqual(CueTileSize.pinch(travel: 0, by: .nan).steps, 0)
    }

    /// "The picture keeps the thumbnail's 16:9 shape ... Its parts stand 8 points from its edges and from each other,
    /// 11 at the left ...: the picture, as wide as the cell inside those margins ...; the chip line and the label line,
    /// 16 points high each; and with Notes on the note line, 14 high, 4 under the label. So at 212 points a cell is 173
    /// high ..., at 180 it is 155 and at 480, 323. Compact drops the pictures at any size, leaving the chip line and the
    /// label line, 56 high."
    func test_theCellsHeightFollowsItsWidthAndTheParts() {
        XCTAssertEqual(CueTileSize.picture(cellWidth: 212), CueTileSize.Size(width: 193, height: 109))
        XCTAssertEqual(CueTileSize.picture(cellWidth: 180), CueTileSize.Size(width: 161, height: 91))
        XCTAssertEqual(CueTileSize.picture(cellWidth: 480), CueTileSize.Size(width: 461, height: 259))
        let all = CueTileSize.Parts(thumbnails: true, chips: true, notes: false)
        XCTAssertEqual(CueTileSize.height(cellWidth: 212, parts: all), 173)
        XCTAssertEqual(CueTileSize.height(cellWidth: 180, parts: all), 155)
        XCTAssertEqual(CueTileSize.height(cellWidth: 320, parts: all), 233)
        XCTAssertEqual(CueTileSize.height(cellWidth: 480, parts: all), 323)
        XCTAssertEqual(CueTileSize.height(cellWidth: 212, parts: .init(thumbnails: false, chips: true, notes: false)), 56, "Compact")
        XCTAssertEqual(CueTileSize.height(cellWidth: 480, parts: .init(thumbnails: false, chips: true, notes: false)), 56, "at any size")
        XCTAssertEqual(CueTileSize.height(cellWidth: 212, parts: .init(thumbnails: true, chips: true, notes: true)), 191, "18 taller with Notes")
        XCTAssertEqual(CueTileSize.height(cellWidth: 212, parts: .init(thumbnails: false, chips: false, notes: false)), 32, "the label line alone")
        // Every size's picture is the thumbnail's shape, to within a point's rounding.
        for width in stride(from: 180.0, through: 480, by: 1) {
            let picture = CueTileSize.picture(cellWidth: width)
            XCTAssertEqual(picture.width * 9 / 16, picture.height, accuracy: 0.5, "at \(width)")
        }
    }
}
