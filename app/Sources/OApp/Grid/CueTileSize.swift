// OApp — Spec 10 §6 as corrected 2026-12-13 (G-215), the cells' size.

import Foundation

/// Spec 10 §6 as corrected 2026-12-13 (G-215), "The cells' size" — "Every cue
/// cell has one width, the same for every list, chosen as a number of cells a
/// row: the cells fill the row from margin to margin, 12 apart, in whole
/// points, the point or two the division leaves going at the right. The size
/// slider in the grid's header chooses the number, from two a row to as many
/// as fit at 180 points or wider in the grid as it stands, four at first ...
/// When the window or a column's divider changes the grid's width, the number
/// stays and the cells grow or shrink to fill the row; where that would take
/// them under 180 points the row holds as many as fit at 180 or wider ..., and
/// the number chosen comes back as the grid widens again."
public enum CueTileSize {
    /// "as many as fit at 180 points or wider" (180 in place of 160 on Adam's answer of 2026-12-06).
    public static let least: Double = 180
    /// "from two a row" (two a row the largest since Adam's word of 2026-12-06).
    public static let fewest = 2
    /// "four at first" (G-216).
    public static let standard = 4
    /// A number kept in `view.json` that no grid could show at 180 points is held here: no screen gives a grid of
    /// 7,700 points, the width forty cells of 180 need.
    public static let ceiling = 40
    /// The width the cells take before the grid has first been laid out, when no width of the grid is known yet.
    public static let unplacedWidth: Double = 212
    /// "one number for each quarter it opens or closes" (G-218).
    public static let pinchStep = 0.25
    /// The grid's margins and the room between two cells (Spec 10 §4: 12 from the panel's sides, cells 12 apart).
    public static let margin: Double = 12
    public static let gap: Double = 12

    /// How many cells a row of a grid `gridWidth` wide holds at 180 points or wider; never under one.
    public static func fitting(gridWidth: Double) -> Int {
        guard gridWidth.isFinite else { return 1 }
        return max(1, Int(((gridWidth - 2 * margin + gap) / (least + gap)).rounded(.down)))
    }

    /// The slider's other end, "as many as fit at 180 points or wider in the grid as it stands"; never under two, so a
    /// grid too narrow for two at 180 leaves the slider one number, two.
    public static func most(gridWidth: Double) -> Int { max(fewest, fitting(gridWidth: gridWidth)) }

    /// A number chosen, as `view.json` keeps it: from two to the ceiling.
    public static func clamped(_ columns: Int) -> Int { min(ceiling, max(fewest, columns)) }

    /// A number the slider, a pinch or the menus choose, held to the range of a grid `gridWidth` wide.
    public static func clamped(_ columns: Int, gridWidth: Double) -> Int { min(most(gridWidth: gridWidth), clamped(columns)) }

    /// "where that would take them under 180 points the row holds as many as fit at 180 or wider ..., and the number
    /// chosen comes back as the grid widens again": the number a row shows.
    public static func shownColumns(_ chosen: Int, gridWidth: Double) -> Int {
        min(clamped(chosen), fitting(gridWidth: gridWidth))
    }

    /// "the cells fill the row from margin to margin, 12 apart, in whole points": the width of `columns` cells a row,
    /// rounded down; never under 180, so in a grid narrower than one cell of 180 it runs past the right margin.
    public static func width(columns: Int, gridWidth: Double) -> Double {
        guard gridWidth.isFinite, columns > 0 else { return least }
        let count = Double(columns)
        return max(least, ((gridWidth - 2 * margin - (count - 1) * gap) / count).rounded(.down))
    }

    /// The width the cells show in a grid `gridWidth` wide with `chosen` a row chosen.
    public static func shown(_ chosen: Int, gridWidth: Double) -> Double {
        width(columns: shownColumns(chosen, gridWidth: gridWidth), gridWidth: gridWidth)
    }

    /// View ▸ Larger Cues (⌘+, or ⌘=): "one fewer a row", from the number shown.
    public static func larger(_ shown: Int, gridWidth: Double) -> Int { clamped(shown - 1, gridWidth: gridWidth) }

    /// View ▸ Smaller Cues (⌘−): "one more", from the number shown.
    public static func smaller(_ shown: Int, gridWidth: Double) -> Int { clamped(shown + 1, gridWidth: gridWidth) }

    /// A pinch's travel since the gesture began, and the magnification AppKit just reported (0.1 for a tenth wider):
    /// how many numbers it steps, positive for larger cells (fewer a row), and the travel kept toward the next step.
    public static func pinch(travel: Double, by magnification: Double) -> (steps: Int, travel: Double) {
        let total = travel + (magnification.isFinite ? magnification : 0)
        let steps = Int((total / pinchStep).rounded(.towardZero))
        return (steps, total - Double(steps) * pinchStep)
    }

    // MARK: - What a cell of a width holds

    /// "Its parts stand 8 points from its edges and from each other, 11 at the left, where the section's edge stands".
    public static let inset: Double = 8
    public static let leftInset: Double = 11
    /// "the chip line and the label line, 16 points high each; and with Notes on the note line, 14 high, 4 under the label".
    public static let lineHeight: Double = 16
    public static let noteHeight: Double = 14
    public static let noteGap: Double = 4

    public struct Size: Equatable, Sendable {
        public var width: Double
        public var height: Double

        public init(width: Double, height: Double) {
            self.width = width
            self.height = height
        }
    }

    /// The parts a cell shows, from the grid's View menu (Spec 10 §6, "The grid header").
    public struct Parts: Equatable, Sendable {
        public var thumbnails: Bool
        public var chips: Bool
        public var notes: Bool

        public init(thumbnails: Bool, chips: Bool, notes: Bool) {
            self.thumbnails = thumbnails
            self.chips = chips
            self.notes = notes
        }

        public init(_ settings: ViewSettings) {
            self.init(thumbnails: settings.showsThumbnails, chips: settings.showsChips, notes: settings.showsNotes)
        }
    }

    /// "The picture keeps the thumbnail's 16:9 shape ...: the picture, as wide as the cell inside those margins".
    public static func picture(cellWidth: Double) -> Size {
        let width = cellWidth - leftInset - inset
        return Size(width: width, height: (width * 9 / 16).rounded())
    }

    /// "So at 212 points a cell is 173 high ..., at 180 it is 155 and at 380, 267. Compact drops the pictures at any
    /// size, leaving the chip line and the label line, 56 high."
    public static func height(cellWidth: Double, parts: Parts) -> Double {
        var height = inset
        if parts.thumbnails { height += picture(cellWidth: cellWidth).height + inset }
        if parts.chips { height += lineHeight + inset }
        height += lineHeight
        if parts.notes { height += noteGap + noteHeight }
        return height + inset
    }
}
