// OAppUI — Spec 13 §9, an audio set's glyph: "the ♪ glyph of a sound item with a stack behind it".

import AppKit

/// Spec 13 §9 — "a set's tile has the ♪ glyph of a sound item with a stack behind it": three cards, the front one with the
/// ♪, as `docs/mockups/optimize-and-sets.mockup.html` draws them on a tile, in a list's row and on the strip. It takes the
/// size of what it stands on: the drawing's cards are 58 by 41 in a picture 62 high.
@MainActor
final class SetGlyphView: NSView {
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// It takes no presses: what it stands on does.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        // Drawn at the drawing's size, and scaled down where there is less room.
        let scale = min(1, bounds.height / 54, bounds.width / 72)
        context.saveGState()
        context.translateBy(x: bounds.midX, y: bounds.midY)
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -29, y: -20.5)
        for (x, y, alpha) in [(12.0, 0.0, 0.5), (7.0, 4.0, 0.75), (1.0, 9.0, 1.0)] {
            let card = NSRect(x: x, y: y, width: 44, height: 32).insetBy(dx: 0.5, dy: 0.5)
            context.saveGState()
            context.setAlpha(CGFloat(alpha))
            let path = NSBezierPath(roundedRect: card, xRadius: Kit.Corner.small, yRadius: Kit.Corner.small)
            Palette.raised.setFill()
            path.fill()
            Palette.hairlineStrong.setStroke()
            path.stroke()
            context.restoreGState()
            guard alpha == 1 else { continue }
            let note = NSAttributedString(string: "♪", attributes: [.font: AppFonts.font(.title), .foregroundColor: Palette.text])
            let words = note.size()
            note.draw(at: NSPoint(x: card.midX - words.width / 2, y: card.midY - words.height / 2))
        }
        context.restoreGState()
    }
}
