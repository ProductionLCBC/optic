// OAppUI — Spec 10 §7, the Transport tab, as rewritten 2026-11-30 and drawn on Spec 10 §4's reference (Area 22): the
// scrubber with its seek head (Kit/Scrubber.swift), the button row, the end behavior; made once and updated in place.

import AppKit
import OApp
import OCore

/// Spec 10 §7 as corrected 2026-11-30 — the Transport tab. "One channel with timed media shows, top to bottom: its
/// number, label and what is on it; the scrubber ..., the time played at its left and the time left at its right; the
/// buttons in one row, Start, Back 10, Play or Pause, larger, in the middle, Ahead 10 and Stop; then its end behavior
/// as Loop, Hold and Clear ... Several channels show Start, Play, Pause and Stop for all of them, as one group.
/// Anything else shows "No transport". The tab's controls are made once and updated in place". As corrected 2026-12-05
/// (Area 22): the scrubber "drawn as §4's scrubber"; Play or Pause "§4's large strong button"; "its end behavior as a
/// segmented control of Loop, Hold and Clear ..., the one in force chosen". And 2026-12-06, on Adam's word ("the
/// transport looks way to different when its in multi channel vs single"): "In every state the tab keeps the same rows
/// at the same places, 12 apart: the title, the scrubber with its times, the buttons, the end behavior with its words at
/// the left edge and its segmented control to the far edge. With several channels the scrubber and the end behavior show
/// disabled ...; with nothing to play, all of it shows disabled under 'No transport'". And Spec 10 §4's Large row: "every
/// button of the Transport tab's row: its secondary buttons square, Play and Pause the widest".
@MainActor
final class TransportView: Surface {
    private let model: ShowModel
    let header = Kit.content(Kit.label("", .body, weight: .semibold))
    let scrubber = ScrubberView()
    let elapsed = Kit.label("", .secondary, color: Palette.dimText, digits: .tabular)
    let remaining = Kit.label("", .secondary, color: Palette.dimText, digits: .tabular)
    /// Spec 13 §9 — "at the right of its title, "Ocean · 3 of 12 · −1:52", ... so the tab keeps its height".
    let song = Kit.label("", .secondary, color: Palette.dimText, digits: .tabular)
    /// Spec 13 §9 — "in the row of buttons Previous Song in place of Start, and Next Song after Ahead".
    let previousSong = FlatButton(Strings.text(.transportPreviousSong))
    let nextSong = FlatButton(Strings.text(.transportNextSong))
    let start = FlatButton(Strings.text(.transportStart))
    let back = FlatButton(Strings.counted(.transportBack, SeekStep.standard / 1000))
    let playPause = FlatButton(Strings.text(.transportPlay), style: .strong)
    let ahead = FlatButton(Strings.counted(.transportAhead, SeekStep.standard / 1000))
    let stop = FlatButton(Strings.text(.transportStop))
    let atEnd = Kit.label(Strings.text(.transportAtEnd), .secondary, color: Palette.dimText)
    /// The end behavior: §4's segmented control of Loop, Hold and Clear.
    let ending = SegmentedView([Strings.text(.transportLoop), Strings.text(.transportHold), Strings.text(.transportClear)])
    var loop: FlatButton { ending.segments[0] }
    var hold: FlatButton { ending.segments[1] }
    var clear: FlatButton { ending.segments[2] }
    /// Spec 10 §7 as corrected 2026-12-08 (Area 27) — "The clear's line ...: under the segmented control, a row with no
    /// label, a button drawn as a pop-up across the tab".
    let clearLine = FlatButton("–")
    /// The window, which hangs the clear's form from the line.
    weak var host: ShowWindowView?
    /// The line as the model says now.
    private(set) var line = ClearLine.none
    /// Several channels: Play and Pause apart, the large strong buttons.
    let play = FlatButton(Strings.text(.transportPlay), style: .strong)
    let pause = FlatButton(Strings.text(.transportPause), style: .strong)
    let none = Kit.label(Strings.text(.transportNone), .body, color: Palette.dimText)
    /// Spec 12 §7 — what a file that follows timecode is doing, in the strip's words, at the title's right; and for one that
    /// runs on for a set time "Keep Playing there, words at the title's right beside its state, which sends `play`".
    let timecodeState = Kit.label("", .secondary, color: Palette.dimText, digits: .tabular)
    let keepPlaying = FlatButton(Strings.text(.inspectorStopPlay), style: .bare)
    /// Whether the middle button pauses: Play stands for a file timecode holds or the operator let go, playing or not.
    private var pauses = false

    /// The rows, top to bottom, at their places in every state (Spec 10 §7 as corrected 2026-12-06): 12, the title 20,
    /// 12, the scrubber's row 28, 12, the buttons 40, 12, the end behavior 28, 12, the clear's line 28 (Area 27), 12.
    static let titleY = Kit.inset
    static let scrubberY = titleY + 20 + Kit.rowGap
    static let buttonsY = scrubberY + Kit.Height.regular + Kit.rowGap
    static let endY = buttonsY + Kit.Height.large + Kit.rowGap
    static let clearY = endY + Kit.Height.regular + Kit.rowGap
    /// The tab's height, where the tabbed panel's height starts.
    static let oneChannelHeight: CGFloat = clearY + Kit.Height.regular + Kit.inset
    /// The time labels' width, either side of the scrubber.
    static let timeWidth: CGFloat = 52
    /// Play and Pause, the widest of the row.
    static let primaryWidth: CGFloat = 56
    /// What a time reads with no one position to show: disabled words.
    static let noTime = "–:––"

    /// What the tab shows now.
    private(set) var panel = TransportPanel.none
    /// What the one channel holds, while that is an audio set.
    private var playingSet: ChannelContent?

    init(model: ShowModel) {
        self.model = model
        super.init(frame: .zero)
        // It draws nothing but its surface: in the running app its layer draws that (Area 22, the dividers).
        drawnByLayer = true
        none.alignment = .center
        remaining.alignment = .right
        for (button, symbol) in [(start, "backward.end.fill"), (previousSong, "backward.end.fill"), (nextSong, "forward.end.fill"), (back, "gobackward.10"), (playPause, "play.fill"), (ahead, "goforward.10"),
                                 (stop, "stop.fill"), (play, "play.fill"), (pause, "pause.fill")] {
            button.symbol = symbol
        }
        for button in [start, previousSong, back, ahead, nextSong, stop] { button.symbolSize = AppFonts.Size.body.points }
        for button in [playPause, play, pause] { button.symbolSize = AppFonts.Size.title.points }
        ending.setAccessibilityLabel(Strings.text(.transportAtEnd))
        // Its three segments share the row's width, as the tab bar's do.
        ending.fills = true
        start.onPress = { [weak self] in self?.send { panel in
            switch panel {
            case .one(let channel, _, _, _, _): return Actions.seek(channel: channel, to: 0)
            case .several(let channels): return Actions.seek(to: 0, channels: channels)
            case .none: return nil
            }
        } }
        for (button, direction) in [(previousSong, TrackDirection.back), (nextSong, .skip)] {
            button.onPress = { [weak self] in self?.send { panel in
                guard case .one(let channel, _, _, _, _) = panel else { return nil }
                return Actions.song(direction, channel: channel)
            } }
        }
        song.alignment = .right
        // Spec 10 §7 as corrected 2026-12-07 (G-87, G-88) — "Back and Ahead step by the station's seek step"; "A
        // secondary click on either ... opens a menu of the five ..., the one in force checked, and presses nothing".
        back.onPress = { [weak self] in self?.jump(forward: false) }
        ahead.onPress = { [weak self] in self?.jump(forward: true) }
        for button in [back, ahead] {
            button.menuProvider = { [weak self] in self?.stepMenu() }
        }
        playPause.onPress = { [weak self] in self?.send { panel in
            guard let self, case .one(let channel, _, _, _, _) = panel else { return nil }
            return Actions.transport(self.pauses ? .pause : .play, channels: [channel])
        } }
        keepPlaying.onPress = { [weak self] in self?.send { Actions.transport(.play, channels: $0.channels) } }
        stop.onPress = { [weak self] in self?.send { Actions.transport(.stop, channels: $0.channels) } }
        play.onPress = { [weak self] in self?.send { Actions.transport(.play, channels: $0.channels) } }
        pause.onPress = { [weak self] in self?.send { Actions.transport(.pause, channels: $0.channels) } }
        ending.onSelect = { [weak self] index in
            let behavior = [EndBehavior.loop, .hold, .clear][index]
            guard let self else { return }
            self.send { panel in
                guard case .one(let channel, _, _, _, _) = panel else { return nil }
                // Spec 10 §7 as corrected 2026-12-08 — Clear "with the clear's settings as the `channels` topic reports them".
                return Actions.end(behavior, channel: channel, keeping: self.model.store.channels[channel]?.content)
            }
        }
        clearLine.leading = true
        clearLine.drawsChevron = true
        clearLine.setAccessibilityLabel(Strings.text(.transportClearLineLabel, line.words))
        clearLine.onPress = { [weak self] in self?.openClearForm() }
        scrubber.onSeek = { [weak self] ms in self?.send { panel in
            guard case .one(let channel, _, _, _, _) = panel else { return nil }
            return Actions.seek(channel: channel, to: ms)
        } }
        scrubber.onHold = { [weak self] _ in self?.showTimes() }
        for view in everyView { addSubview(view) }
        timecodeState.alignment = .right
        timecodeState.isHidden = true
        keepPlaying.isHidden = true
        addSubview(timecodeState, positioned: .above, relativeTo: header)
        addSubview(keepPlaying, positioned: .above, relativeTo: timecodeState)
    }

    /// The form the line opens: the inspector's Clear with and Starts rows, then Cancel and Set (Spec 10 §7 as
    /// corrected 2026-12-08). Returns it, for a test to drive, or nil when the line takes no press.
    @discardableResult
    func openClearForm() -> ClearFormPanel? {
        guard line.isEnabled, case .one(let channel, _, _, _, _) = panel, let content = model.store.channels[channel]?.content else { return nil }
        let made = ClearFormPanel.make(form: ClearForm(channel: channel, content: content, transitions: model.store.catalog?.transitions ?? []),
                                       heading: Strings.text(.transportClearForm, channelWords(channel)), model: model)
        host?.present(made.panel, at: clearLine)
        return made
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Every view of the tab, in VoiceOver's order.
    private var everyView: [NSView] {
        [header, song, scrubber, elapsed, remaining, start, previousSong, back, playPause, ahead, nextSong, stop, atEnd, ending, clearLine, play, pause, none]
    }

    /// The row's buttons in each state, in order: one channel's five, an audio set's six (Spec 13 §9), or the group's four
    /// (Spec 10 §7).
    private func rowButtons(_ panel: TransportPanel) -> [FlatButton] {
        if case .several = panel { return [start, play, pause, stop] }
        if case .one = panel, playingSet != nil { return [previousSong, back, playPause, ahead, nextSong, stop] }
        return [start, back, playPause, ahead, stop]
    }

    /// The buttons shown now, in the row's order, then the end behavior's and the clear's line, for the tab's `controls`.
    var shownControls: [FlatButton] { rowButtons(panel) + ending.segments + [clearLine] + (keepPlaying.isHidden ? [] : [keepPlaying]) }

    /// The labels shown now, for the tab's `labels`.
    var shownLabels: [NSTextField] {
        [header, elapsed, remaining, atEnd] + (playingSet == nil ? [] : [song]) + (timecodeState.isHidden ? [] : [timecodeState])
    }

    private func send(_ sending: (TransportPanel) -> Sending?) {
        if let made = sending(panel) { model.send(made) }
    }

    /// "A press steps from the position the tab shows at that moment": the model's now, not the last drawn.
    private func jump(forward: Bool) {
        let step = model.settings.seekStepMs
        guard case .one(let channel, let position, let duration, _, _) = model.transport else { return }
        model.send(Actions.seek(channel: channel, to: TransportPanel.jump(from: position, by: forward ? step : -step, durationMs: duration)))
    }

    /// Spec 10 §7 as corrected 2026-12-07 (G-91) — the menu of the five, "5 Seconds" to "60 Seconds", the one in force
    /// checked; choosing one sets the station's step.
    private func stepMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for step in SeekStep.choices {
            let item = ClosureMenuItem(title: Strings.counted(.transportStep, step / 1000)) { [weak self] in self?.model.setSeekStep(step) }
            item.state = step == model.settings.seekStepMs ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    /// Back and Ahead as the step in force draws them: "the system's numbered seek symbol (`gobackward.30`,
    /// `goforward.30`), and its tooltip and VoiceOver say it". Set in place, so a press held on either is kept.
    func showStep() {
        let seconds = model.settings.seekStepMs / 1000
        let backTitle = Strings.counted(.transportBack, seconds), aheadTitle = Strings.counted(.transportAhead, seconds)
        if back.title != backTitle { back.title = backTitle }
        if ahead.title != aheadTitle { ahead.title = aheadTitle }
        if back.symbol != "gobackward.\(seconds)" { back.symbol = "gobackward.\(seconds)" }
        if ahead.symbol != "goforward.\(seconds)" { ahead.symbol = "goforward.\(seconds)" }
    }

    /// Takes what the model says now, into the controls that are there.
    func update() {
        let next = model.transport
        let wasSet = playingSet != nil
        playingSet = nil
        if case .one(let channel, _, _, _, _) = next, let content = model.store.channels[channel]?.content, content.song != nil { playingSet = content }
        var kindChanged: Bool
        switch (panel, next) {
        case (.none, .none), (.one, .one), (.several, .several): kindChanged = false
        default: kindChanged = true
        }
        kindChanged = kindChanged || wasSet != (playingSet != nil)
        panel = next
        showStep()
        let away = model.store.cannotSend
        // What each control does in this state: one channel's every control; several channels' four buttons, the
        // scrubber and the end behavior disabled (no one position, no one end behavior); nothing to play, all disabled.
        let canSend = away == nil
        let isOne: Bool, isSeveral: Bool
        switch next {
        case .one: (isOne, isSeveral) = (true, false)
        case .several: (isOne, isSeveral) = (false, true)
        case .none: (isOne, isSeveral) = (false, false)
        }
        let channel: Int? = { if case .one(let number, _, _, _, _) = next { return number }; return nil }()
        // Spec 12 §7 — "the scrubber, Start, Back and Ahead are disabled while a file is waiting or following, and work in
        // every other state"; and a file that follows doesn't loop.
        let code = channel.flatMap { model.fileTimecode(channel: $0) }
        let isPlaced = code?.isPlacedByTimecode ?? false
        let placed = isPlaced ? Strings.text(.transportPlacedByTimecode) : nil
        for button in [start, previousSong, back, playPause, ahead, nextSong, stop, play, pause] {
            let moves = button === start || button === back || button === ahead
            let enabled = canSend && (isOne || (isSeveral && rowButtons(next).contains { $0 === button })) && !(moves && isPlaced)
            if button.isEnabled != enabled { button.isEnabled = enabled }
            button.reason = ShowWording.unavailable(away) ?? (moves ? placed : nil)
        }
        for segment in ending.segments {
            let loops = segment === loop && code != nil
            let enabled = canSend && isOne && !loops
            if segment.isEnabled != enabled { segment.isEnabled = enabled }
            segment.reason = ShowWording.unavailable(away) ?? (loops ? Strings.text(.inspectorFollowsTimecode) : nil)
        }
        let scrubs = canSend && isOne && !isPlaced
        if scrubber.isEnabled != scrubs { scrubber.isEnabled = scrubs }
        scrubber.toolTip = placed
        show(code, canSend: canSend, away: away)
        // The clear's line (Area 27): what the channel keeps, enabled only with Clear in force; "–" otherwise.
        line = ClearLine.make(panel: next, content: channel.flatMap { model.store.channels[$0]?.content },
                              transitions: model.store.catalog?.transitions ?? [])
        fitClearLine()
        let lineEnabled = canSend && line.isEnabled
        if clearLine.isEnabled != lineEnabled { clearLine.isEnabled = lineEnabled }
        clearLine.reason = ShowWording.unavailable(away) ?? line.reason
        scrubber.rampStartMs = line.rampStartMs
        scrubber.songStarts = playingSet?.songStarts ?? []
        // Each view's visibility changes only when what the tab shows does: hiding a view takes the keyboard's focus
        // from it, and the window's clock updates the tab four times a second (Area 22: the focus was lost each time).
        let shown: [NSView] = [header, scrubber, elapsed, remaining, atEnd, ending, clearLine] + rowButtons(next) + (playingSet == nil ? [] : [song])
        for view in everyView {
            let hidden = !shown.contains { $0 === view }
            if view.isHidden != hidden { view.isHidden = hidden }
        }
        let wordsColor = isOne || isSeveral ? Palette.text : Palette.dimText
        if header.textColor != wordsColor { header.textColor = wordsColor }
        let timesColor = isOne ? Palette.dimText : Palette.faintText
        for label in [elapsed, remaining] where label.textColor != timesColor { label.textColor = timesColor }
        switch next {
        case .none:
            set(header, Strings.text(.transportNone))
            scrubber.set(positionMs: 0, durationMs: 0)
            if ending.selected != nil { ending.selected = nil }
        case .one(let channel, let position, let duration, let playing, let end):
            set(header, headerText(channel: channel))
            // The times' room follows the media; several channels and nothing to play keep the last, so the rows stand
            // still across the states.
            measureTimes(durationMs: duration)
            scrubber.set(positionMs: position, durationMs: duration)
            pauses = playing && code?.takesPlay != true
            let title = Strings.text(pauses ? .transportPause : .transportPlay)
            if playPause.title != title { playPause.title = title }
            let symbol = pauses ? "pause.fill" : "play.fill"
            if playPause.symbol != symbol { playPause.symbol = symbol }
            let chosen = ["loop", "hold", "clear"].firstIndex(of: end)
            if ending.selected != chosen { ending.selected = chosen }
        case .several(let channels):
            set(header, Strings.counted(.transportChannels, channels.count))
            scrubber.set(positionMs: 0, durationMs: 0)
            if ending.selected != nil { ending.selected = nil }
        }
        showTimes()
        if kindChanged { needsLayout = true }
    }

    /// Spec 12 §7 — the file's state beside the title, and Keep Playing while it runs on for a set time.
    private func show(_ code: FileTimecode?, canSend: Bool, away: Unavailable?) {
        let words = code.map { TimecodeWording.state($0.state, leftMs: $0.leftMs) } ?? ""
        let limited = code?.state == .runningOn && code?.leftMs != nil
        if timecodeState.stringValue != words {
            // Only a change of width moves the title's end: the time left counts down in tabular digits.
            if timecodeState.stringValue.count != words.count || limited == keepPlaying.isHidden { needsLayout = true }
            timecodeState.stringValue = words
        }
        let color = StripCellView.remainingColor(code.map { .timecode($0.state, leftMs: $0.leftMs) })
        if timecodeState.textColor != color { timecodeState.textColor = color }
        if timecodeState.isHidden != (code == nil) {
            timecodeState.isHidden = code == nil
            needsLayout = true
        }
        if keepPlaying.isHidden == limited {
            keepPlaying.isHidden = !limited
            needsLayout = true
        }
        if keepPlaying.isEnabled != canSend { keepPlaying.isEnabled = canSend }
        keepPlaying.reason = ShowWording.unavailable(away)
    }

    /// The seek head and the times, from the model's position now: on the display's refresh while one channel's media
    /// plays (its controls are left alone; `update` sets them).
    func stepHead() {
        guard !isHidden, window != nil, case .one(let channel, _, _, true, _) = panel,
              case .one(channel, let position, let duration, _, _) = model.transport else { return }
        scrubber.set(positionMs: position, durationMs: duration)
        showTimes()
    }

    /// The time played and the time left: under a held head, its time. A label is written only when its words change,
    /// so the times draw once a second, not at every frame of the display (Area 22).
    private func showTimes() {
        guard case .one(_, _, let duration, _, _) = panel else {
            set(elapsed, Self.noTime)
            set(remaining, Self.noTime)
            showSong()
            return
        }
        let shown = scrubber.shownMs
        set(elapsed, TimeText.clock(ms: shown))
        set(remaining, Strings.text(.transportRemaining, TimeText.clock(ms: max(0, duration - shown), roundUp: true)))
        showSong()
    }

    /// The song's line, its time left counted as the position is; placed again when its words change their width.
    private func showSong() {
        guard let playingSet, let playing = playingSet.song, let left = playingSet.songLeftMs(at: scrubber.positionMs) else { return set(song, "") }
        let words = ShowWording.song(playing, leftMs: left)
        guard words != songWords || header.stringValue != placedTitle else { return }
        songWords = words
        placeTitle()
    }

    /// The song's words whole, whatever the tab has room for, and the title they were placed beside.
    private var songWords = ""
    private var placedTitle = ""

    /// The title's row: the channel and what is on it, then the song at the far edge. The song keeps its place and its time
    /// left; a name too long for what the title leaves is cut short, and so is the title past half the row.
    private func placeTitle() {
        let width = bounds.width
        guard let playingSet, let playing = playingSet.song, let left = playingSet.songLeftMs(at: scrubber.positionMs) else {
            // Spec 12 §7 — then, for a file that follows, its state and Keep Playing at the right; "a long file name gives way".
            var right = width
            if !keepPlaying.isHidden {
                let size = keepPlaying.fitting
                keepPlaying.frame = NSRect(x: width - size.width + keepPlaying.wordsInset, y: Self.titleY + (20 - size.height) / 2, width: size.width, height: size.height)
                right = keepPlaying.frame.minX + keepPlaying.wordsInset - Kit.rowGap
            }
            if !timecodeState.isHidden {
                let width = min(Kit.width(of: timecodeState), max(0, right - 80))
                timecodeState.frame = NSRect(x: right - width, y: Self.titleY + 2, width: width, height: 16)
                right = timecodeState.frame.minX - Kit.rowGap
            }
            header.frame = NSRect(x: 0, y: Self.titleY, width: max(0, right), height: 20)
            songWords = ""
            return
        }
        placedTitle = header.stringValue
        let wanted = Kit.width(of: header)
        let room = max(width / 2, width - wanted - Kit.rowGap)
        var name = Array(playing.label)
        set(song, songWords)
        while Kit.width(of: song) > room, name.count > 4 {
            name.removeLast()
            set(song, ShowWording.song(playing, label: String(name).trimmingCharacters(in: .whitespaces) + "…", leftMs: left))
        }
        song.toolTip = playing.label
        // Whole to VoiceOver, wherever the name is cut short.
        song.setAccessibilityLabel(songWords)
        let songWidth = min(room, Kit.width(of: song))
        song.frame = NSRect(x: width - songWidth, y: Self.titleY + 2, width: songWidth, height: 16)
        header.frame = NSRect(x: 0, y: Self.titleY, width: max(0, width - songWidth - Kit.rowGap), height: 20)
    }

    /// How many times each time label's words were written: what the test that they change once a second reads.
    private(set) var timesWritten = 0

    private func set(_ label: NSTextField, _ words: String) {
        guard label.stringValue != words else { return }
        label.stringValue = words
        if label === elapsed || label === remaining { timesWritten += 1 }
    }

    /// "its number, label and what is on it".
    private func headerText(channel: Int) -> String {
        let label = model.store.catalog?.channels.first { $0.number == channel }?.label ?? ""
        let content = model.store.channels[channel]?.content?.label ?? ""
        return [label.isEmpty ? "\(channel)" : "\(channel) \(label)", content].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// The times' width: 52 points, or what the time left of this media takes where a language or an hour needs more, so
    /// nothing is clipped (Spec 10 §18); measured again only when the media's length changes, so the scrubber holds still.
    private var timesWidth = TransportView.timeWidth
    private var timesMeasuredFor: Int?

    private func measureTimes(durationMs: Int) {
        guard durationMs != timesMeasuredFor else { return }
        timesMeasuredFor = durationMs
        let widest = Kit.label(Strings.text(.transportRemaining, TimeText.clock(ms: durationMs, roundUp: true)), .secondary, digits: .tabular)
        let width = max(Self.timeWidth, Kit.width(of: widest))
        if width != timesWidth {
            timesWidth = width
            needsLayout = true
        }
    }

    /// The height the tab wants: one height for every state (Spec 10 §7 as corrected: the panel keeps one height).
    var wantedHeight: CGFloat { Self.oneChannelHeight }

    override func layout() {
        super.layout()
        let w = bounds.width
        let regular = Kit.Height.regular, large = Kit.Height.large, gap = Kit.controlGap
        none.frame = .zero
        // The title, at the left edge, and an audio set's song at the right.
        placeTitle()
        // "the time played at its left and the time left at its right", the scrubber between them; its track starts
        // 8 points after the time played and ends 8 before the time left.
        let rowY = Self.scrubberY
        let timeWidth = timesWidth
        elapsed.frame = NSRect(x: 0, y: rowY + (regular - 16) / 2, width: timeWidth, height: 16)
        remaining.frame = NSRect(x: w - timeWidth, y: rowY + (regular - 16) / 2, width: timeWidth, height: 16)
        remaining.alignment = .right
        let inset = ScrubberView.inset
        scrubber.frame = NSRect(x: timeWidth + gap - inset, y: rowY + (regular - ScrubberView.height) / 2,
                                width: max(40, w - 2 * (timeWidth + gap) + 2 * inset), height: ScrubberView.height)
        // The buttons: one height, the large; the secondary ones square, Play and Pause the widest; in the middle.
        let buttons = rowButtons(panel)
        let widths = buttons.map { $0 === playPause || $0 === play || $0 === pause ? Self.primaryWidth : large }
        let rowWidth = widths.reduce(0, +) + gap * CGFloat(max(0, buttons.count - 1))
        var x = floor((w - rowWidth) / 2)
        for (button, width) in zip(buttons, widths) {
            button.frame = NSRect(x: x, y: Self.buttonsY, width: width, height: large)
            x += width + gap
        }
        // The end behavior: its words at the left edge, under the time played; its segmented control to the far edge.
        let labelWidth = Kit.width(of: atEnd)
        atEnd.frame = NSRect(x: 0, y: Self.endY + (regular - 16) / 2, width: labelWidth, height: 16)
        let controlX = atEnd.frame.maxX + Kit.rowGap
        ending.frame = NSRect(x: controlX, y: Self.endY, width: max(0, w - controlX), height: regular)
        // The clear's line: across the tab, with no label (Area 27).
        clearLine.frame = NSRect(x: 0, y: Self.clearY, width: w, height: regular)
        fitClearLine()
    }

    /// Spec 10 §7 as corrected 2026-12-08 (Area 27) — "a long name is cut short and "· from 1:25" stays"; VoiceOver
    /// hears the words whole.
    private func fitClearLine() {
        let words = clearLine.bounds.width > 0 ? line.words { [clearLine] in clearLine.fits($0) } : line.words
        if clearLine.title != words { clearLine.title = words }
        let spoken = Strings.text(.transportClearLineLabel, line.words)
        if clearLine.accessibilityLabel() != spoken { clearLine.setAccessibilityLabel(spoken) }
    }

    /// "its number, label", as the form's title names the channel: "1 Background".
    private func channelWords(_ channel: Int) -> String {
        let label = model.store.catalog?.channels.first { $0.number == channel }?.label ?? ""
        return label.isEmpty ? "\(channel)" : Strings.text(.stripGradeNumbered, channel, label)
    }
}

/// Spec 10 §7 as corrected 2026-12-08 (Area 27) — the clear's form: "a popover titled with the channel, "Clear · 1
/// Background", holding the inspector's Clear with and Starts rows (Spec 11 §4), then Cancel and Set: Set or Return sends
/// `channel N end clear transition R DURATION offset DURATION`, leaving out a part that is empty, and Cancel or Escape
/// sends nothing." 440 points wide, its rows on Spec 10 §4's spacing rule.
@MainActor
struct ClearFormPanel {
    static let width: CGFloat = 440
    let panel: PromptView
    let transition: PickerPopUp
    let length: TrimField
    let starts: TrimField
    /// The form as the controls hold it now.
    let state: () -> ClearForm

    static func make(form start: ClearForm, heading: String, model: ShowModel) -> ClearFormPanel {
        var form = start
        let panel = PromptView(heading: heading, width: width)
        panel.save.title = Strings.text(.transportClearFormSet)
        let clearWith = Strings.text(.inspectorClearWith), startsWords = Strings.text(.inspectorStarts)
        let column = max(MediaInspectorView.labelWidth, ceil([clearWith, startsWords].map { Kit.width(of: Kit.label($0, .secondary)) }.max() ?? 0) + Kit.controlGap)
        panel.holdsSpacingRule(labelWidth: column - 6)
        let transition = PickerPopUp()
        transition.menu?.autoenablesItems = false
        transition.menu?.addItem(withTitle: Strings.text(.inspectorChannelsTransition), action: nil, keyEquivalent: "").tag = MediaInspectorView.channelsTag
        transition.menu?.addItem(.separator())
        for each in form.transitions { transition.menu?.addItem(withTitle: MediaInspectorView.name(each), action: nil, keyEquivalent: "").tag = each.number }
        if let own = form.transition, transition.menu?.item(withTag: own.ref) == nil {
            transition.menu?.addItem(withTitle: "\(own.ref)", action: nil, keyEquivalent: "").tag = own.ref
        }
        let length = TrimField(kind: .edit), starts = TrimField(kind: .edit)
        for field in [length, starts] {
            Kit.dressField(field, digits: .tabular)
            field.alignment = .right
        }
        length.setAccessibilityLabel(Strings.text(.inspectorClearLength))
        transition.setAccessibilityLabel(clearWith)
        let show = {
            transition.selectItem(withTag: form.transition?.ref ?? MediaInspectorView.channelsTag)
            transition.isEnabled = form.takesTransition
            transition.toolTip = form.takesTransition ? nil : Strings.text(.inspectorAudioClear)
            length.stringValue = form.transition?.ms.map { TrimClock.text(ms: $0) } ?? ""
            length.placeholderString = form.lengthPlaceholderMs.map { TrimClock.text(ms: $0) } ?? ""
            length.isEnabled = form.takesLength
            length.toolTip = form.takesTransition ? (form.takesLength ? nil : Strings.text(.inspectorChannelSetsLength)) : Strings.text(.inspectorAudioClear)
            starts.stringValue = form.offsetMs.map { TrimClock.text(ms: $0) } ?? ""
            starts.placeholderString = form.startPlaceholderMs.map { TrimClock.text(ms: $0) } ?? Strings.text(.inspectorItsLength)
        }
        let chosen = ClosureTarget { [weak transition] in
            guard let tag = transition?.selectedItem?.tag else { return }
            form.choose(transition: tag == MediaInspectorView.channelsTag ? nil : tag)
            show()
        }
        transition.target = chosen
        transition.action = #selector(ClosureTarget.fire)
        let row1 = ClearFormRow(control: transition, field: length, fieldTrails: true)
        let row2 = ClearFormRow(control: nil, field: starts, words: Strings.text(.inspectorBeforeEnd))
        row1.keep = chosen
        panel.addRow(clearWith, row1)
        panel.addRow(startsWords, row2)
        for field in [length, starts] {
            let returned = ClosureTarget { [weak panel] in panel?.commit() }
            field.target = returned
            field.action = #selector(ClosureTarget.fire)
            (field === length ? row1 : row2).returned = returned
            field.onEscape = { [weak panel] in panel?.onClose?() }
        }
        // "Set or Return sends ..., leaving out a part that is empty"; what is typed is applied first, refused in place.
        let apply = { () -> InOutInspector.Refusal? in
            if let refused = form.type(length: length.stringValue) { return refused }
            return form.type(start: starts.stringValue)
        }
        panel.onSave = { [weak model] in
            if let refused = apply() { return .invalid(MediaInspectorView.words(refused)) }
            model?.send(form.sending)
            return nil
        }
        show()
        panel.focus = starts
        return ClearFormPanel(panel: panel, transition: transition, length: length, starts: starts, state: {
            var now = form
            _ = now.type(length: length.stringValue)
            _ = now.type(start: starts.stringValue)
            return now
        })
    }
}

/// One of the form's rows: a pop-up then a field ending at the row's edge, or a field then words.
@MainActor
final class ClearFormRow: NSView {
    let control: NSView?
    let field: NSTextField
    let words: NSTextField?
    let fieldTrails: Bool
    /// The targets the row's controls send to, kept while the row lives.
    var keep: ClosureTarget?
    var returned: ClosureTarget?

    init(control: NSView?, field: NSTextField, words: String? = nil, fieldTrails: Bool = false) {
        self.control = control
        self.field = field
        self.words = words.map { Kit.label($0, .secondary, color: Palette.dimText) }
        self.fieldTrails = fieldTrails
        super.init(frame: .zero)
        for view in [control, field, self.words].compactMap({ $0 as NSView? }) { addSubview(view) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height, gap = Kit.controlGap, fieldWidth = MediaInspectorView.fieldWidth
        if fieldTrails {
            field.frame = NSRect(x: w - fieldWidth, y: 0, width: fieldWidth, height: h)
            control?.frame = NSRect(x: 0, y: 0, width: max(0, w - fieldWidth - gap), height: h)
        } else {
            // As the inspector's Starts: In's width, or wider where a language's "Its length" needs it, whichever
            // placeholder the field shows now.
            let font = field.font ?? AppFonts.font(.body)
            let widest = [field.placeholderString ?? "", Strings.text(.inspectorItsLength)]
                .map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
            let width = max(fieldWidth, ceil(widest) + 13)
            field.frame = NSRect(x: 0, y: 0, width: width, height: h)
            if let words { words.frame = NSRect(x: width + gap, y: (h - 16) / 2, width: max(0, min(Kit.width(of: words), w - width - gap)), height: 16) }
        }
    }
}

private extension TransportPanel {
    /// The channels a group button sends to.
    var channels: [Int] {
        switch self {
        case .none: return []
        case .one(let channel, _, _, _, _): return [channel]
        case .several(let channels): return channels
        }
    }
}
