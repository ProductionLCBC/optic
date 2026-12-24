// OAppUI — Spec 12 §7, the top bar's timecode: one pill that says where timecode is and switches following off and on.

import AppKit
import OApp
import OCore

/// Spec 12 §7 as corrected 2026-12-24 — "**The top bar** has the readout while this Mac has an input ... It is one control,
/// as edit mode's Live is: a dot, lit while timecode runs, and words, and a click sends `timecode follow toggle` (but for
/// "Microphone not allowed")." Its digits are tabular and drawn in a width that holds any, so nothing beside them moves
/// while they run.
@MainActor
final class TimecodeReadoutView: NSControl {
    static let height = Kit.Height.regular
    /// The pill's ends, the dot, and what stands between its parts.
    private static let leading: CGFloat = 10, trailing: CGFloat = 12, dotSize: CGFloat = 8, gap = Kit.controlGap

    private(set) var readout: TimecodeReadout?
    private(set) var digits: String?
    private(set) var words: String?
    var onPress: (() -> Void)?
    private var isDown = false

    init() {
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.checkBox)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    static let digitsFont = AppFonts.font(.title, .semibold, digits: .tabular)
    /// Words on their own, and beside the digits.
    private static let wordsFont = AppFonts.font(.body, .medium), asideFont = AppFonts.font(.secondary, .medium)
    /// Any timecode's width: every digit is as wide as another.
    private static let digitsWidth = ceil(("00:00:00:00" as NSString).size(withAttributes: [.font: digitsFont]).width)

    /// Takes what the model says now; true when its width may have changed. Called at the display's pace while it runs, so it
    /// draws again only when what it draws is different.
    @discardableResult
    func show(_ next: TimecodeReadout?) -> Bool {
        guard next != readout else { return false }
        let was = fitting.width
        readout = next
        (digits, words) = next.map { TimecodeWording.readout($0.words) } ?? (nil, nil)
        let tip = next.flatMap(TimecodeWording.tooltip)
        if toolTip != tip { toolTip = tip }
        needsDisplay = true
        return fitting.width != was
    }

    var fitting: NSSize { NSSize(width: Self.width(digits: digits != nil, words: words), height: Self.height) }

    /// Its width at its widest while timecode comes and goes, "01:04:20:11 Stopped": what edit mode keeps for it, so the page
    /// picker beside it stands still.
    static var settledWidth: CGFloat { width(digits: true, words: Strings.text(.timecodeStopped)) }

    private static func width(digits: Bool, words: String?) -> CGFloat {
        var x = leading + dotSize + gap
        if digits { x += digitsWidth }
        if let words {
            if digits { x += gap }
            x += ceil((words as NSString).size(withAttributes: [.font: digits ? asideFont : wordsFont]).width)
        }
        return x + trailing
    }

    // MARK: - VoiceOver

    override func accessibilityLabel() -> String? { readout.map(TimecodeWording.spoken) }
    override func accessibilityValue() -> Any? { readout?.isOn == true ? 1 : 0 }
    override func accessibilityPerformPress() -> Bool {
        press()
        return onPress != nil
    }

    // MARK: - Pressing

    func press() { onPress?() }

    override func mouseDown(with event: NSEvent) {
        isDown = true
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard isDown else { return }
        isDown = false
        needsDisplay = true
        if bounds.contains(convert(event.locationInWindow, from: nil)) { press() }
    }

    override func keyDown(with event: NSEvent) {
        let optionReturn = (event.keyCode == 36 || event.keyCode == 76) && event.modifierFlags.contains(.option)
        if event.charactersIgnoringModifiers == " " || optionReturn { press() } else { super.keyDown(with: event) }
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { Kit.showFocusRing(true, on: self, radius: bounds.height / 2) }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { Kit.showFocusRing(false, on: self, radius: bounds.height / 2) }
        return resigned
    }

    // MARK: - Drawing

    /// The pill's fill, its words, and its dot: filled while timecode runs; hollow while it doesn't, and square and red where
    /// something is wrong, so its state isn't told by color alone (Spec 10 §15).
    static func drawn(_ readout: TimecodeReadout, pressed: Bool = false) -> (fill: NSColor, words: NSColor, dot: PillButton.Dot) {
        switch readout.look {
        case .wanted: return (pressed ? Palette.liveTintHover : Palette.liveTint, Palette.liveText, .hollow(Palette.live, square: true))
        case .otherRate: return (pressed ? Palette.browsingTintHover : Palette.browsingTint, Palette.browsingText, .filled(Palette.browsing))
        case .plain:
            let fill = pressed ? Palette.raisedHover : Palette.raised
            if readout.isLit { return (fill, Palette.text, .filled(Palette.outputting)) }
            return (fill, Palette.dimText, readout.isFault ? .hollow(Palette.live, square: true) : .hollow(Palette.dimText, square: false))
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let readout else { return }
        let drawn = Self.drawn(readout, pressed: isDown)
        drawn.fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        let mark = NSRect(x: Self.leading, y: (bounds.height - Self.dotSize) / 2, width: Self.dotSize, height: Self.dotSize)
        switch drawn.dot {
        case .none: break
        case .filled(let color):
            color.setFill()
            NSBezierPath(ovalIn: mark).fill()
        case .hollow(let color, let square):
            color.setStroke()
            let inner = mark.insetBy(dx: 0.75, dy: 0.75)
            let shape = square ? NSBezierPath(roundedRect: inner, xRadius: 1.5, yRadius: 1.5) : NSBezierPath(ovalIn: inner)
            shape.lineWidth = 1.5
            shape.stroke()
        }
        var x = Self.leading + Self.dotSize + Self.gap
        func put(_ text: String, _ font: NSFont) {
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: drawn.words]
            let size = (text as NSString).size(withAttributes: attributes)
            (text as NSString).draw(at: NSPoint(x: x, y: (bounds.height - size.height) / 2), withAttributes: attributes)
        }
        if let digits {
            put(digits, Self.digitsFont)
            x += Self.digitsWidth + Self.gap
        }
        if let words { put(words, digits == nil ? Self.wordsFont : Self.asideFont) }
    }
}
