// OAppUI — Spec 10 §6, §7 and §10: what a cell says about a drop, the list of channels a drop on a cue opens, and the pool header's imports.

import AppKit
import OApp
import OCore

/// A list that has the keys while it is in a popover or a sheet: "a list
/// that has the focus in a sheet or popover, takes every key but ⇧⎋" (Spec
/// 10 §9, "When bindings fire", 3).
@MainActor
protocol KeyList: NSView {}

/// What a cue's cell or a strip's cell says about a drop: the words, and
/// Cancel while a file is on its way in (Spec 10 §6: "the cell shows the
/// import's progress ..., with Cancel").
///
/// Spec 13 §8 — a file that waits or is converted: "the cell says the same words with the same two buttons", Use the
/// Original and Cancel, and a strip's cell then ""Baptism.mov is ready" with Go Live, and Dismiss (choice OP-13)". Those
/// take two lines, the words over the buttons, with a bar between them on a cue's picture, as drawn in
/// `docs/mockups/optimize-and-sets.mockup.html`. On a strip's cell a conversion's words take one line, with Cancel: it goes on
/// for minutes, and what is live there keeps its Play, Stop and Clear (G-281).
@MainActor
final class DropNoteView: Surface {
    /// What it says: one line, with Cancel for an import under way; a conversion's two; or a file ready to go live.
    struct Words: Equatable {
        enum Kind: Equatable {
            /// `live` draws it in the live red (Spec 10 §7).
            case line(live: Bool)
            case conversion(progress: Double?, paused: Bool, offersOriginal: Bool, cannotOriginal: String?)
            case ready(channel: Int, away: String?)
        }

        var text: String
        /// The row of the pool's jobs that Cancel and Use the Original are for.
        var row: Int?
        /// The file's name, for VoiceOver.
        var name = ""
        /// The words without the file's name, for a place they don't fit even with it cut short.
        var short: String?
        /// How far it is alone, where those don't fit either.
        var share: String?
        var kind = Kind.line(live: false)

        /// Whether it takes two lines.
        var hasTwoLines: Bool {
            if case .line = kind { return false }
            return true
        }
    }

    let label = Kit.label("", .small, weight: .medium, digits: .tabular)
    let bar = ProgressBar(frame: .zero)
    let cancel = FlatButton(Strings.text(.cancel), style: .plain)
    let original = FlatButton(Strings.text(.importUseOriginal), style: .plain)
    let goLive = FlatButton(Strings.text(.dropGoLive), style: .strong)
    let dismiss = FlatButton(Strings.text(.importDismiss), style: .plain)
    private(set) var words: Words?
    var row: Int? { words?.row }
    var onCancel: ((Int) -> Void)?
    var onOriginal: ((Int) -> Void)?
    var onGoLive: ((Int) -> Void)?
    var onDismiss: ((Int) -> Void)?
    /// Whether it stands over a picture and hides it, as on a cue; on the strip it stands on the cell itself.
    let isOverPicture: Bool

    init(overPicture: Bool = true) {
        isOverPicture = overPicture
        super.init(frame: .zero)
        radius = 5
        fill = Palette.overlay
        label.textColor = Palette.text
        label.lineBreakMode = .byTruncatingTail
        bar.track = Palette.strongPressed
        bar.setAccessibilityElement(false)
        for button in [cancel, original, goLive, dismiss] {
            button.textSize = .small
            button.isOnRaised = true
        }
        cancel.onPress = { [weak self] in self?.pressed { $0.onCancel } }
        original.onPress = { [weak self] in self?.pressed { $0.onOriginal } }
        goLive.onPress = { [weak self] in self?.answered { $0.onGoLive } }
        dismiss.onPress = { [weak self] in self?.answered { $0.onDismiss } }
        for view in [label, bar, cancel, original, goLive, dismiss] as [NSView] { addSubview(view) }
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func pressed(_ action: (DropNoteView) -> ((Int) -> Void)?) {
        guard let row = words?.row else { return }
        action(self)?(row)
    }

    private func answered(_ action: (DropNoteView) -> ((Int) -> Void)?) {
        guard case .ready(let channel, _)? = words?.kind else { return }
        action(self)?(channel)
    }

    /// The buttons it shows now, in their order.
    private var shownButtons: [FlatButton] {
        guard let words else { return [] }
        switch words.kind {
        case .line: return words.row == nil ? [] : [cancel]
        case .conversion(_, _, let offers, _): return offers ? [original, cancel] : [cancel]
        case .ready: return [goLive, dismiss]
        }
    }

    /// Where its buttons stand in the cell it is on, with the room a hand misses them by.
    private var pressPlaces: [NSRect] {
        guard let superview else { return [] }
        return shownButtons.map(\.frame).filter { !$0.isEmpty }.map { superview.convert($0, from: self).insetBy(dx: -4, dy: -4) }
    }

    /// Changes what it shows through `change`. Where that changes its buttons, what is pressed where they were and where they
    /// are now is let go by for a double-click's time (`PressHold`).
    func change(under hold: PressHold, for seconds: TimeInterval, _ change: () -> Void) {
        let was = shownButtons.map(ObjectIdentifier.init), places = pressPlaces
        change()
        guard shownButtons.map(ObjectIdentifier.init) != was else { return }
        superview?.layoutSubtreeIfNeeded()
        hold.hold(places + pressPlaces, for: seconds)
    }

    /// Shows words, or nothing. What it shows already touches nothing (Spec 10 §18 as corrected 2026-12-05, Area 20).
    func show(_ new: Words?) {
        guard new != words else { return }
        let old = words
        words = new
        label.stringValue = new?.text ?? ""
        label.toolTip = new?.text
        // Whole to VoiceOver, wherever they are cut short to fit.
        label.setAccessibilityLabel(new?.text)
        isHidden = new == nil
        var live = false, ready = false
        if let new {
            switch new.kind {
            case .line(let isLive): live = isLive
            case .conversion(let progress, let paused, _, let cannot):
                bar.fraction = progress ?? 0
                bar.color = paused ? Palette.faintText : Palette.text
                original.isEnabled = cannot == nil
                original.reason = cannot
                original.setAccessibilityLabel(Strings.text(.importUseOriginalLabel, new.name))
            case .ready(let channel, let away):
                ready = true
                goLive.isEnabled = away == nil
                goLive.reason = away
                goLive.setAccessibilityLabel(Strings.text(.dropGoLiveLabel, new.name, channel))
                dismiss.setAccessibilityLabel(Strings.text(.importDismissLabel, new.name))
            }
            cancel.setAccessibilityLabel(Strings.text(.dropCancel, new.name))
        }
        let shown = shownButtons
        for button in [cancel, original, goLive, dismiss] { button.isHidden = !shown.contains { $0 === button } }
        bar.isHidden = !isOverPicture || !(new?.hasTwoLines ?? false) || ready
        let twoLines = new?.hasTwoLines ?? false
        fill = live ? Palette.live : (twoLines ? (isOverPicture ? Palette.panel : nil) : Palette.overlay)
        label.textColor = live ? Palette.onSolid : (ready ? Palette.browsingText : Palette.text)
        needsLayout = true
        // VoiceOver hears a cell's word when it appears or changes, not at every step of a progress.
        if let new, new.row == nil, new.text != old?.text {
            NSAccessibility.post(element: self, notification: .announcementRequested,
                                 userInfo: [.announcement: new.text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
    }

    /// Shows a line, or nothing: `row` offers Cancel for that import.
    func show(_ text: String?, row: Int? = nil, name: String = "", live: Bool = false) {
        show(text.map { Words(text: $0, row: row, name: name, kind: .line(live: live)) })
    }

    /// Shows what the model says of a drop here, `channel` being the strip cell's. A cue drawn without its picture, and a
    /// strip's cell, have one line for a conversion, with Cancel: Use the Original is in the pool's row (G-281).
    func show(_ note: DropNote?, channel: Int = 0, compact: Bool = false, model: ShowModel) {
        guard let note else { return show(nil as Words?) }
        let row = note.row.flatMap { id in model.imports.rows.first { $0.id == id } }
        var words = Words(text: ImportWording.note(note, compact: compact), row: note.row, name: row?.name ?? "",
                          short: ImportWording.note(note, compact: true), share: ImportWording.share(note))
        switch note {
        case .converting where compact || !isOverPicture: break
        case .converting(_, _, let state):
            var progress: Double?, isPaused = false
            if case .converting(let part, _, let paused) = state { (progress, isPaused) = (part, paused) }
            words.kind = .conversion(progress: progress, paused: isPaused, offersOriginal: row?.offersOriginal ?? false,
                                     cannotOriginal: row.flatMap { model.imports.cannotUseOriginal(row: $0) }.map(ImportWording.cannotUseOriginal))
        case .ready(let name):
            words.name = name
            words.kind = .ready(channel: channel, away: ShowWording.unavailable(model.store.cannotSend))
        default:
            break
        }
        show(words)
    }

    var text: String { isHidden ? "" : (words?.text ?? "") }

    /// The width its buttons take in the second line.
    var buttonsWidth: CGFloat {
        let buttons = shownButtons
        return buttons.map(\.fitting.width).reduce(0, +) + CGFloat(max(0, buttons.count - 1)) * Kit.Space.tight
    }

    override func layout() {
        super.layout()
        guard let words, words.hasTwoLines else {
            // Where the words and Cancel don't both fit, Cancel gives up the room beside its word first.
            cancel.isCompact = false
            if !cancel.isHidden, !fits(self.words?.text ?? "", bounds.width - 16 - cancel.fitting.width, lines: 1) { cancel.isCompact = true }
            let cancelWidth = cancel.isHidden ? 0 : cancel.fitting.width
            cancel.frame = NSRect(x: bounds.width - cancelWidth - 3, y: max(0, (bounds.height - 18) / 2), width: cancelWidth, height: 18)
            // 6 from the left, and 4 from Cancel or 6 from the right.
            let width = max(0, (cancelWidth > 0 ? cancel.frame.minX - 4 : bounds.width - 6) - 6)
            label.maximumNumberOfLines = 1
            label.cell?.wraps = false
            if let words = self.words {
                let shown = shortened(words, width, lines: 1)
                if label.stringValue != shown { label.stringValue = shown }
            }
            label.frame = NSRect(x: 6, y: max(0, (bounds.height - 14) / 2), width: width, height: 14)
            return
        }
        let pad: CGFloat = isOverPicture ? 8 : 0, tight = Kit.Space.tight
        let height = isOverPicture ? Kit.Height.pill : Kit.Height.small
        let wordsWidth = max(0, bounds.width - 2 * pad)
        let buttons = shownButtons
        buttons.forEach { $0.isCompact = false }
        // The buttons side by side, 4 from a picture's sides, with less room beside their words where they need it; one over
        // the other on a picture they still don't fit across.
        let room = bounds.width - (isOverPicture ? 2 * tight : 0)
        if buttonsWidth > room { buttons.forEach { $0.isCompact = true } }
        let stacks = isOverPicture && buttonsWidth > room && buttons.count > 1
        let buttonsHeight = stacks ? CGFloat(buttons.count) * (height + tight) - tight : height
        let barHeight: CGFloat = bar.isHidden ? 0 : 3
        let rest = (bar.isHidden ? 0 : barHeight + 6) + 6 + buttonsHeight
        // The words on one line, or on two where a picture has the height for them; a name too long for that is cut in its
        // middle, so how far the file is always shows.
        let lines = isOverPicture && !fits(words.text, wordsWidth, lines: 1) && bounds.height >= 28 + rest + 4 ? 2 : 1
        label.maximumNumberOfLines = lines
        label.cell?.wraps = lines > 1
        let shown = shortened(words, wordsWidth, lines: lines)
        if label.stringValue != shown { label.stringValue = shown }
        let wordsHeight = CGFloat(14 * lines)
        var y = isOverPicture ? max(2, floor((bounds.height - wordsHeight - rest) / 2)) : 3
        label.frame = NSRect(x: pad, y: y, width: wordsWidth, height: wordsHeight)
        y += wordsHeight + 6
        if !bar.isHidden {
            bar.frame = NSRect(x: pad, y: y, width: wordsWidth, height: barHeight)
            y += barHeight + 6
        }
        if !isOverPicture { y = bounds.height - height }
        // From the words' edge, or where that leaves too little, from the middle.
        var x = !isOverPicture ? 0 : (stacks || buttonsWidth <= wordsWidth ? pad : max(tight, floor((bounds.width - buttonsWidth) / 2)))
        for button in buttons {
            let width = button.fitting.width
            button.frame = NSRect(x: x, y: y, width: width, height: height)
            if stacks { y += height + tight } else { x += width + tight }
        }
    }

    private func fits(_ text: String, _ width: CGFloat, lines: Int) -> Bool {
        let bounds = NSRect(x: 0, y: 0, width: max(1, width), height: 1000)
        let measured = Kit.label(text, .small, weight: .medium, digits: .tabular)
        if lines == 1 { return Kit.width(of: measured) <= width }
        measured.maximumNumberOfLines = 0
        measured.cell?.wraps = true
        return (measured.cell?.cellSize(forBounds: bounds).height ?? 0) <= CGFloat(14 * lines + 2)
    }

    /// The words, the file's name in them cut in its middle until they fit: "Bapt….mov: converting… 42%".
    private func shortened(_ words: Words, _ width: CGFloat, lines: Int) -> String {
        guard !words.text.isEmpty, !fits(words.text, width, lines: lines) else { return words.text }
        let least = [words.short, words.share].compactMap { $0 }
        let shorter = least.first { fits($0, width, lines: lines) } ?? least.last ?? words.text
        guard !words.name.isEmpty, words.text.contains(words.name) else { return shorter }
        let name = Array(words.name)
        var kept = name.count - 2
        while kept > 6 {
            let head = (kept + 1) / 2, tail = kept / 2
            let text = words.text.replacingOccurrences(of: words.name, with: String(name.prefix(head)) + "…" + String(name.suffix(tail)))
            if fits(text, width, lines: lines) { return text }
            kept -= 2
        }
        return shorter
    }

    /// On the strip nothing but its buttons takes a press: the stacks' dots and Clear stay in reach beside them.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return isOverPicture || hit is FlatButton ? hit : nil
    }

    /// A press beside its buttons isn't one on the cell under it: a cue isn't fired by a finger that missed Cancel. The
    /// words above them let it through, so the cue can still be fired while its file is converted.
    override func mouseDown(with event: NSEvent) {
        let y = convert(event.locationInWindow, from: nil).y
        let band = shownButtons.map(\.frame.minY).min().map { $0 - 4 } ?? .infinity
        if y < band { super.mouseDown(with: event) }
    }
}

/// Spec 10 §10 — "A pool tile dropped on a cue (S7) opens a popover of
/// channels with the item's drop channel picked (§6). Return or a click
/// sends ...". The channels as a list: a click on one chooses it, the arrows
/// move the pick, Return chooses the picked one, Escape closes.
@MainActor
final class ChannelPickerView: Surface, KeyList {
    let heading = Kit.content(Kit.label("", .secondary, weight: .semibold))
    private(set) var rows: [FlatButton] = []
    private let channels: [Int]
    /// The channel Return would choose; nil until one is picked, when the drop channel is "Ask".
    private(set) var picked: Int?
    var onChoose: ((Int) -> Void)?
    var onClose: (() -> Void)?
    private let width: CGFloat = 280

    init(heading text: String, channels: [Channel], picked: Int?) {
        let sorted = channels.sorted { $0.number < $1.number }
        self.channels = sorted.map(\.number)
        self.picked = sorted.contains { $0.number == picked } ? picked : nil
        super.init(frame: .zero)
        fill = Palette.panel
        heading.stringValue = text
        heading.maximumNumberOfLines = 3
        heading.lineBreakMode = .byWordWrapping
        heading.cell?.wraps = true
        addSubview(heading)
        for channel in sorted {
            let number = channel.number
            let row = FlatButton(Strings.text(.channelsRow, number, channel.label), style: .bare) { [weak self] in self?.choose(number) }
            row.isOnRaised = true
            row.textSize = .secondary
            rows.append(row)
            addSubview(row)
        }
        mark()
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(text)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func mark() {
        for (row, channel) in zip(rows, channels) {
            row.isOn = channel == picked
            row.setAccessibilityValue(channel == picked ? "1" : "0")
        }
    }

    /// Sizes the panel to what it holds.
    func finish() {
        let inner = width - 28
        let headingHeight = ceil(heading.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: inner, height: 120)).height ?? 17)
        var y: CGFloat = 14
        heading.frame = NSRect(x: 14, y: y, width: inner, height: headingHeight)
        y += headingHeight + 8
        for row in rows {
            row.frame = NSRect(x: 10, y: y, width: width - 20, height: 26)
            y += 28
        }
        frame.size = NSSize(width: width, height: y + 10)
    }

    /// A click on a channel, or Return on the picked one.
    func choose(_ channel: Int) {
        guard channels.contains(channel) else { return }
        onChoose?(channel)
        onClose?()
    }

    /// The arrows move the pick, and stop at the ends.
    func move(_ delta: Int) {
        guard !channels.isEmpty else { return }
        let now = picked.flatMap { channels.firstIndex(of: $0) }
        let next = now.map { min(channels.count - 1, max(0, $0 + delta)) } ?? (delta > 0 ? 0 : channels.count - 1)
        picked = channels[next]
        mark()
    }

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 125: move(1)
        case 126: move(-1)
        case 36, 76:
            // "Return ... sends": the picked channel; with none picked, Return waits for a pick.
            if let picked { choose(picked) }
        case 53: onClose?()
        default: break
        }
    }

    /// The channels' titles, for a test.
    var titles: [String] { rows.map(\.title) }
}

/// A number field with its unit after it, 96 points wide as the media inspector's fields are (Spec 10 §6 as corrected
/// 2026-12-07, G-99: "gain in dB and the offset in ms after their fields"). Return in it saves the panel.
@MainActor
final class UnitFieldRow: Surface {
    let field = ShowField(kind: .edit)
    let unit: NSTextField
    var onReturn: (() -> Void)?
    private var returned: ClosureTarget?

    init(unit text: String) {
        unit = Kit.label(text, .secondary, color: Palette.dimText)
        super.init(frame: .zero)
        Kit.dressField(field, digits: .tabular)
        field.alignment = .right
        let returned = ClosureTarget { [weak self] in self?.onReturn?() }
        field.target = returned
        field.action = #selector(ClosureTarget.fire)
        self.returned = returned
        unit.setAccessibilityElement(false)
        addSubview(field)
        addSubview(unit)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        field.frame = NSRect(x: 0, y: 0, width: MediaInspectorView.fieldWidth, height: bounds.height)
        unit.frame = NSRect(x: MediaInspectorView.fieldWidth + Kit.controlGap, y: (bounds.height - 16) / 2, width: max(0, bounds.width - MediaInspectorView.fieldWidth - Kit.controlGap), height: 16)
    }
}

extension PromptView {
    /// A checkbox row.
    @discardableResult
    func checkbox(_ label: String, _ isOn: Bool) -> NSButton {
        let box = KitToggle(Strings.text(.defaultsOn))
        box.state = isOn ? .on : .off
        addRow(label, box)
        return box
    }

    /// A row that chooses one of a few things.
    @discardableResult
    func popup(_ label: String, _ titles: [String], selected: Int) -> NSPopUpButton {
        let popup = PickerPopUp()
        popup.addItems(withTitles: titles)
        popup.selectItem(at: min(max(0, selected), max(0, titles.count - 1)))
        addRow(label, popup)
        return popup
    }
}

/// The fields of the Defaults… panel, for a test to set.
@MainActor
struct DefaultsPanel {
    let panel: PromptView
    /// Spec 10 §6 as corrected 2026-12-07 (Area 26) — "the media inspector (Spec 11 §4) for the item's own in-point,
    /// out-point and loop".
    let inspector: MediaInspectorView
    var trimIn: ShowField { inspector.inField }
    var trimOut: ShowField { inspector.outField }
    /// Spec 11 §4 as corrected 2026-12-08 (Area 27) — "In Defaults…, Loop, Hold and Clear".
    var endAction: NSPopUpButton { inspector.endAction }
    let gain: ShowField
    let grade: NSPopUpButton
    let syncOffset: ShowField
    let channel: NSPopUpButton
}

extension Prompts {
    private nonisolated static func plain(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(value)
    }

    /// A number as it was typed, with the Mac's decimal mark or a point; nil for anything else.
    private nonisolated static func number(_ text: String) -> Double? {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        return formatter.number(from: text)?.doubleValue ?? Double(text)
    }

    /// A number field with its unit after it, for a row of Defaults… (G-99: "the units after the fields").
    private static func unitField(_ panel: PromptView, _ label: String, _ value: String, unit: String) -> ShowField {
        let row = UnitFieldRow(unit: unit)
        row.field.stringValue = value
        row.field.setAccessibilityLabel(label)
        row.onReturn = { [weak panel] in panel?.commit() }
        row.field.onEscape = { [weak panel] in panel?.onClose?() }
        panel.addRow(label, row)
        return row.field
    }

    /// Spec 10 §6 as corrected 2026-12-07 (Area 26) — "Defaults… (... a popover, 504 points wide, holding the media
    /// inspector (Spec 11 §4) for the item's own in-point, out-point and loop, then its gain, grade, sync offset and
    /// default channel, each on a row with its words at the left, gain in dB and the offset in ms after their fields;
    /// Save sends what changed as one group of `edit media sha256:… defaults.FIELD` edits, Spec 8 §5, `trimOutMs` before
    /// `trimInMs` whenever the new in-point is at or past the old out-point ...; Cancel and Escape send nothing)". An
    /// empty field is no default.
    static func mediaDefaults(_ item: MediaItem, model: ShowModel, machineRoot: URL?) -> DefaultsPanel {
        let defaults = item.entry.defaults
        let panel = PromptView(heading: Strings.text(.defaultsHeading, MediaPool.name(of: item.entry)), width: MediaInspectorView.width + 2 * Kit.inset)
        panel.holdsSpacingRule(labelWidth: MediaInspectorView.labelWidth - 6)
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let session = InOutSession(inspector: InOutInspector(defaults: item.entry, transitions: model.store.catalog?.transitions ?? []), model: model,
                                   pixels: Int(MediaInspectorView.width * scale))
        let inspector = MediaInspectorView(session: session, model: model, machineRoot: machineRoot)
        panel.addRow("", inspector, height: MediaInspectorView.height)
        panel.lastRowGives(atMost: MediaInspectorView.pictureGives) { [weak inspector] in inspector?.pictureHeight = MediaInspectorView.pictureHeight - $0 }
        inspector.onSave = { [weak panel] in panel?.commit() }
        inspector.onCancel = { [weak panel] in panel?.onClose?() }
        if session.inspector.isTimed { panel.focus = inspector.scrubber }
        session.start()
        let gain = unitField(panel, Strings.text(.defaultsGain), defaults.gain.map(plain) ?? "", unit: Strings.text(.defaultsUnitDb))
        let grades = (model.store.catalog?.grades ?? []).sorted { $0.number < $1.number }
        let grade = panel.popup(Strings.text(.defaultsGrade), [Strings.text(.promptNone)] + grades.map { Strings.text(.channelsRow, $0.number, $0.label) },
                                selected: (grades.firstIndex { $0.number == defaults.grade }).map { $0 + 1 } ?? 0)
        let sync = unitField(panel, Strings.text(.defaultsSyncOffset), defaults.syncOffsetMs.map(String.init) ?? "", unit: Strings.text(.defaultsUnitMs))
        let channels = (model.store.catalog?.channels ?? []).sorted { $0.number < $1.number }
        let channel = panel.popup(Strings.text(.defaultsChannel), [Strings.text(.defaultsMachine)] + channels.map { Strings.text(.channelsRow, $0.number, $0.label) },
                                  selected: (channels.firstIndex { $0.number == defaults.defaultChannel }).map { $0 + 1 } ?? 0)
        let id = item.id
        panel.onSave = { [weak model, weak inspector, weak gain, weak grade, weak sync, weak channel] in
            guard let model, let inspector else { return nil }
            // What is typed in In or Out and not yet applied is applied first, refused in place as Return would be.
            for (field, point) in [(inspector.inField, InOutInspector.Point.in), (inspector.outField, .out)]
            where field.stringValue != (point == .in ? session.inspector.inMs : session.inspector.outMs).map({ TrimClock.text(ms: $0) }) ?? "" {
                if let refused = session.change({ $0.type(point, field.stringValue) }) {
                    return .invalid(MediaInspectorView.words(refused))
                }
            }
            // The clear's length and Starts, typed and not yet applied (Area 27).
            if let refused = inspector.applyTypedClear() { return .invalid(MediaInspectorView.words(refused)) }
            // The Timecode rows' fields, the same (Spec 12 §7).
            if let refused = inspector.applyTypedTimecode() { return .invalid(MediaInspectorView.words(refused)) }
            // The Thumbnail field's time, typed and not yet applied (G-108).
            if inspector.thumbnailField.stringValue != (session.inspector.thumbnailMs.map { TrimClock.text(ms: $0) } ?? ""),
               let refused = session.change({ $0.type(thumbnail: inspector.thumbnailField.stringValue) }) {
                return .invalid(MediaInspectorView.words(refused))
            }
            if let refused = session.inspector.saveRefusal { return .invalid(MediaInspectorView.words(refused)) }
            var new = session.inspector.defaults(from: defaults)
            let bad = PromptView.PromptProblem.invalid(Strings.text(.defaultsBad))
            let typed: (ShowField?) -> String = { field in (field?.stringValue ?? "").trimmingCharacters(in: .whitespaces) }
            let gainText = typed(gain)
            if gainText.isEmpty {
                new.gain = nil
            } else {
                guard let value = number(gainText) else { return bad }
                new.gain = value
            }
            let syncText = typed(sync)
            if syncText.isEmpty {
                new.syncOffsetMs = nil
            } else {
                guard let value = number(syncText), value == value.rounded() else { return bad }
                new.syncOffsetMs = Int(value)
            }
            let gradeIndex = grade?.indexOfSelectedItem ?? 0
            new.grade = gradeIndex > 0 && gradeIndex <= grades.count ? grades[gradeIndex - 1].number : nil
            let channelIndex = channel?.indexOfSelectedItem ?? 0
            new.defaultChannel = channelIndex > 0 && channelIndex <= channels.count ? channels[channelIndex - 1].number : nil
            return model.setDefaults(new, of: id).map(PromptView.PromptProblem.cannot)
        }
        // One label column for the inspector's rows and the panel's, wide enough for the longest words.
        let column = MediaInspectorView.column(for: [Strings.text(.defaultsGain), Strings.text(.defaultsGrade), Strings.text(.defaultsSyncOffset),
                                                     Strings.text(.defaultsChannel)])
        inspector.labelColumn = column
        panel.holdsSpacingRule(labelWidth: column - 6)
        panel.finish()
        return DefaultsPanel(panel: panel, inspector: inspector, gain: gain, grade: grade, syncOffset: sync, channel: channel)
    }
}
