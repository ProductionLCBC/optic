// OCore — Spec 12 §4, how a file follows timecode, on the item and on a cue's write, and where a song starts.

/// Spec 12 §4 — where something starts in timecode: a playlist item's
/// `timecodeStart` `{ "tc": "03:00:00:00" }`, a list's `timeline.start`, a
/// file's own `tc`. "Each start, and a file's `tc`, may hold the `rate`
/// (`{num, den}`) and `drop` (true for drop-frame) that were being read when it
/// was typed. When what comes in is another rate, the label still counts as typed".
///
/// The label is kept as it is written: one a hand-edited file garbled reads
/// as no start (`label` is nil) and never costs the document it is in.
public struct TimecodeStart: Codable, Equatable, Sendable {
    public var tc: String
    public var rate: FrameRate?
    public var drop: Bool
    public var extra: [String: JSONValue]

    public init(tc: String, rate: FrameRate? = nil, drop: Bool = false, extra: [String: JSONValue] = [:]) {
        self.tc = tc
        self.rate = rate
        self.drop = drop
        self.extra = extra
    }

    /// Spec 12 §4 — a start at `label`, typed while `rate` was being read, or with none coming in.
    public init(_ label: TimecodeLabel, typedAt rate: TimecodeRate? = nil) {
        self.init(tc: label.description, rate: rate?.rate, drop: rate?.drop ?? false)
    }

    /// The label, or nil when what is written isn't one.
    public var label: TimecodeLabel? { TimecodeLabel(tc) }

    /// Spec 12 §4 — the rate it was typed at, when it holds one.
    public var typedRate: TimecodeRate? { rate.flatMap { TimecodeRate(rate: $0, drop: drop) } }

    /// Spec 5 §6, step 4 — why it can't be what an edit or a write sets, or nil.
    public var problem: String? {
        if label == nil { return "a timecode is HH:MM:SS:FF, 00:00:00:00 to 23:59:59:29, not \(tc)" }
        if rate != nil, typedRate == nil { return "a timecode's rate is one of " + TimecodeRate.allCases.map(\.name).joined(separator: ", ") }
        if rate == nil, drop { return "drop-frame needs a rate" }
        return nil
    }

    private enum CodingKeys: String, CodingKey, CaseIterable { case tc, rate, drop }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tc = try c.decode(String.self, forKey: .tc)
        rate = try c.decodeIfPresent(FrameRate.self, forKey: .rate)
        drop = try c.decodeIfPresent(Bool.self, forKey: .drop) ?? false
        extra = try decoder.unknownKeys(besides: CodingKeys.known)
    }

    public func encode(to encoder: Encoder) throws {
        try encoder.encode(unknownKeys: extra)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(tc, forKey: .tc)
        try c.encodeIfPresent(rate, forKey: .rate)
        if drop { try c.encode(drop, forKey: .drop) }
    }
}

/// Spec 12 §4 — "`follow` | `song`: the file's In is at the song's start,
/// plus `offsetMs` (0 or more, 0 when left out). `at`: its In is at `tc`. `off`:
/// it doesn't follow".
public enum TimecodeFollow: Equatable, Sendable {
    case song(offsetMs: Int)
    case at(TimecodeStart)
    case off

    /// Whether a file set so follows anything.
    public var follows: Bool { self != .off }
}

/// Spec 12 §4 — "`stop` | When timecode stops: `freeze`; `runOn`, for
/// `runOnMs` (500 to 3,600,000) and then freeze; or `play`, to its own end".
public enum TimecodeStop: Equatable, Sendable {
    case freeze
    case runOn(ms: Int)
    case play

    /// Spec 12 §4 — how long a file may be set to run on for.
    public static let runOnRange = 500...3_600_000

    var word: String {
        switch self {
        case .freeze: return "freeze"
        case .runOn: return "runOn"
        case .play: return "play"
        }
    }

    init(word: String, runOnMs: Int?) throws {
        switch (word, runOnMs) {
        case ("freeze", nil): self = .freeze
        case ("play", nil): self = .play
        case ("runOn", let ms?): self = .runOn(ms: ms)
        case ("runOn", nil): throw TimecodeShape(message: "stop runOn needs runOnMs")
        case ("freeze", _), ("play", _): throw TimecodeShape(message: "only stop runOn has a runOnMs")
        default: throw TimecodeShape(message: "stop is freeze, runOn or play, not \(word)")
        }
    }
}

/// What a timecode object got wrong about its own shape.
struct TimecodeShape: Error, CustomStringConvertible {
    var message: String
    var description: String { message }
}

/// Spec 12 §4 — `timecode`, "**On the file**, in its index entry's
/// `defaults`, and **on a cue's write**, in its `content`, the same object":
/// `{ "follow": "song", "offsetMs": 12000, "stop": "runOn", "runOnMs": 5000 }`,
/// `{ "follow": "at", "tc": "01:02:10:00", "stop": "freeze" }` or `{ "follow": "off" }`.
///
/// "A write falls back to the item in two parts, each whole: what it follows
/// (`follow` with its `offsetMs` or `tc`), and what it does on a stop (`stop`
/// with `runOnMs`)." Each part is none where it says nothing.
public struct TimecodeSetting: Codable, Equatable, Sendable {
    public var follow: TimecodeFollow?
    public var stop: TimecodeStop?
    public var extra: [String: JSONValue]

    public init(follow: TimecodeFollow? = nil, stop: TimecodeStop? = nil, extra: [String: JSONValue] = [:]) {
        self.follow = follow
        self.stop = stop
        self.extra = extra
    }

    /// Spec 2 §8, Spec 5 §6 — why it can't be what an edit or a write sets, or nil.
    public var problem: String? {
        if follow == nil, stop == nil { return "timecode says what the file follows, or what it does when timecode stops" }
        switch follow {
        case .song(let offsetMs)? where offsetMs < 0: return "a file's offset into its song is 0 or more"
        case .at(let start)?: if let problem = start.problem { return problem }
        default: break
        }
        if case .runOn(let ms)? = stop, !TimecodeStop.runOnRange.contains(ms) {
            return "a file runs on for 0.5 s to an hour (500 to 3600000 ms), not \(ms) ms"
        }
        return nil
    }

    private enum CodingKeys: String, CodingKey, CaseIterable { case follow, offsetMs, tc, rate, drop, stop, runOnMs }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func wrong(_ message: String) -> DecodingError {
            DecodingError.dataCorrupted(DecodingError.Context(codingPath: decoder.codingPath, debugDescription: message))
        }
        let word = try c.decodeIfPresent(String.self, forKey: .follow)
        let offsetMs = try c.decodeIfPresent(Int.self, forKey: .offsetMs), tc = try c.decodeIfPresent(String.self, forKey: .tc)
        if offsetMs != nil, word != "song" { throw wrong("only follow song has an offsetMs") }
        if tc != nil || c.contains(.rate) || c.contains(.drop), word != "at" { throw wrong("only follow at has a tc, a rate and drop") }
        switch word {
        case nil: follow = nil
        case "song"?: follow = .song(offsetMs: offsetMs ?? 0)
        case "off"?: follow = .off
        case "at"?:
            guard let tc else { throw wrong("follow at needs a tc") }
            follow = .at(TimecodeStart(tc: tc, rate: try c.decodeIfPresent(FrameRate.self, forKey: .rate),
                                       drop: try c.decodeIfPresent(Bool.self, forKey: .drop) ?? false))
        case let other?: throw wrong("follow is song, at or off, not \(other)")
        }
        let runOnMs = try c.decodeIfPresent(Int.self, forKey: .runOnMs)
        if let word = try c.decodeIfPresent(String.self, forKey: .stop) {
            do { stop = try TimecodeStop(word: word, runOnMs: runOnMs) } catch { throw wrong("\(error)") }
        } else {
            if runOnMs != nil { throw wrong("only stop runOn has a runOnMs") }
            stop = nil
        }
        extra = try decoder.unknownKeys(besides: CodingKeys.known)
    }

    public func encode(to encoder: Encoder) throws {
        try encoder.encode(unknownKeys: extra)
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch follow {
        case nil: break
        case .off?: try c.encode("off", forKey: .follow)
        case .song(let offsetMs)?:
            try c.encode("song", forKey: .follow)
            if offsetMs != 0 { try c.encode(offsetMs, forKey: .offsetMs) }
        case .at(let start)?:
            try c.encode("at", forKey: .follow)
            try c.encode(start.tc, forKey: .tc)
            try c.encodeIfPresent(start.rate, forKey: .rate)
            if start.drop { try c.encode(true, forKey: .drop) }
        }
        if let stop {
            try c.encode(stop.word, forKey: .stop)
            if case .runOn(let ms) = stop { try c.encode(ms, forKey: .runOnMs) }
        }
    }
}

/// Spec 3 §2 — a media instance's `timecode`: "none, or `{start, offsetMs,
/// stop, runOnMs, released}`": "how it follows timecode, with the start worked
/// out as the write landed (a label, its rate and `drop`) and `released` true
/// once the operator let it go".
public struct MediaTimecode: Codable, Equatable, Sendable {
    public var start: TimecodeStart
    public var offsetMs: Int
    public var stop: TimecodeStop
    /// Spec 12 §5 — "Pause, Stop and seek let the file go (choice TC-3) ... Play takes the file back."
    public var released: Bool

    public init(start: TimecodeStart, offsetMs: Int = 0, stop: TimecodeStop = .play, released: Bool = false) {
        self.start = start
        self.offsetMs = offsetMs
        self.stop = stop
        self.released = released
    }

    private enum CodingKeys: String, CodingKey { case start, offsetMs, stop, runOnMs, released }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        start = try c.decode(TimecodeStart.self, forKey: .start)
        offsetMs = try c.decodeIfPresent(Int.self, forKey: .offsetMs) ?? 0
        let word = try c.decodeIfPresent(String.self, forKey: .stop) ?? "play"
        do {
            stop = try TimecodeStop(word: word, runOnMs: c.decodeIfPresent(Int.self, forKey: .runOnMs))
        } catch let shape as TimecodeShape {
            throw DecodingError.dataCorruptedError(forKey: .stop, in: c, debugDescription: shape.message)
        }
        released = try c.decodeIfPresent(Bool.self, forKey: .released) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(start, forKey: .start)
        try c.encode(offsetMs, forKey: .offsetMs)
        try c.encode(stop.word, forKey: .stop)
        if case .runOn(let ms) = stop { try c.encode(ms, forKey: .runOnMs) }
        try c.encode(released, forKey: .released)
    }
}

extension List {
    /// Spec 1 §2, Spec 12 §4 — the song's own start, `timeline.start`; nil
    /// when none is set, or what is there isn't one. The rest of `timeline` is
    /// reserved and stays as it was.
    public var timecodeStart: TimecodeStart? {
        get { timeline["start"].flatMap { $0.isNull ? nil : try? JSONCoding.decode(TimecodeStart.self, from: $0) } }
        set {
            var members = timeline.objectValue ?? [:]
            members["start"] = newValue.flatMap { try? JSONCoding.encode($0) }
            timeline = members.isEmpty ? .null : .object(members)
        }
    }
}
