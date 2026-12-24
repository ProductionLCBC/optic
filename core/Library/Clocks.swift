// OCore — Spec 1 §3 and Spec 12 §4: `clocks.json`, this Mac's timecode input.

import Foundation

/// Spec 12 §4 — "**This Mac's input**": what this Mac reads timecode from.
/// "`{"kind": "ltc", "device": "BlackHole2ch_UID", "channel": 1}`", or
/// "`{"kind": "mtc", "device": "<the MIDI source's unique id>"}`".
public struct TimecodeInput: Codable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// LTC, on one channel of an audio input, counted from 1 "as an interface labels its inputs".
        case ltc(channel: Int)
        /// MTC, from a MIDI source.
        case mtc
        /// A kind a later version wrote, kept as read (Spec 1 §8); this one has no such input.
        case other(String)
    }

    public var kind: Kind
    /// The audio device's Core Audio UID, or the MIDI source's unique id. Empty for a kind this version doesn't know.
    public var device: String
    public var extra: [String: JSONValue]

    public init(kind: Kind, device: String, extra: [String: JSONValue] = [:]) {
        self.kind = kind
        self.device = device
        self.extra = extra
    }

    /// Spec 12 §4 — LTC on channel `channel`, from 1, of the audio device with this UID.
    public static func ltc(device: String, channel: Int) -> TimecodeInput { TimecodeInput(kind: .ltc(channel: channel), device: device) }
    /// Spec 12 §4 — MTC from the MIDI source with this unique id.
    public static func mtc(device: String) -> TimecodeInput { TimecodeInput(kind: .mtc, device: device) }

    /// Whether this version reads such an input.
    public var isKnown: Bool {
        if case .other = kind { return false }
        return true
    }

    private enum CodingKeys: String, CodingKey, CaseIterable { case kind, device, channel }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .kind) {
        case "ltc":
            kind = .ltc(channel: try c.decode(Int.self, forKey: .channel))
            device = try c.decode(String.self, forKey: .device)
            extra = try decoder.unknownKeys(besides: CodingKeys.known)
        case "mtc":
            kind = .mtc
            device = try c.decode(String.self, forKey: .device)
            extra = try decoder.unknownKeys(besides: ["kind", "device"])
        case let later:
            kind = .other(later)
            device = ""
            extra = try decoder.unknownKeys(besides: ["kind"])
        }
    }

    public func encode(to encoder: Encoder) throws {
        try encoder.encode(unknownKeys: extra)
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch kind {
        case .ltc(let channel):
            try c.encode("ltc", forKey: .kind)
            try c.encode(device, forKey: .device)
            try c.encode(channel, forKey: .channel)
        case .mtc:
            try c.encode("mtc", forKey: .kind)
            try c.encode(device, forKey: .device)
        case .other(let later):
            try c.encode(later, forKey: .kind)
        }
    }
}

/// Spec 1 §3 — "**Timecode input**, in `clocks.json`: `timecode` `{input,
/// offsetMs, firstHour}`, the audio channel or MIDI source this Mac reads
/// timecode from, its offset and the hour of the first slot (Spec 12 §4)."
public struct TimecodeSettings: Codable, Equatable, Sendable {
    /// Spec 12 §4 — "`offsetMs`, −1000 to 1000".
    public static let offsetRange = -1000...1000
    /// Spec 12 §4 — "`firstHour`, 0 to 23 and 1 when left out".
    public static let hourRange = 0...23

    /// Spec 12 §4 — "`input` is null for none".
    public var input: TimecodeInput?
    /// Spec 12 §4 — "moves every following file ahead when positive".
    public var offsetMs: Int
    /// Spec 12 §4 — "the hour of the first slot. It is this Mac's".
    public var firstHour: Int
    public var extra: [String: JSONValue]

    public init(input: TimecodeInput? = nil, offsetMs: Int = 0, firstHour: Int = 1, extra: [String: JSONValue] = [:]) {
        self.input = input
        self.offsetMs = offsetMs
        self.firstHour = firstHour
        self.extra = extra
    }

    private enum CodingKeys: String, CodingKey, CaseIterable { case input, offsetMs, firstHour }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        input = try c.decodeIfPresent(TimecodeInput.self, forKey: .input)
        offsetMs = try c.value(.offsetMs, default: 0)
        firstHour = try c.value(.firstHour, default: 1)
        extra = try decoder.unknownKeys(besides: CodingKeys.known)
    }

    public func encode(to encoder: Encoder) throws {
        try encoder.encode(unknownKeys: extra)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(input, forKey: .input)
        try c.encode(offsetMs, forKey: .offsetMs)
        try c.encode(firstHour, forKey: .firstHour)
    }
}

/// Spec 1 §5 — `clocks.json`: this Mac's timecode input (Spec 12 §4), "beside
/// its reserved `clocks`".
public struct Clocks: Codable, Equatable, Sendable {
    /// Spec 1 §3 — "`clocks` stays *reserved*": kept as read.
    public var clocks: JSONValue
    public var timecode: TimecodeSettings
    public var extra: [String: JSONValue]

    public init(clocks: JSONValue = .array([]), timecode: TimecodeSettings = TimecodeSettings(), extra: [String: JSONValue] = [:]) {
        self.clocks = clocks
        self.timecode = timecode
        self.extra = extra
    }

    private enum CodingKeys: String, CodingKey, CaseIterable { case clocks, timecode }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        clocks = try c.value(.clocks, default: .array([]))
        timecode = try c.value(.timecode, default: TimecodeSettings())
        extra = try decoder.unknownKeys(besides: CodingKeys.known)
    }

    public func encode(to encoder: Encoder) throws {
        try encoder.encode(unknownKeys: extra)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(clocks, forKey: .clocks)
        // Spec 12 §4 — "`timecode` is written once any of the three is set to something else than none, 0 and 1, and then
        // with all three."
        if timecode != TimecodeSettings() { try c.encode(timecode, forKey: .timecode) }
    }
}

extension Machine {
    /// Spec 12 §5 — what this Mac reads timecode from, or nil when it "has no
    /// timecode input": none is set, or it is of a kind only a later version reads.
    public var timecodeInput: TimecodeInput? {
        clocks.timecode.input.flatMap { $0.isKnown ? $0 : nil }
    }
}
