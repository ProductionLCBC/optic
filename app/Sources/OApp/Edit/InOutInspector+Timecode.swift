// OApp — Spec 12 §7: the media inspector's two timecode rows, for a cue's write and an item's defaults.

import Foundation
import OCore

/// Spec 12 §7 — a timecode as it is typed: four numbers, one or two digits each, between colons; drop-frame's `;` before
/// the frames reads the same.
public enum TimecodeEntry {
    public static func label(_ typed: String) -> TimecodeLabel? {
        let parts = typed.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ";", with: ":").split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        let numbers = parts.compactMap { part in (1...2).contains(part.count) && part.allSatisfy { $0.isASCII && $0.isNumber } ? Int(part) : nil }
        guard numbers.count == 4 else { return nil }
        return TimecodeLabel(hours: numbers[0], minutes: numbers[1], seconds: numbers[2], frames: numbers[3])
    }

    /// Spec 12 §4 — "Each start, and a file's `tc`, may hold the `rate` ... and `drop` ... that were being read when it
    /// was typed."
    public static func start(_ typed: String, comingIn rate: TimecodeRate?) -> TimecodeStart? {
        label(typed).map { TimecodeStart($0, typedAt: rate) }
    }
}

/// Spec 12 §7 — "The media inspector (Spec 11 §4) gets two rows after At the end, in Defaults… and in the content popover.
/// **Timecode**: Off, With the Song and the offset, or At a Timecode and the label. **When it stops**: Freeze, Run On and
/// how long, or Keep Playing, disabled while the file doesn't follow. In the popover each starts with Item's Default."
extension InOutInspector {
    public enum FollowChoice: Equatable, Sendable, CaseIterable {
        case off, song, at
    }

    public enum StopChoice: Equatable, Sendable, CaseIterable {
        case freeze, runOn, play
    }

    /// What Run On starts at, when it is chosen with no time of its own.
    public static let runOnMs = 5000

    // MARK: - What is held

    mutating func read(timecode setting: TimecodeSetting?) {
        switch setting?.follow {
        case nil: (followChoice, songOffsetMs, atStart) = (nil, nil, nil)
        case .off?: (followChoice, songOffsetMs, atStart) = (.off, nil, nil)
        case .song(let offset)?: (followChoice, songOffsetMs, atStart) = (.song, offset == 0 ? nil : offset, nil)
        case .at(let start)?: (followChoice, songOffsetMs, atStart) = (.at, nil, start)
        }
        switch setting?.stop {
        case nil: (stopChoice, runsOnMs) = (nil, nil)
        case .freeze?: (stopChoice, runsOnMs) = (.freeze, nil)
        case .play?: (stopChoice, runsOnMs) = (.play, nil)
        case .runOn(let ms)?: (stopChoice, runsOnMs) = (.runOn, ms)
        }
        // An item's own Off and Keep Playing are no defaults, and neither is written (Spec 12 §4).
        if purpose == .defaults {
            followChoice = followChoice ?? .off
            stopChoice = stopChoice ?? .play
        }
    }

    // MARK: - What it follows

    /// The item's own: what a write's Item's Default is.
    public var itemFollow: FollowChoice {
        switch itemDefaults.timecode?.follow {
        case .song?: return .song
        case .at?: return .at
        case .off?, nil: return .off
        }
    }
    public var followInForce: FollowChoice { followChoice ?? (purpose == .write ? itemFollow : .off) }
    /// "Stills, text, audio sets and missing files don't follow" (Spec 12 §5): a video and a sound do.
    public var followsTimecode: Bool { takesTimecode && followInForce != .off }
    /// "dim, as every fallback is".
    public var followIsItems: Bool { purpose == .write && followChoice == nil }

    /// The field's own value: the offset as a clock, or the timecode; empty for none of its own.
    public var followText: String {
        switch followInForce {
        case .off: return ""
        case .song: return songOffsetMs.map { TrimClock.text(ms: $0) } ?? ""
        case .at: return atStart?.tc ?? ""
        }
    }
    /// What an empty field stands for: the item's value on a write, else no offset, or how a timecode is written.
    public var followPlaceholder: String {
        let item = purpose == .write ? itemDefaults.timecode?.follow : nil
        switch followInForce {
        case .off: return ""
        case .song:
            if case .song(let offset)? = item, followIsItems { return TrimClock.text(ms: offset) }
            return TrimClock.text(ms: 0)
        case .at:
            if case .at(let start)? = item, followIsItems { return start.tc }
            return "00:00:00:00"
        }
    }

    /// Spec 12 §4 — "`follow` with `loop` in one write is refused", so a write's own Loop becomes Hold; "An item may hold
    /// both, and while it follows its Loop counts as Hold (choice TC-5)", so an item's is kept.
    public mutating func choose(follow choice: FollowChoice?) {
        guard takesTimecode else { return }
        followChoice = choice ?? (purpose == .defaults ? .off : nil)
        if purpose == .write, followsTimecode, endChoice == .loop { choose(end: .hold) }
    }

    /// The field: an offset, empty for none, or a timecode, which At a Timecode needs. A part typed while the write's is the
    /// item's makes the write's own.
    public mutating func type(follow typed: String) -> Refusal? {
        guard followsTimecode else { return .doesntFollow }
        let text = typed.trimmingCharacters(in: .whitespaces)
        if text == followText { return nil }
        switch followInForce {
        case .off: return .doesntFollow
        case .song:
            guard !text.isEmpty else {
                songOffsetMs = nil
                return nil
            }
            guard let ms = TrimClock.ms(text) else { return .notATime }
            (followChoice, songOffsetMs) = (.song, ms == 0 ? nil : ms)
        case .at:
            guard !text.isEmpty else {
                atStart = nil
                return followIsItems ? nil : .needsTimecode
            }
            guard let start = TimecodeEntry.start(text, comingIn: comingIn) else { return .notATimecode }
            (followChoice, atStart) = (.at, start)
        }
        return nil
    }

    // MARK: - What it does when timecode stops

    public var itemStop: StopChoice {
        switch itemDefaults.timecode?.stop {
        case .freeze?: return .freeze
        case .runOn?: return .runOn
        case .play?, nil: return .play
        }
    }
    /// "one that follows and names no `stop` plays on (choice TC-4)".
    public var stopInForce: StopChoice { stopChoice ?? (purpose == .write ? itemStop : .play) }
    public var stopIsItems: Bool { purpose == .write && stopChoice == nil }
    public var takesRunOn: Bool { followsTimecode && stopInForce == .runOn }
    public var runOnText: String { stopChoice == .runOn ? runsOnMs.map { TrimClock.text(ms: $0) } ?? "" : "" }
    public var runOnPlaceholder: String {
        guard stopInForce == .runOn else { return "" }
        if stopIsItems, case .runOn(let ms)? = itemDefaults.timecode?.stop { return TrimClock.text(ms: ms) }
        return TrimClock.text(ms: Self.runOnMs)
    }

    public mutating func choose(stop choice: StopChoice?) -> Refusal? {
        guard followsTimecode else { return .doesntFollow }
        stopChoice = choice ?? (purpose == .defaults ? .play : nil)
        if stopChoice == .runOn, runsOnMs == nil { runsOnMs = Self.runOnMs }
        return nil
    }

    /// "`runOn`, for `runOnMs` (500 to 3,600,000)"; empty is Run On's first time.
    public mutating func type(runOn typed: String) -> Refusal? {
        guard takesRunOn else { return .doesntFollow }
        let text = typed.trimmingCharacters(in: .whitespaces)
        if text == runOnText { return nil }
        if text.isEmpty {
            if stopChoice == .runOn { runsOnMs = Self.runOnMs }
            return nil
        }
        guard let ms = TrimClock.ms(text) else { return .notATime }
        guard TimecodeStop.runOnRange.contains(ms) else { return .runOnRange }
        (stopChoice, runsOnMs) = (.runOn, ms)
        return nil
    }

    // MARK: - What it writes

    /// At a Timecode with none typed: nothing to save.
    var timecodeRefusal: Refusal? {
        followsTimecode && followChoice == .at && atStart?.label == nil ? .needsTimecode : nil
    }

    /// Spec 12 §4 — the two parts, each whole or left out: a write's as chosen; an item's but for Off and Keep Playing, which
    /// are no defaults. A part left as it came is written as it came.
    func timecode(from old: TimecodeSetting?) -> TimecodeSetting? {
        guard takesTimecode else { return old }
        var made = TimecodeSetting(extra: old?.extra ?? [:])
        switch followChoice {
        case nil: break
        case .off?: if purpose == .write { made.follow = .off }
        case .song?: made.follow = .song(offsetMs: songOffsetMs ?? 0)
        case .at?: made.follow = atStart.map(TimecodeFollow.at)
        }
        switch stopChoice {
        case nil: break
        case .freeze?: made.stop = .freeze
        case .runOn?: made.stop = .runOn(ms: runsOnMs ?? Self.runOnMs)
        case .play?: if purpose == .write || old?.stop == .play { made.stop = .play }
        }
        // An item's own `off`, written by a command, is Off as none is: left as it was.
        if purpose == .defaults, followChoice == .off, old?.follow == .off { made.follow = .off }
        return made.follow == nil && made.stop == nil && made.extra.isEmpty ? nil : made
    }
}
