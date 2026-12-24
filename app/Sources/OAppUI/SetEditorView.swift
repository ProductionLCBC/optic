// OAppUI — Spec 13 §9, Edit Set…: an audio set's name, songs, crossfade, end, gain and drop channel.

import AppKit
import OApp
import OCore

/// Spec 13 §9, "Editing one" — "its songs, each with its place and length, dragged into order, taken out with −, added with
/// the + row, which opens the media chooser on audio, or by dropping files on the list". Drawn in
/// `docs/mockups/optimize-and-sets.mockup.html`.
///
/// The list keeps its height while the panel is open and scrolls, so nothing under it moves as songs come and go. With the
/// keyboard's focus ↑ and ↓ choose a song, ⌥↑ and ⌥↓ move it and Delete takes it out; VoiceOver has the same as actions.
@MainActor
final class SongListView: Surface, KeyList {
    static let rowHeight = Kit.Height.regular

    private(set) var rows: [SongRowView] = []
    let add = FlatButton("", style: .bare)
    private let scroll = NSScrollView()
    private let document = InspectorDocument()
    /// The chosen song, by its place.
    private(set) var selected: Int?
    /// Where a drag would put what it carries: before this row, or after the last.
    private var slot: Int? { didSet { if slot != oldValue { line.isHidden = slot == nil; placeLine() } } }
    private let line = Surface()
    private var pressed: (index: Int, y: CGFloat)?
    private var isMoving = false

    var onMove: ((_ from: Int, _ slot: Int) -> Void)?
    var onRemove: ((Int) -> Void)?
    var onAdd: (() -> Void)?
    var onReturn: (() -> Void)?
    var onEscape: (() -> Void)?
    /// Something from the pool or the Finder was let go on the list, before the row at the index.
    var onDrop: ((DragPayload, Int) -> Bool)?

    init() {
        super.init(frame: .zero)
        fill = Palette.well
        outline = Palette.hairline
        radius = Kit.Corner.regular
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = document
        line.fill = Palette.selection
        line.isHidden = true
        add.leading = true
        add.textSize = .secondary
        add.onPress = { [weak self] in self?.onAdd?() }
        document.addSubview(add)
        document.addSubview(line)
        addSubview(scroll)
        registerForDraggedTypes(Dragging.withFiles)
        setAccessibilityElement(true)
        setAccessibilityRole(.list)
        setAccessibilityLabel(Strings.text(.setSongs))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Shows the songs as the draft has them, and how many more are on their way in.
    func show(_ songs: [SetDraft.Row], arriving: Int) {
        while rows.count > songs.count { rows.removeLast().removeFromSuperview() }
        while rows.count < songs.count {
            let row = SongRowView()
            let index = rows.count
            row.remove.onPress = { [weak self] in self?.onRemove?(index) }
            row.onMove = { [weak self] up in self?.step(index, up: up) ?? false }
            rows.append(row)
            document.addSubview(row, positioned: .below, relativeTo: line)
        }
        if let chosen = selected, chosen >= songs.count { selected = songs.isEmpty ? nil : songs.count - 1 }
        for (index, song) in songs.enumerated() { rows[index].show(song, place: index + 1, isSelected: index == selected) }
        add.title = "+   " + (arriving > 0 ? Strings.counted(.setArriving, arriving) : Strings.text(.setAddSongs))
        add.setAccessibilityLabel(Strings.text(.setAddSongs))
        needsLayout = true
    }

    /// Moves a song one place, as ⌥↑, ⌥↓ and VoiceOver's actions do, and keeps it chosen.
    @discardableResult
    private func step(_ index: Int, up: Bool) -> Bool {
        let slot = up ? index - 1 : index + 2
        guard (0...rows.count).contains(slot) else { return false }
        selected = up ? index - 1 : index + 1
        onMove?(index, slot)
        return true
    }

    private func select(_ index: Int?) {
        selected = index
        for (place, row) in rows.enumerated() { row.isSelected = place == index }
        if let index, rows.indices.contains(index) { document.scrollToVisible(rows[index].frame) }
    }

    // MARK: The mouse

    /// The slot a height in the list falls at: before the row whose middle is under it.
    private func slot(at y: CGFloat) -> Int {
        max(0, min(rows.count, Int((y / Self.rowHeight).rounded())))
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        press(at: document.convert(event.locationInWindow, from: nil).y)
    }

    override func mouseDragged(with event: NSEvent) {
        drag(to: document.convert(event.locationInWindow, from: nil).y)
        document.autoscroll(with: event)
    }

    override func mouseUp(with event: NSEvent) { letGo() }

    /// A press on a row chooses it; a drag from it moves it, the line showing where to. The mouse and the tests drive these.
    func press(at y: CGFloat) {
        let index = Int(y / Self.rowHeight)
        pressed = rows.indices.contains(index) ? (index, y) : nil
        select(pressed?.index)
    }

    func drag(to y: CGFloat) {
        guard let pressed, isMoving || abs(y - pressed.y) > 3 else { return }
        isMoving = true
        let slot = slot(at: y)
        self.slot = slot == pressed.index || slot == pressed.index + 1 ? nil : slot
    }

    func letGo() {
        defer {
            pressed = nil
            isMoving = false
            slot = nil
        }
        guard isMoving, let pressed, let slot else { return }
        selected = slot > pressed.index ? slot - 1 : slot
        onMove?(pressed.index, slot)
    }

    // MARK: The keyboard

    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        Kit.showFocusRing(true, on: self, radius: Kit.Corner.regular)
        if selected == nil, !rows.isEmpty { select(0) }
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        Kit.showFocusRing(false, on: self, radius: Kit.Corner.regular)
        return super.resignFirstResponder()
    }

    override func keyDown(with event: NSEvent) {
        let option = event.modifierFlags.contains(.option)
        switch event.keyCode {
        case 126, 125:
            let up = event.keyCode == 126
            guard let selected else { return select(rows.isEmpty ? nil : 0) }
            if option { step(selected, up: up) } else { select(max(0, min(rows.count - 1, selected + (up ? -1 : 1)))) }
        case 51, 117:
            if let selected { onRemove?(selected) }
        case 36, 76:
            onReturn?()
        case 53:
            onEscape?()
        default:
            // Tab goes on to the next control.
            super.keyDown(with: event)
        }
    }

    // MARK: Drops, from the pool and the Finder

    /// What a drag held over the list would do; the line shows where.
    private func operation(_ info: NSDraggingInfo) -> NSDragOperation {
        switch Dragging.payload(from: info.draggingPasteboard) {
        case .files?, .media?: break
        default: return []
        }
        slot = slot(at: document.convert(info.draggingLocation, from: nil).y)
        return .copy
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { operation(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { operation(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) { slot = nil }
    override func draggingEnded(_ sender: NSDraggingInfo) { slot = nil }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let place = slot ?? rows.count
        slot = nil
        guard let payload = Dragging.payload(from: sender.draggingPasteboard) else { return false }
        return onDrop?(payload, place) ?? false
    }

    override func layout() {
        super.layout()
        scroll.frame = bounds.insetBy(dx: 1, dy: 1)
        let width = scroll.contentSize.width
        for (index, row) in rows.enumerated() {
            row.frame = NSRect(x: 0, y: CGFloat(index) * Self.rowHeight, width: width, height: Self.rowHeight)
        }
        add.frame = NSRect(x: 2, y: CGFloat(rows.count) * Self.rowHeight + 2, width: max(0, width - 4), height: Self.rowHeight - 4)
        document.frame = NSRect(x: 0, y: 0, width: width, height: max(scroll.contentSize.height, CGFloat(rows.count + 1) * Self.rowHeight))
        placeLine()
    }

    private func placeLine() {
        guard let slot else { return }
        line.frame = NSRect(x: 4, y: max(0, CGFloat(slot) * Self.rowHeight - 1), width: max(0, scroll.contentSize.width - 8), height: 2)
    }
}

/// One song of the list: the grip, its place, its name, "missing" where it is, its length, and −.
@MainActor
final class SongRowView: Surface {
    let grip = GripView()
    let place = Kit.label("", .secondary, color: Palette.dimText, digits: .tabular)
    let name = Kit.content(Kit.label("", .secondary))
    let length = Kit.label("", .secondary, color: Palette.dimText, digits: .tabular)
    let missing = TagView(Strings.text(.tagMissing), style: .dashedRed)
    let remove = FlatButton("−", style: .bare)
    var onMove: ((_ up: Bool) -> Bool)?
    var isSelected = false { didSet { fill = isSelected ? Palette.strong : nil } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        place.alignment = .right
        length.alignment = .right
        remove.textSize = .body
        for view in [grip, place, name, missing, length] as [NSView] {
            view.setAccessibilityElement(false)
            addSubview(view)
        }
        addSubview(remove)
        setAccessibilityElement(true)
        setAccessibilityRole(.row)
        setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: Strings.text(.setMoveUp)) { [weak self] in self?.onMove?(true) ?? false },
            NSAccessibilityCustomAction(name: Strings.text(.setMoveDown)) { [weak self] in self?.onMove?(false) ?? false },
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show(_ song: SetDraft.Row, place number: Int, isSelected: Bool) {
        place.stringValue = "\(number)"
        name.stringValue = song.name
        name.toolTip = song.name
        name.textColor = song.isMissing ? Palette.faintText : Palette.text
        length.stringValue = song.lengthMs.map { TimeText.clock(ms: $0) } ?? "–"
        missing.isHidden = !song.isMissing
        remove.setAccessibilityLabel(Strings.text(.setRemove, song.name))
        let spoken = Strings.text(.setSongSpoken, number, song.name, length.stringValue)
        setAccessibilityLabel(song.isMissing ? spoken + ", " + missing.text : spoken)
        self.isSelected = isSelected
        needsLayout = true
    }

    /// − takes its own press. Any other goes up to the list, which chooses the row and moves it.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit === remove ? hit : self
    }

    override func layout() {
        super.layout()
        let middle = (bounds.height - 16) / 2
        grip.frame = NSRect(x: 8, y: (bounds.height - 14) / 2, width: 14, height: 14)
        place.frame = NSRect(x: 26, y: middle, width: 24, height: 16)
        remove.frame = NSRect(x: bounds.width - 28, y: (bounds.height - Kit.Height.small) / 2, width: Kit.Height.small, height: Kit.Height.small)
        let lengthWidth = max(40, Kit.width(of: length))
        length.frame = NSRect(x: remove.frame.minX - 4 - lengthWidth, y: middle, width: lengthWidth, height: 16)
        let tag = missing.isHidden ? 0 : missing.fitting.width + 8
        let room = max(0, length.frame.minX - 8 - 58)
        let nameWidth = min(Kit.width(of: name), max(0, room - tag))
        name.frame = NSRect(x: 58, y: middle, width: nameWidth, height: 16)
        missing.frame = NSRect(x: name.frame.maxX + 8, y: (bounds.height - missing.fitting.height) / 2, width: missing.fitting.width, height: missing.fitting.height)
    }
}

/// The crossfade's row: its field in seconds, and a slider over the whole range, each following the other.
@MainActor
final class CrossfadeRow: NSView {
    let field = ShowField(kind: .edit)
    let unit = Kit.label(Strings.text(.setSeconds), .secondary, color: Palette.dimText)
    let slider = HeldSlider(value: 4, minValue: 0, maxValue: Double(AudioSet.crossfadeRange.upperBound) / 1000, target: nil, action: nil)
    var onReturn: (() -> Void)?
    /// The slider moved to a crossfade, in milliseconds.
    var onSlide: ((Int) -> Void)?
    private var targets: [ClosureTarget] = []

    init() {
        super.init(frame: .zero)
        Kit.dressField(field, digits: .tabular)
        field.alignment = .right
        slider.isContinuous = true
        slider.setAccessibilityLabel(Strings.text(.setCrossfade))
        unit.setAccessibilityElement(false)
        let returned = ClosureTarget { [weak self] in self?.onReturn?() }
        field.target = returned
        field.action = #selector(ClosureTarget.fire)
        let slid = ClosureTarget { [weak self] in
            guard let self else { return }
            // In tenths, as the field shows it.
            self.onSlide?(Int((self.slider.doubleValue * 10).rounded()) * 100)
        }
        slider.target = slid
        slider.action = #selector(ClosureTarget.fire)
        targets = [returned, slid]
        for view in [field, unit, slider] as [NSView] { addSubview(view) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    func show(ms: Int) {
        field.stringValue = FormNumber.text(Double(ms) / 1000)
        slider.doubleValue = Double(ms) / 1000
    }

    override func layout() {
        super.layout()
        field.frame = NSRect(x: 0, y: 0, width: 72, height: bounds.height)
        let unitWidth = Kit.width(of: unit)
        unit.frame = NSRect(x: 72 + Kit.controlGap, y: (bounds.height - 16) / 2, width: unitWidth, height: 16)
        let x = unit.frame.maxX + Kit.controlGap
        slider.frame = NSRect(x: x, y: (bounds.height - 20) / 2, width: max(0, bounds.width - x), height: 20)
    }
}

/// Spec 13 §9 — Edit Set…, a panel 480 points wide. It holds a draft; Save sends what changed as one group, and Cancel and
/// Escape send nothing. A click elsewhere in the window doesn't close it, as it does a smaller panel: songs are dragged onto
/// its list from the pool behind it, and an order just made isn't lost to a stray click (G-282).
@MainActor
final class SetEditor {
    static let width: CGFloat = 480
    let panel: PromptView
    let name: ShowField
    let songs = SongListView()
    let crossfade = CrossfadeRow()
    let ending = SegmentedView([Strings.text(.transportLoop), Strings.text(.transportHold), Strings.text(.transportClear)])
    let gain = UnitFieldRow(unit: Strings.text(.defaultsUnitDb))
    let channel: NSPopUpButton
    let length = Kit.label("", .secondary, color: Palette.dimText, digits: .tabular)
    private(set) var draft: SetDraft
    private let model: ShowModel
    private var ticket = 0
    /// The + row was pressed: the window opens the chooser over the panel.
    var onChoose: (() -> Void)?
    private static let endings: [EndBehavior] = [.loop, .hold, .clear]

    init(_ draft: SetDraft, model: ShowModel) {
        self.draft = draft
        self.model = model
        panel = PromptView(heading: draft.id == nil ? Strings.text(.setHeadingNew) : Strings.text(.setHeading, draft.name), width: Self.width)
        name = panel.text(Strings.text(.setName), draft.name)
        // Room for the songs and the + row, from 6 to 12 rows: the panel keeps its height while it is open.
        panel.addRow("", songs, height: CGFloat(min(12, max(6, draft.songs.count + 1))) * SongListView.rowHeight + 2)
        songs.setAccessibilityLabel(Strings.text(.setSongs))
        panel.addRow(Strings.text(.setCrossfade), crossfade)
        crossfade.field.setAccessibilityLabel(Strings.text(.setCrossfade))
        ending.fills = true
        panel.addRow(Strings.text(.transportAtEnd), ending)
        panel.addRow(Strings.text(.defaultsGain), gain)
        gain.field.setAccessibilityLabel(Strings.text(.defaultsGain))
        let channels = (model.store.catalog?.channels ?? []).sorted { $0.number < $1.number }
        channel = panel.popup(Strings.text(.setDropChannel), [Strings.text(.defaultsMachine)] + channels.map { Strings.text(.channelsRow, $0.number, $0.label) },
                              selected: (channels.firstIndex { $0.number == draft.channel }).map { $0 + 1 } ?? 0)
        panel.foot = length
        panel.holdsSpacingRule(labelWidth: MediaInspectorView.column(for: [
            Strings.text(.setName), Strings.text(.setCrossfade), Strings.text(.transportAtEnd), Strings.text(.defaultsGain), Strings.text(.setDropChannel)]) - 6)
        crossfade.show(ms: draft.crossfadeMs)
        ending.selected = Self.endings.firstIndex(of: draft.end)
        gain.field.stringValue = draft.gain.map { FormNumber.text($0) } ?? ""

        ticket = model.imports.openSongs { [weak self] id, name in
            guard let self else { return }
            self.add([id], name: name)
        }
        for field in [crossfade.field, gain.field] { field.onEscape = { [weak self] in self?.panel.onClose?() } }
        crossfade.onReturn = { [weak self] in self?.panel.commit() }
        gain.onReturn = { [weak self] in self?.panel.commit() }
        crossfade.onSlide = { [weak self] ms in
            self?.draft.crossfadeMs = ms
            self?.crossfade.field.stringValue = FormNumber.text(Double(ms) / 1000)
            self?.show()
        }
        ending.onSelect = { [weak self] index in
            self?.draft.end = Self.endings[index]
            self?.ending.selected = index
            self?.show()
        }
        songs.onAdd = { [weak self] in self?.onChoose?() }
        songs.onReturn = { [weak self] in self?.panel.commit() }
        songs.onEscape = { [weak self] in self?.panel.onClose?() }
        songs.onRemove = { [weak self] index in
            self?.draft.remove(at: index)
            self?.show()
        }
        songs.onMove = { [weak self] from, slot in
            self?.draft.move(from: from, toSlot: slot)
            self?.show()
        }
        songs.onDrop = { [weak self] payload, index in self?.take(payload, at: index) ?? false }
        panel.onSave = { [weak self] in self?.save() }
        show()
        panel.focus = draft.name.isEmpty ? name : songs
    }

    /// The panel closed, saved or not: a song still on its way in comes into the pool alone.
    func closed() { model.imports.closeSongs(ticket) }

    /// Shows what the draft holds and the set's length, and what the pool has learned since of its songs.
    func show() {
        songs.show(draft.rows(model.store.media), arriving: model.imports.songsComing(for: ticket))
        length.stringValue = draft.songs.isEmpty ? Strings.text(.setNoSongs)
            : (draft.lengthMs(model.store.media).map { Strings.text(.setLength, TimeText.clock(ms: $0)) } ?? "")
    }

    /// Adds songs at the end, or where they were dropped, each unless the set can't have it.
    func add(_ ids: [String], at index: Int? = nil, name: String? = nil) {
        var refused: CannotEdit?
        let taken = ids.filter { id in
            guard let cannot = model.cannotAdd(song: id, to: draft), cannot != .missing || name == nil else { return true }
            refused = cannot
            return false
        }
        draft.add(taken, at: index, name: name)
        show()
        if let refused { panel.show(problem: EditWording.reason(refused)) }
    }

    /// "or by dropping files on the list"; a song's tile from the pool too.
    @discardableResult
    func take(_ payload: DragPayload, at index: Int) -> Bool {
        switch payload {
        case .media(let id):
            guard let item = model.store.media.first(where: { $0.id == id }) else { return false }
            guard item.entry.kind == .audio else {
                panel.show(problem: Strings.text(.setOnlySound))
                return false
            }
            add([id], at: index)
            return true
        case .files(let paths):
            // A name that says something else isn't sent; one that says nothing is for the engine to open.
            let sound = paths.filter { model.imports.isFolder($0) || [nil, .audio].contains(FileKind.suggested(forPath: $0)) }
            if sound.count < paths.count { panel.show(problem: Strings.text(.setOnlySound)) }
            guard !sound.isEmpty else { return false }
            if let cannot = model.imports.importSongs(sound, for: ticket) { panel.show(problem: EditWording.reason(cannot)) }
            show()
            return true
        default:
            return false
        }
    }

    /// Takes what is typed in the fields into the draft, refused in place, and saves it.
    private func save() -> PromptView.PromptProblem? {
        draft.name = name.stringValue
        if let typed = FormNumber.value(crossfade.field.stringValue), typed.isFinite, abs(typed) < 1000 {
            draft.crossfadeMs = Int((typed * 1000).rounded())
        } else {
            return .invalid(Strings.text(.setBadCrossfade))
        }
        let level = gain.field.stringValue.trimmingCharacters(in: .whitespaces)
        if level.isEmpty {
            draft.gain = nil
        } else {
            guard let value = FormNumber.value(level) else { return .invalid(Strings.text(.setBadGain)) }
            draft.gain = value
        }
        let channels = (model.store.catalog?.channels ?? []).sorted { $0.number < $1.number }
        let chosen = channel.indexOfSelectedItem - 1
        draft.channel = channels.indices.contains(chosen) ? channels[chosen].number : nil
        switch draft.refusal {
        case .noName?: return .invalid(Strings.text(.setNeedsName))
        case .noSong?: return .invalid(Strings.text(.setNeedsSong))
        case .crossfade?: return .invalid(Strings.text(.setBadCrossfade))
        case .gain?: return .invalid(Strings.text(.setBadGain))
        case nil: break
        }
        return model.save(draft).map(PromptView.PromptProblem.cannot)
    }
}
