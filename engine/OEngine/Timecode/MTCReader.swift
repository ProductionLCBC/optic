// OEngine — Spec 12 §3, "MTC": MIDI timecode read from the messages that carry it. Plain Swift: CoreMIDI hands it words.

import Foundation
import OCore

/// Spec 12 §3 — takes a MIDI source's messages one 32-bit word at a time, as
/// CoreMIDI hands them over (the Universal MIDI Packet's form of MIDI 1.0),
/// and gives a frame for each whole position and each full-frame message.
/// Everything else on the source is passed over.
///
/// A value with no memory of its own to ask for, so CoreMIDI's thread can run
/// it. It reads no clock: each word comes with its moment.
struct MTCReader: Equatable, Sendable {
    // MARK: - Words

    /// How many words each kind of message takes, by its first four bits (the UMP's own table).
    private static func length(ofType type: UInt32) -> Int {
        switch type {
        case 0, 1, 2, 6, 7: return 1
        case 3, 4, 8, 9, 10: return 2
        case 11, 12: return 3
        default: return 4
        }
    }

    /// The words left of the message the last one began; only a system exclusive's second word is read.
    private var left = 0
    /// A system exclusive's first word, while its second is due.
    private var exclusive: UInt32?

    /// One word, and when it came: the frame it finished, if it did.
    mutating func take(_ word: UInt32, at hostNs: Int64) -> TimecodeFrame? {
        if left > 0 {
            left -= 1
            guard let first = exclusive else { return nil }
            exclusive = nil
            return takeExclusive(first, word, at: hostNs)
        }
        let type = word >> 28
        left = Self.length(ofType: type) - 1
        if type == 3 { exclusive = word }
        // A system message, `F1` and its data byte: a quarter-frame.
        guard type == 1, (word >> 16) & 0xFF == 0xF1 else { return nil }
        return quarterFrame(UInt8((word >> 8) & 0x7F), at: hostNs)
    }

    // MARK: - Quarter-frames

    /// Each message's place in its position, in quarters of a frame.
    private static let places = SIMD8<Double>(0, 1, 2, 3, 4, 5, 6, 7)
    /// Two messages of one position are at most this far apart, however a source strays; further, and it stopped between them.
    private static let mostApartNs: Int64 = 60_000_000

    /// The digits of the position so far, four bits each, and which comes next; nil until a position's first message.
    private var digits: UInt32 = 0
    private var due: UInt32?
    private var lastNs: Int64 = 0
    /// When the first came, and how long after it each of the eight did.
    private var firstNs: Int64 = 0
    private var after = SIMD8<Double>()

    /// Spec 12 §3 — "A position takes eight quarter-frame messages ... A
    /// position missing one of its eight, or with them out of order, as when a
    /// source winds back, says nothing."
    private mutating func quarterFrame(_ data: UInt8, at hostNs: Int64) -> TimecodeFrame? {
        let piece = UInt32(data >> 4), digit = UInt32(data & 15), apart = hostNs.subtractingReportingOverflow(lastNs)
        if piece == 0 {
            (digits, due, firstNs) = (0, 0, hostNs)
        } else if due != piece || apart.overflow || !(0...Self.mostApartNs).contains(apart.partialValue) {
            due = nil
            return nil
        }
        digits |= digit << (4 * piece)
        after[Int(piece)] = Double(hostNs &- firstNs)
        lastNs = hostNs
        due = piece + 1
        guard piece == 7 else { return nil }
        due = nil
        let rate = (digits >> 29) & 3
        guard let label = Self.label(hours: (digits >> 24) & 31, minutes: (digits >> 16) & 63, seconds: (digits >> 8) & 63, frames: digits & 31, rate: rate)
        else { return nil }
        // "a reading's moment is worked out from all eight": where the first would be if the eight had come evenly, by their mean.
        let labels = Self.labelsPerSecond(rate)
        let stray = after - Self.places * (250_000_000 / Double(labels)), mean = stray.sum() / 8
        return TimecodeFrame(label: label, drop: rate == 2, hostNs: firstNs &+ Int64(mean.rounded()), labelsPerSecond: labels,
                             strayNs: Int64(max(0, (stray * stray).sum() / 8 - mean * mean).squareRoot()))
    }

    // MARK: - Full frames

    /// A system exclusive's bytes so far, oldest highest, and how many; nil for one too long to be a full frame.
    private var bytes: UInt64 = 0
    private var count: Int?

    /// Spec 12 §3 — "A full-frame message says where timecode will start":
    /// `F0 7F <device> 01 01 hh mm ss ff F7`, eight bytes between the first and the last, in two packets.
    private mutating func takeExclusive(_ first: UInt32, _ second: UInt32, at hostNs: Int64) -> TimecodeFrame? {
        let status = (first >> 20) & 15, size = Int((first >> 16) & 15)
        guard status <= 3, size <= 6 else {
            count = nil
            return nil
        }
        // 0 a whole one, 1 the start, 2 more of it, 3 its end.
        if status <= 1 { (bytes, count) = (0, 0) }
        guard let had = count, had + size <= 8 else {
            count = nil
            return nil
        }
        let six = UInt64(first & 0xFFFF) << 32 | UInt64(second)
        for n in 0..<size { bytes = bytes << 8 | (six >> UInt64(40 - 8 * n)) & 0xFF }
        count = had + size
        guard status == 0 || status == 3 else { return nil }
        count = nil
        guard had + size == 8, bytes >> 56 == 0x7F, (bytes >> 32) & 0xFFFF == 0x0101 else { return nil }
        let hours = UInt32((bytes >> 24) & 0xFF), rate = (hours >> 5) & 3
        guard let label = Self.label(hours: hours & 31, minutes: UInt32((bytes >> 16) & 0xFF), seconds: UInt32((bytes >> 8) & 0xFF), frames: UInt32(bytes & 0xFF),
                                     rate: rate) else { return nil }
        return TimecodeFrame(label: label, drop: rate == 2, hostNs: hostNs, labelsPerSecond: Self.labelsPerSecond(rate), isLocate: true)
    }

    // MARK: - What the digits say

    /// The two bits an MTC message names its rate by: 24, 25, 29.97 drop-frame and 30.
    private static func labelsPerSecond(_ rate: UInt32) -> Int { rate == 0 ? 24 : rate == 1 ? 25 : 30 }

    /// Nil for digits that are no label of that rate, as a damaged message leaves them.
    private static func label(hours: UInt32, minutes: UInt32, seconds: UInt32, frames: UInt32, rate: UInt32) -> TimecodeLabel? {
        guard Int(frames) < labelsPerSecond(rate) else { return nil }
        return TimecodeLabel(hours: Int(hours), minutes: Int(minutes), seconds: Int(seconds), frames: Int(frames))
    }
}
