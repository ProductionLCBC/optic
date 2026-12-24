// OAppUI — Spec 10 §6, "Importing", and Spec 13 §8: the jobs the pool's header lists, each a row.

import AppKit
import OApp
import OCore

/// One row of the pool header's jobs: "each file's progress and outcome",
/// with Cancel while something waits on it and Dismiss once it is over
/// (Spec 10 §6, "Importing").
///
/// Spec 13 §8 — "A job's row in the header says "Baptism.mov: converting… 42%, about 14 s left", with a bar at its left and
/// why at its end, "HDR, rotated" ... It has Use the Original, disabled where the engine can't play it ("Project O can't
/// play AV1"), and Cancel." Drawn in `docs/mockups/optimize-and-sets.mockup.html`. The row is made once and updated in
/// place: a conversion says how far it is four times a second, and a press on a button of a row made again would be lost.
@MainActor
final class ImportRowView: Surface {
    /// The row's height, and the gap between two.
    static let height: CGFloat = Kit.Height.regular
    static let gap: CGFloat = Kit.Space.tight
    static let barWidth: CGFloat = 96
    let label = Kit.content(Kit.label("", .secondary, digits: .tabular))
    /// Why, after the words: "· HDR, rotated".
    let why = Kit.label("", .secondary, color: Palette.dimText)
    let bar = ProgressBar(frame: .zero)
    let original = FlatButton(Strings.text(.importUseOriginal), style: .plain)
    /// Cancel, or Dismiss once it is over.
    let button = FlatButton(style: .plain)
    private(set) var row: ImportRow
    /// Whether a row in the list has a bar: then the words of each start after its place, so they line up.
    var leavesRoomForBar = false { didSet { if leavesRoomForBar != oldValue { needsLayout = true } } }
    private weak var model: ShowModel?
    /// Lets go by what is pressed as the row's buttons change, or as it takes another's place: a click aimed at one file's
    /// Cancel isn't the next one's.
    let hold: PressHold

    init(_ row: ImportRow, model: ShowModel) {
        self.row = row
        self.model = model
        hold = PressHold { [weak model] in model?.now ?? 0 }
        super.init(frame: .zero)
        bar.track = Palette.strongPressed
        bar.setAccessibilityElement(false)
        for button in [original, button] { button.textSize = .secondary }
        let id = row.id
        original.onPress = { [weak model] in model?.imports.useOriginal(row: id) }
        button.onPress = { [weak self, weak model] in
            guard let self, let model else { return }
            if self.row.isOver { model.imports.dismiss(row: id) } else { model.imports.cancelFromPool(row: id) }
        }
        for view in [bar, label, why, original, button, hold] as [NSView] { addSubview(view) }
        show(row)
    }

    /// The row, or its buttons, have just come where they are.
    private func settle() {
        hold.hold([NSRect(x: 0, y: 0, width: 100_000, height: 1000)], for: model?.doubleClickInterval() ?? 0)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private static let cutShort = paragraph(.byTruncatingTail)
    /// A refusal's: on two lines where the list is narrow, and cut short at the end of the last.
    private static let wrapping = paragraph(.byWordWrapping)

    private static func paragraph(_ mode: NSLineBreakMode) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = mode
        return style
    }

    /// Takes the row as it stands now, touching only what changed. A refusal is the line to read; what ended well is quiet.
    func show(_ row: ImportRow) {
        self.row = row
        let had = [original.isHidden ? "" : original.title, button.isHidden ? "" : button.title]
        defer { if had != [original.isHidden ? "" : original.title, button.isHidden ? "" : button.title] { settle() } }
        let words = ImportWording.row(row)
        setWords(words)
        let reasons = row.isConversion ? ImportWording.reasons(row.reasons, format: row.unplayable) : ""
        let reasonWords = reasons.isEmpty ? "" : "· " + reasons
        if why.stringValue != reasonWords { why.stringValue = reasonWords }
        why.isHidden = reasons.isEmpty
        let help = reasons.isEmpty ? words : words + " · " + reasons
        if toolTip != help { toolTip = help }
        bar.isHidden = !row.isConversion
        if case .converting(let progress, _, let paused) = row.state {
            if bar.fraction != progress ?? 0 { bar.fraction = progress ?? 0 }
            let color = paused ? Palette.faintText : Palette.text
            if bar.color != color { bar.color = color }
        } else if bar.fraction != 0 {
            bar.fraction = 0
        }
        // Spec 13 §8 — "disabled where the engine can't play it", and under the lock as an import is.
        original.isHidden = !row.offersOriginal
        let cannot = model?.imports.cannotUseOriginal(row: row)
        original.isEnabled = cannot == nil
        original.reason = cannot.map(ImportWording.cannotUseOriginal)
        original.setAccessibilityLabel(Strings.text(.importUseOriginalLabel, row.name))
        button.isHidden = !row.canCancel && !row.isOver
        let title = Strings.text(row.isOver ? .importDismiss : .cancel)
        if button.title != title { button.title = title }
        button.setAccessibilityLabel(Strings.text(row.isOver ? .importDismissLabel : (row.isConversion ? .importCancelLabel : .dropCancel), row.name))
        let locked = row.isConversion ? model?.imports.cannotImport : nil
        button.isEnabled = locked == nil
        button.reason = ShowWording.unavailable(locked)
        needsLayout = true
    }

    /// The words, the file's name standing out from what is said of it, as drawn.
    private func setWords(_ words: String) {
        guard label.stringValue != words else { return }
        let color = row.staysUntilDismissed ? Palette.browsingText : (row.isOver ? Palette.dimText : Palette.text)
        let text = NSMutableAttributedString(string: words, attributes: [.font: AppFonts.font(.secondary, digits: .tabular), .foregroundColor: color,
                                                                         .paragraphStyle: row.staysUntilDismissed ? Self.wrapping : Self.cutShort])
        let name = (words as NSString).range(of: row.name)
        if name.location != NSNotFound { text.addAttribute(.font, value: AppFonts.font(.secondary, .semibold, digits: .tabular), range: name) }
        label.attributedStringValue = text
    }

    /// The width a conversion's row needs on one line: with the widest words it will have, so it doesn't change its shape
    /// under a hand on its buttons as they change.
    private func oneLine() -> CGFloat {
        let gap = Kit.controlGap
        if measured?.name != row.name || measured?.why != why.stringValue {
            let words = ImportWording.widest(row.name).map { words -> CGFloat in
                let made = Kit.label(words, .secondary, digits: .tabular)
                return Kit.width(of: made)
            }.max() ?? 0
            // The name is a little wider in its heavier face.
            measured = (row.name, why.stringValue, words * 1.04 + (why.isHidden ? 0 : Kit.width(of: why) + 4))
        }
        let buttons = [button, original].filter { !$0.isHidden }.map { $0.fitting.width + gap }.reduce(0, +)
        return Self.barWidth + gap + (measured?.width ?? 0) + buttons
    }

    private var measured: (name: String, why: String, width: CGFloat)?

    /// Whether the row takes two lines at a width: a conversion whose words, bar and buttons don't fit on one, in edit
    /// mode's Media tab or in a longer language, and there what must be read too.
    private func takesTwoLines(width: CGFloat) -> Bool {
        if row.isConversion { return oneLine() > width }
        return row.staysUntilDismissed && width < Self.narrow
    }

    /// Edit mode's Media tab: a refusal's sentence has two lines of its own there.
    private static let narrow: CGFloat = 400

    /// How many lines the words have, and the height the row takes at a width.
    private func wordLines(width: CGFloat) -> Int { !row.isConversion && takesTwoLines(width: width) ? 2 : 1 }

    func height(width: CGFloat) -> CGFloat {
        takesTwoLines(width: width) ? CGFloat(16 * wordLines(width: width)) + Kit.Space.tight + Kit.Height.small : Self.height
    }

    override func layout() {
        super.layout()
        hold.frame = bounds
        let gap = Kit.controlGap, small = Kit.Height.small
        let twoLines = takesTwoLines(width: bounds.width), lines = wordLines(width: bounds.width)
        if label.maximumNumberOfLines != lines {
            label.maximumNumberOfLines = lines
            label.cell?.wraps = lines > 1
            label.cell?.truncatesLastVisibleLine = true
        }
        // The buttons at the end, in the first line or the second.
        let buttonY = twoLines ? bounds.height - small : (bounds.height - small) / 2
        var right = bounds.width
        let shown = [button, original].filter { !$0.isHidden }
        shown.forEach { $0.isCompact = false }
        if shown.map(\.fitting.width).reduce(gap * CGFloat(shown.count - 1), +) > bounds.width { shown.forEach { $0.isCompact = true } }
        for button in shown {
            let width = button.fitting.width
            button.frame = NSRect(x: right - width, y: buttonY, width: width, height: small)
            right -= width + gap
        }
        if twoLines {
            bar.frame = NSRect(x: 0, y: buttonY + (small - 4) / 2, width: max(0, min(Self.barWidth, right)), height: 4)
            placeWords(from: 0, to: bounds.width, y: 0, lines: lines)
        } else {
            bar.frame = NSRect(x: 0, y: (bounds.height - 4) / 2, width: Self.barWidth, height: 4)
            placeWords(from: leavesRoomForBar && bounds.width >= Self.narrow ? Self.barWidth + gap : 0, to: right, y: (bounds.height - 16) / 2, lines: 1)
        }
    }

    /// The words, then why in what is left: the words are cut short only once the reasons have no room at all.
    private func placeWords(from x: CGFloat, to end: CGFloat, y: CGFloat, lines: Int) {
        let room = max(0, end - x)
        // How far a conversion is matters more than what is left of it: the time goes first where they don't both fit.
        if row.isConversion {
            setWords(ImportWording.row(row))
            if Kit.width(of: label) > room { setWords(ImportWording.note(.converting(row: row.id, name: row.name, state: row.state))) }
        }
        let width = lines > 1 ? room : min(room, Kit.width(of: label))
        label.frame = NSRect(x: x, y: y, width: width, height: CGFloat(16 * lines))
        why.frame = NSRect(x: x + width + 4, y: y, width: max(0, room - width - 4), height: 16)
    }

    // MARK: A list of them

    /// The views for `rows` in their order, each kept while its row is there; ones whose row left are taken away.
    static func update(_ views: [ImportRowView], with rows: [ImportRow], in parent: NSView, model: ShowModel) -> [ImportRowView] {
        var kept = Dictionary(views.map { ($0.row.id, $0) }, uniquingKeysWith: { first, _ in first })
        let hasBar = rows.contains(where: \.isConversion)
        let shown = rows.map { row in
            let view = kept.removeValue(forKey: row.id) ?? ImportRowView(row, model: model)
            view.show(row)
            view.leavesRoomForBar = hasBar
            if view.superview !== parent { parent.addSubview(view) }
            return view
        }
        kept.values.forEach { $0.removeFromSuperview() }
        for (place, view) in shown.enumerated() where !views.indices.contains(place) || views[place] !== view { view.settle() }
        return shown
    }
}
