// OCore — Spec 12 §2, timecode's labels, its seven rates and a reading.

import Foundation

/// Spec 12 §2 — "**The rate is read, never set.** Seven kinds are told apart
/// by how long a frame lasts and by the drop-frame flag: 23.976, 24, 25,
/// 29.97 and 30 frames a second, the last two with or without drop-frame."
public enum TimecodeRate: CaseIterable, Hashable, Sendable {
    case fps23976, fps24, fps25, fps2997, fps2997Drop, fps30, fps30Drop

    /// Spec 1 §5 — how fast it runs, as `{num, den}`.
    public var rate: FrameRate {
        switch self {
        case .fps23976: return FrameRate(num: 24000, den: 1001)
        case .fps24: return FrameRate(num: 24)
        case .fps25: return FrameRate(num: 25)
        case .fps2997, .fps2997Drop: return FrameRate(num: 30000, den: 1001)
        case .fps30, .fps30Drop: return FrameRate(num: 30)
        }
    }

    /// Whether its labels go by the drop-frame rule.
    public var drop: Bool { self == .fps2997Drop || self == .fps30Drop }

    /// How many labels a second of it counts: 24 for 23.976, 30 for 29.97.
    public var labelsPerSecond: Int {
        switch self {
        case .fps23976, .fps24: return 24
        case .fps25: return 25
        case .fps2997, .fps2997Drop, .fps30, .fps30Drop: return 30
        }
    }

    /// Spec 12 §6 — "RATE is one of `23.976`, `24`, `25`, `29.97`, `29.97df`, `30` and `30df`".
    public var name: String {
        switch self {
        case .fps23976: return "23.976"
        case .fps24: return "24"
        case .fps25: return "25"
        case .fps2997: return "29.97"
        case .fps2997Drop: return "29.97df"
        case .fps30: return "30"
        case .fps30Drop: return "30df"
        }
    }

    /// Spec 12 §6 — the rate a RATE word names, its case ignored (Spec 2 §2).
    public init?(name: String) {
        let word = name.lowercased()
        guard let found = TimecodeRate.allCases.first(where: { $0.name == word }) else { return nil }
        self = found
    }

    /// Spec 12 §4 — the kind a start's `rate` and `drop` name; nil for any
    /// other rate, and for drop-frame at a rate that has none.
    public init?(rate: FrameRate, drop: Bool) {
        guard rate.num > 0, rate.den > 0 else { return nil }
        let found = TimecodeRate.allCases.first { kind in
            kind.drop == drop && kind.rate.num.multipliedReportingOverflow(by: rate.den) == rate.num.multipliedReportingOverflow(by: kind.rate.den)
        }
        guard let found else { return nil }
        self = found
    }

    /// The labels of a day: at 29.97 or 30 with drop-frame, two fewer at every minute but each tenth.
    public var framesPerDay: Int {
        24 * 60 * 60 * labelsPerSecond - (drop ? 2 * 9 * 6 * 24 : 0)
    }

    /// Spec 12 §2 — so many frames' real length, "at the rate being read", to the nearest nanosecond.
    public func nanoseconds(frames: Int) -> Int64 {
        let num = Int64(rate.num), product = Int64(frames) * Int64(rate.den) * 1_000_000_000
        return product >= 0 ? (product + num / 2) / num : -((-product + num / 2) / num)
    }

    /// Spec 12 §2 — "The distance between two labels is their difference in
    /// frames ... taken the short way round midnight": how many frames `to` is
    /// after `from`, negative before it. Just half a day away is after.
    public func frames(from: TimecodeLabel, to: TimecodeLabel) -> Int {
        let day = framesPerDay
        let ahead = (to.count(at: self) - from.count(at: self) + day) % day
        return ahead > day / 2 ? ahead - day : ahead
    }

    /// Spec 12 §2 — the same distance in real time: "their difference in
    /// frames times the real length of a frame at the rate being read, so 29.97
    /// timecode runs a file at its true speed".
    public func nanoseconds(from: TimecodeLabel, to: TimecodeLabel) -> Int64 {
        nanoseconds(frames: frames(from: from, to: to))
    }
}

/// Spec 12 §2 — "A label is a count of frames, by the drop-frame rule where
/// that is on." On disk and in text it is `"HH:MM:SS:FF"` (Spec 1 §5, Spec 2 §4).
public struct TimecodeLabel: Hashable, Sendable, CustomStringConvertible {
    public let hours: Int
    public let minutes: Int
    public let seconds: Int
    public let frames: Int

    /// The label at midnight.
    public static let zero = TimecodeLabel(uncheckedHours: 0, minutes: 0, seconds: 0, frames: 0)

    private init(uncheckedHours hours: Int, minutes: Int, seconds: Int, frames: Int) {
        self.hours = hours
        self.minutes = minutes
        self.seconds = seconds
        self.frames = frames
    }

    /// Spec 12 §2 — a label of a day, its frame number one that some rate has; nil for any other.
    public init?(hours: Int, minutes: Int, seconds: Int, frames: Int) {
        guard (0..<24).contains(hours), (0..<60).contains(minutes), (0..<60).contains(seconds), (0..<30).contains(frames) else { return nil }
        self.init(uncheckedHours: hours, minutes: minutes, seconds: seconds, frames: frames)
    }

    /// Spec 1 §5 — a label from its text, `HH:MM:SS:FF`, two digits each.
    public init?(_ text: String) {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 4, parts.allSatisfy({ $0.count == 2 && $0.allSatisfy(DurationText.isDigit) }) else { return nil }
        let numbers = parts.compactMap { Int($0) }
        guard numbers.count == 4 else { return nil }
        self.init(hours: numbers[0], minutes: numbers[1], seconds: numbers[2], frames: numbers[3])
    }

    /// Spec 1 §5 — its text, `HH:MM:SS:FF`.
    public var description: String {
        [hours, minutes, seconds, frames].map { $0 < 10 ? "0\($0)" : String($0) }.joined(separator: ":")
    }

    /// Drop-frame leaves out the labels :00 and :01 of every minute but each tenth.
    private var isSkipped: Bool { frames < 2 && seconds == 0 && minutes % 10 != 0 }

    /// Whether a source at this rate ever sends the label.
    public func exists(at rate: TimecodeRate) -> Bool {
        frames < rate.labelsPerSecond && !(rate.drop && isSkipped)
    }

    /// Spec 12 §2 — how many frames after midnight the label is, "by the
    /// drop-frame rule where that is on". §4 — "A label with a frame number the
    /// incoming rate doesn't have means that second's last frame"; and one that
    /// drop-frame skips means the next label there is (G-301).
    public func count(at rate: TimecodeRate) -> Int {
        var frame = min(frames, rate.labelsPerSecond - 1)
        if rate.drop, isSkipped { frame = 2 }
        let minute = hours * 60 + minutes
        let plain = (minute * 60 + seconds) * rate.labelsPerSecond + frame
        return rate.drop ? plain - 2 * (minute - minute / 10) : plain
    }

    /// Spec 12 §2 — the label so many frames after midnight, a day coming round to its start.
    public init(count: Int, at rate: TimecodeRate) {
        let day = rate.framesPerDay
        var left = ((count % day) + day) % day
        if rate.drop {
            // Ten minutes are 17,982 frames: a first minute of 1,800, then nine of 1,798.
            let tens = left / 17_982, rest = left % 17_982
            left += 18 * tens + (rest >= 1_800 ? 2 * ((rest - 1_800) / 1_798 + 1) : 0)
        }
        let labels = rate.labelsPerSecond
        let seconds = left / labels
        self.init(uncheckedHours: seconds / 3600, minutes: seconds / 60 % 60, seconds: seconds % 60, frames: left % labels)
    }

    /// Spec 12 §3 — the label that follows this one at a rate: what "two frames in a row whose labels follow each other" asks.
    public func next(at rate: TimecodeRate) -> TimecodeLabel {
        TimecodeLabel(count: count(at: rate) + 1, at: rate)
    }
}

extension TimecodeLabel: Codable {
    /// Spec 1 §5 — "timecode is `"HH:MM:SS:FF"`".
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        let text = try c.decode(String.self)
        guard let label = TimecodeLabel(text) else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "a timecode is HH:MM:SS:FF, not \(text)")
        }
        self = label
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(description)
    }
}

/// Spec 12 §2 — "**A reading** is a label (`01:02:11:08`), its rate, whether
/// it counts drop-frame, and the moment on this Mac's clock at which that
/// label began."
public struct TimecodeReading: Equatable, Sendable {
    public var label: TimecodeLabel
    public var rate: TimecodeRate
    /// The moment the label began, in nanoseconds of the engine's monotonic clock.
    public var hostNs: Int64

    public init(label: TimecodeLabel, rate: TimecodeRate, hostNs: Int64) {
        self.label = label
        self.rate = rate
        self.hostNs = hostNs
    }

    /// Spec 12 §2 — "**timecode now**: the reading, plus the time since it,
    /// plus the Mac's offset", less `start`: how far past `start` timecode is
    /// at `now`, in nanoseconds, negative before it. "Because a reading carries
    /// its own moment, how long it took to arrive changes nothing."
    public func nanoseconds(past start: TimecodeLabel, at now: Int64, offsetMs: Int = 0) -> Int64 {
        rate.nanoseconds(from: start, to: label) + (now - hostNs) + Int64(offsetMs) * 1_000_000
    }

    /// Spec 12 §3 — the label timecode has reached at `now`, going on from the
    /// reading, as a dropout under half a second is ridden through. The label
    /// alone, without the Mac's offset (§6: "the offset moves files only").
    public func label(at now: Int64) -> TimecodeLabel {
        let elapsed = max(0, now - hostNs)
        let frames = elapsed.multipliedReportingOverflow(by: Int64(rate.rate.num))
        guard !frames.overflow else { return label }
        return TimecodeLabel(count: label.count(at: rate) + Int(frames.partialValue / (Int64(rate.rate.den) * 1_000_000_000)), at: rate)
    }
}
