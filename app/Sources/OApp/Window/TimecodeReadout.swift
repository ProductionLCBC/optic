// OApp — Spec 12 §7, timecode in the app: the top bar's readout, and what a file that follows says of itself.

import Foundation
import OCore

/// Spec 12 §6 — the `timecode` of a channel's event: "`state` (`waiting`, `following`, `ended`, `runningOn`, `frozen`,
/// `letGo` or `off`), `startTc`, with the `rate` and `drop` it was typed at when it holds them, ... and `leftMs` while it
/// runs on for a set time".
public struct FileTimecode: Equatable, Sendable {
    public enum State: String, CaseIterable, Sendable {
        case waiting, following, ended, runningOn, frozen, letGo, off
    }

    public var state: State
    public var start: TimecodeStart
    /// As the event said it; the app counts it down between events.
    public var leftMs: Int?

    public init(state: State, start: TimecodeStart, leftMs: Int? = nil) {
        self.state = state
        self.start = start
        self.leftMs = leftMs
    }

    /// Nil for a state this build doesn't know: the cell then says its time left, as any file's does.
    init?(_ members: [String: JSONValue]) {
        guard let state = members.text("state").flatMap(State.init), let tc = members.text("startTc") else { return nil }
        self.init(state: state, start: TimecodeStart(tc: tc, rate: members["rate"].flatMap { try? JSONCoding.decode(FrameRate.self, from: $0) },
                                                     drop: members.flag("drop") ?? false), leftMs: members.integer("leftMs"))
    }

    /// Spec 12 §7 — "It shows Play while a file waits, is frozen, is at its end or is let go, else Pause." One held while
    /// timecode is off reports `held` (Spec 12 §6), and shows Play as any file that isn't playing does.
    public var takesPlay: Bool {
        switch state {
        case .waiting, .frozen, .ended, .letGo: return true
        case .following, .runningOn, .off: return false
        }
    }

    /// Spec 12 §7 — "On the Transport tab the scrubber, Start, Back and Ahead are disabled while a file is waiting or
    /// following, and work in every other state."
    public var isPlacedByTimecode: Bool { state == .waiting || state == .following }

    /// Spec 12 §7 — red "when a live file wants timecode that isn't running": one that waits for it, or lost it.
    var wantsTimecode: Bool { state == .waiting || state == .frozen || state == .runningOn }
}

/// Spec 12 §7 — "**The top bar** has the readout while this Mac has an input ... It is one control, as edit mode's Live is:
/// a dot, lit while timecode runs, and words, and a click sends `timecode follow toggle`".
public struct TimecodeReadout: Equatable, Sendable {
    public enum Words: Equatable, Sendable {
        /// "`01:02:11:08` in tabular digits while it runs".
        case running(TimecodeLabel)
        /// "the last label dim with "Stopped"".
        case stopped(TimecodeLabel)
        case none
        case off
        case inputLost
        case notAllowed
    }

    public enum Look: Equatable, Sendable {
        case plain
        /// "It is red when a live file wants timecode that isn't running".
        case wanted
        /// "amber when a live song's start was typed at another rate, whose tooltip names both".
        case otherRate
    }

    /// The file whose start was typed at another rate, and the two rates.
    public struct OtherRate: Equatable, Sendable {
        public var file: String
        public var start: String
        public var typed: TimecodeRate
        public var coming: TimecodeRate
    }

    public var words: Words
    public var look = Look.plain
    public var isOn: Bool
    public var rate: TimecodeRate?
    public var otherRate: OtherRate?

    /// "a dot, lit while timecode runs".
    public var isLit: Bool {
        if case .running = words { return true }
        return false
    }

    /// Hollow and red where the input itself isn't there to read, as an output that is lost is.
    public var isFault: Bool { words == .inputLost || words == .notAllowed }

    /// `elapsed` is how long ago the event arrived: the app counts the label on between them (Spec 12 §6). Nil on a Mac
    /// with no timecode input.
    public static func make(_ status: TimecodeStatus, elapsed: TimeInterval, channels: [Int: ChannelStatus]) -> TimecodeReadout? {
        guard status.input != nil, status.state != .noInput else { return nil }
        let files = channels.keys.sorted().compactMap { number in
            channels[number]?.content.flatMap { content in content.timecode.map { (label: content.label, code: $0) } }
        }
        guard status.on else { return TimecodeReadout(words: .off, isOn: false) }
        var readout: TimecodeReadout
        switch status.state {
        case .running:
            guard let label = status.label, let rate = status.rate else { return TimecodeReadout(words: .none, isOn: true) }
            let frames = Int(max(0, elapsed) * 1_000_000_000 / Double(rate.nanoseconds(frames: 1)))
            readout = TimecodeReadout(words: .running(TimecodeLabel(count: label.count(at: rate) + frames, at: rate)), isOn: true, rate: rate)
            let other = files.first { file in file.code.state != .letGo && file.code.state != .off && file.code.start.typedRate.map { $0 != rate } ?? false }
            if let other, let typed = other.code.start.typedRate {
                readout.look = .otherRate
                readout.otherRate = OtherRate(file: other.label, start: other.code.start.tc, typed: typed, coming: rate)
            }
            return readout
        case .stopped: readout = TimecodeReadout(words: status.label.map(Words.stopped) ?? .none, isOn: true)
        case .silent: readout = TimecodeReadout(words: .none, isOn: true)
        case .absent: readout = TimecodeReadout(words: .inputLost, isOn: true)
        case .notAllowed: readout = TimecodeReadout(words: .notAllowed, isOn: true)
        case .noInput: return nil
        }
        if files.contains(where: { $0.code.wantsTimecode }) { readout.look = .wanted }
        return readout
    }
}

extension ShowModel {
    /// Spec 12 §7 — the readout as it stands now; nil on a Mac with no timecode input.
    public var timecodeReadout: TimecodeReadout? {
        TimecodeReadout.make(store.timecode, elapsed: clock.now - store.timecodeAt, channels: store.channels)
    }

    /// What the file on a channel says of timecode, its time left to run on counted to now; nil for one that follows none.
    public func fileTimecode(channel: Int) -> FileTimecode? {
        guard var code = store.channels[channel]?.content?.timecode else { return nil }
        if let left = code.leftMs { code.leftMs = max(0, left - elapsedMs(channel: channel)) }
        return code
    }
}

/// Spec 12 §7 — the words, every one from the catalog (Spec 10 §15).
@MainActor
public enum TimecodeWording {
    /// "29.97 drop-frame", "25".
    public static func rate(_ rate: TimecodeRate) -> String {
        let number = TimecodeRate.allCases.first { $0.rate == rate.rate && !$0.drop }?.name ?? rate.name
        return rate.drop ? Strings.text(.timecodeRateDrop, number) : number
    }

    /// "The strip's cell says "Following", "Waiting", "At its end", "Running on", with the time it has left when it has one,
    /// "No timecode" for a frozen one, "Let go", or "Timecode off"".
    public static func state(_ state: FileTimecode.State, leftMs: Int?) -> String {
        switch state {
        case .waiting: return Strings.text(.timecodeWaiting)
        case .following: return Strings.text(.timecodeFollowing)
        case .ended: return Strings.text(.timecodeEnded)
        case .runningOn:
            return leftMs.map { Strings.text(.timecodeRunningOnFor, TimeText.clock(ms: $0, roundUp: true)) } ?? Strings.text(.timecodeRunningOn)
        case .frozen: return Strings.text(.timecodeNone)
        case .letGo: return Strings.text(.timecodeLetGo)
        case .off: return Strings.text(.timecodeOff)
        }
    }

    /// The readout's digits, when it has some, and its other words: "01:04:20:11" and "Stopped", or "No timecode".
    public static func readout(_ words: TimecodeReadout.Words) -> (digits: String?, words: String?) {
        switch words {
        case .running(let label): return (label.description, nil)
        case .stopped(let label): return (label.description, Strings.text(.timecodeStopped))
        case .none: return (nil, Strings.text(.timecodeNone))
        case .off: return (nil, Strings.text(.timecodeOff))
        case .inputLost: return (nil, Strings.text(.timecodeInputLost))
        case .notAllowed: return (nil, Strings.text(.timecodeNotAllowed))
        }
    }

    /// Its tooltip: the two rates when a start was typed at another (Spec 12 §7), else the one coming in.
    public static func tooltip(_ readout: TimecodeReadout) -> String? {
        if let other = readout.otherRate {
            return Strings.text(.timecodeOtherRate, other.file, other.start, rate(other.typed), rate(other.coming))
        }
        return readout.rate.map { rate($0) }
    }

    /// What VoiceOver says of it: "Timecode, 01:04:20:11, Stopped". Its value is whether files follow, as Live's is.
    public static func spoken(_ readout: TimecodeReadout) -> String {
        let (digits, words) = self.readout(readout.words)
        return Strings.text(.timecodeSpoken, [digits, words].compactMap { $0 }.joined(separator: ", "))
    }
}
