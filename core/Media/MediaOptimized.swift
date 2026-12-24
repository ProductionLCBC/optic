// OCore — Spec 13 §5, what a converted file's entry says was done.

import Foundation

/// Spec 13 §5 — "The entry says what was done": `from`, "the original's id";
/// `for`, "§2's reasons, ... empty when a file was converted by hand with
/// none"; `silenceMs`, "how much silence was added after the sound, left out
/// when none was"; and `by`, "the number of the conversion that made it, 1 in
/// Area 33, so a later one can tell which files an earlier one made".
///
/// The reasons are kept as written, so one a later version adds survives a
/// read and a write here; `known` are the ones this version has.
public struct MediaOptimized: Codable, Equatable, Sendable {
    /// Spec 13 §5 — the number of the conversion this version makes.
    public static let currentConversion = 1

    public var from: String
    public var reasons: [String]
    public var silenceMs: Int?
    public var by: Int
    public var extra: [String: JSONValue]

    public init(from: String, reasons: [String], silenceMs: Int? = nil, by: Int = MediaOptimized.currentConversion,
                extra: [String: JSONValue] = [:]) {
        self.from = from
        self.reasons = reasons
        self.silenceMs = silenceMs
        self.by = by
        self.extra = extra
    }

    /// Spec 13 §2 — the reasons this version knows, as written.
    public var known: [OptimizeReason] { reasons.compactMap(OptimizeReason.init(rawValue:)) }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case from, silenceMs, by
        case reasons = "for"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        from = try c.value(.from, default: "")
        reasons = try c.value(.reasons, default: [])
        silenceMs = try c.decodeIfPresent(Int.self, forKey: .silenceMs)
        by = try c.value(.by, default: MediaOptimized.currentConversion)
        extra = try decoder.unknownKeys(besides: CodingKeys.known)
    }

    public func encode(to encoder: Encoder) throws {
        try encoder.encode(unknownKeys: extra)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(from, forKey: .from)
        try c.encode(reasons, forKey: .reasons)
        try c.encodeIfPresent(silenceMs, forKey: .silenceMs)
        try c.encode(by, forKey: .by)
    }
}
