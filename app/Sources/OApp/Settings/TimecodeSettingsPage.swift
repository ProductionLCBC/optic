// OApp — Spec 12 §7, Settings ▸ Timecode: what the page shows and the edit each control sends.

import Foundation
import OCore

/// Spec 12 §7 as corrected 2026-12-24 — "**Settings ▸ Timecode**, after Audio outputs: the input (None, LTC with a device
/// and a channel, or MTC with a MIDI source); the signal as it is now, with its rate and, for LTC, its level; the offset;
/// the first song's hour; and macOS's permission ... The rows keep their places: with MTC there is no level, and Microphone
/// says "Not needed for MTC"; with None all but the first song's hour are disabled."
public struct TimecodeSettingsPage: Equatable, Sendable {
    /// Spec 12 §7 as corrected 2026-12-24 — "Until Area 34 is built, LTC is disabled ..., None shows the MIDI source's row, and
    /// the row for macOS's permission isn't there".
    public static let readsLTC = false

    public enum Kind: Equatable, Sendable, CaseIterable {
        case none, ltc, mtc
    }

    /// A device to choose: its identity in `clocks.json`, and its name.
    public struct Device: Equatable, Hashable, Sendable {
        public var id: String
        public var name: String
        public var channels: Int
    }

    /// macOS's answer, as far as the engine has said.
    public enum Microphone: Equatable, Sendable {
        case notNeeded, notKnown, allowed, notAllowed
    }

    public var kind: Kind
    /// Whether this version reads LTC.
    public var readsLTC: Bool
    /// The devices for the kind that is set; one the document names that isn't here now is among them, as written.
    public var devices: [Device]
    public var device: String?
    /// "`channel` counts from 1, as an interface labels its inputs".
    public var channel: Int?
    public var channelChoices: [Int]
    public var offsetMs: Int
    public var firstHour: Int
    public var microphone: Microphone
    /// LTC's level, 0 to 1 over the sixty decibels under full scale, and as it reads; nil without one.
    public var level: Double?
    public var levelDb: Double?

    public static func make(clocks: Clocks, status: TimecodeStatus, devices: DetectedDevices?, readsLTC: Bool = readsLTC) -> TimecodeSettingsPage {
        let input = clocks.timecode.input
        let number: Int? = { if case .ltc(let channel)? = input?.kind { return channel }; return nil }()
        let kind: Kind = { switch input?.kind { case .ltc?: return .ltc; case .mtc?: return .mtc; default: return .none } }()
        var choices = choices(kind, devices)
        if let input, kind != .none, !choices.contains(where: { $0.id == input.device }) {
            choices.insert(Device(id: input.device, name: input.device, channels: number ?? 1), at: 0)
        }
        let channels = max(choices.first { $0.id == input?.device }?.channels ?? 0, number ?? 0)
        let microphone: Microphone
        switch (kind, status.state) {
        case (.none, _), (.mtc, _): microphone = .notNeeded
        case (.ltc, .notAllowed): microphone = .notAllowed
        case (.ltc, .silent), (.ltc, .stopped), (.ltc, .running): microphone = status.on ? .allowed : .notKnown
        case (.ltc, _): microphone = .notKnown
        }
        let db = kind == .ltc && status.on ? status.levelDb : nil
        return TimecodeSettingsPage(kind: kind, readsLTC: readsLTC, devices: choices, device: input?.device, channel: number,
                                    channelChoices: kind == .ltc && channels > 0 ? Array(1...channels) : [], offsetMs: clocks.timecode.offsetMs,
                                    firstHour: clocks.timecode.firstHour, microphone: microphone, level: db.map { min(1, max(0, 1 + $0 / 60)) }, levelDb: db)
    }

    /// The device row is the MIDI source's: with MTC, and with None where MTC is all there is to choose.
    public var asksMIDI: Bool { kind == .mtc || (kind == .none && !readsLTC) }

    private static func choices(_ kind: Kind, _ devices: DetectedDevices?) -> [Device] {
        switch kind {
        case .none: return []
        case .ltc: return (devices?.audioInputs ?? []).map { Device(id: $0.uid, name: $0.name, channels: $0.channels) }
        case .mtc: return (devices?.midiSources ?? []).map { Device(id: $0.id, name: $0.name, channels: 0) }
        }
    }

    /// The input a kind starts at: its first device, and an interface's first channel. Nil where this Mac has none of them;
    /// None is no input.
    public static func input(_ kind: Kind, devices: DetectedDevices?) -> TimecodeInput?? {
        guard kind != .none else { return .some(nil) }
        guard let first = choices(kind, devices).first else { return nil }
        return .some(kind == .ltc ? .ltc(device: first.id, channel: 1) : .mtc(device: first.id))
    }
}

extension SettingsEdits {
    /// Spec 12 §6 — `edit clocks timecode.input {…}`, null for none.
    public static func timecodeInput(_ input: TimecodeInput?) -> Sending {
        send([EditCommand(.clocks, .set(path: "timecode.input", value: input.flatMap { try? JSONCoding.encode($0) } ?? .null))])
    }

    /// `edit clocks timecode.offsetMs 50`, `edit clocks timecode.firstHour 2`: a number as typed, or the text for the engine to refuse.
    public static func timecode(_ field: String, _ typed: String) -> Sending {
        let text = typed.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "−", with: "-")
        return send([EditCommand(.clocks, .set(path: "timecode." + field, value: Int(text).map { .number(Double($0)) } ?? .string(text)))])
    }
}

extension ShowModel {
    /// Spec 12 §3 — Ask Again: macOS's answer for the timecode reader cleared, and the reader opened to ask once more.
    public func askTimecode() {
        ask(.askTimecode) { _ in }
    }
}
