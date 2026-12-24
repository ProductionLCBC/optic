// OAppUI — Spec 12 §7, Settings ▸ Timecode.

import AppKit
import OApp
import OCore
import SwiftUI

/// Spec 12 §7 as corrected 2026-12-24 — the input, the signal as it is now, the offset, the first song's hour and macOS's
/// permission, each a row that keeps its place whatever the input is. Its edits wait for the lock and the engine as every
/// page's do; Ask Again and the way to System Settings aren't edits, and work under the lock (Spec 10 §11).
struct TimecodePage: View {
    @ObservedObject var observer: SettingsObserver

    static let microphoneSettings = "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"

    var readsLTC = TimecodeSettingsPage.readsLTC

    private var page: TimecodeSettingsPage {
        TimecodeSettingsPage.make(clocks: observer.catalog?.clocks ?? Clocks(), status: observer.model.store.timecode, devices: observer.model.store.devices,
                                  readsLTC: readsLTC)
    }

    var body: some View {
        let page = self.page, locked = observer.editsDisabled, has = page.kind != .none
        let later = page.readsLTC ? nil : Strings.text(.settingsTimecodeLtcLater)
        SettingsRow(Strings.text(.settingsTimecodeInput), refusal: observer.refusals["timecode.input"] ?? (page.kind == .ltc ? later : nil)) {
            KitSegments(selection: Binding(get: { page.kind }, set: { choose($0) }), options: [
                (.none, Strings.text(.settingsTimecodeNone)), (.ltc, Strings.text(.settingsTimecodeLtc)), (.mtc, Strings.text(.settingsTimecodeMtc)),
            ], reasons: later.map { [.ltc: $0] } ?? [:]).frame(width: 210)
        }
        .disabled(locked)
        SettingsRow(Strings.text(page.asksMIDI ? .settingsTimecodeMidiSource : .settingsTimecodeAudioDevice)) {
            HStack(spacing: Kit.controlGap) {
                Picker("", selection: Binding(get: { page.device ?? "" }, set: { set(device: $0) })) {
                    if !has { Text(Strings.text(.settingsNone)).tag("") }
                    ForEach(page.devices, id: \.id) { Text($0.name).tag($0.id) }
                }.labelsHidden().frame(width: 260)
                if !page.asksMIDI {
                    dim(Strings.text(.settingsTimecodeChannel))
                    Picker("", selection: Binding(get: { page.channel ?? 0 }, set: { set(channel: $0) })) {
                        if page.channel == nil { Text("–").tag(0) }
                        ForEach(page.channelChoices, id: \.self) { Text("\($0)").tag($0) }
                    }.labelsHidden().frame(width: 72).accessibilityLabel(Strings.text(.settingsTimecodeChannel))
                }
            }
        }
        .disabled(locked || !has)
        SettingsRow(Strings.text(.settingsTimecodeSignal)) { signal(page) }
        SettingsRow(Strings.text(.settingsTimecodeOffset), refusal: observer.refusals["timecode.offsetMs"]) {
            HStack(spacing: Kit.controlGap) {
                number(page.offsetMs, "offsetMs")
                dim(Strings.text(.settingsTimecodeOffsetUnit))
            }
        }
        .disabled(locked || !has)
        SettingsRow(Strings.text(.settingsTimecodeFirstHour), refusal: observer.refusals["timecode.firstHour"]) {
            HStack(spacing: Kit.controlGap) {
                number(page.firstHour, "firstHour")
                dim(Strings.text(.settingsTimecodeFirstHourUnit))
            }
        }
        .disabled(locked)
        if page.readsLTC { SettingsRow(Strings.text(.settingsTimecodeMicrophone)) { microphone(page) } }
    }

    // MARK: - The rows

    /// "the signal as it is now, with its rate and, for LTC, its level": the readout's own words, its digits counted between
    /// the engine's events.
    @ViewBuilder private func signal(_ page: TimecodeSettingsPage) -> some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: observer.model.store.timecode.state != .running)) { _ in
            HStack(spacing: Kit.controlGap) {
                if let readout = observer.model.timecodeReadout {
                    let said = TimecodeWording.readout(readout.words)
                    if let digits = said.digits {
                        Text(digits).font(AppFonts.ui(.title, .semibold, digits: .tabular)).foregroundColor(Palette.ui(readout.isLit ? Palette.text : Palette.dimText))
                    }
                    if let words = said.words { dim(words) }
                    if let rate = readout.rate { dim(TimecodeWording.rate(rate)) }
                } else {
                    dim("–")
                }
                if let level = page.level, let db = page.levelDb {
                    ZStack(alignment: .leading) {
                        Capsule().fill(Palette.ui(Palette.strongPressed))
                        Capsule().fill(Palette.ui(Palette.outputting)).frame(width: 96 * level)
                    }
                    .frame(width: 96, height: 4).padding(.leading, 4).accessibilityHidden(true)
                    Text(Strings.text(.settingsTimecodeLevel, Int(db.rounded()).formatted().replacingOccurrences(of: "-", with: "−"))).font(AppFonts.ui(.body, digits: .tabular)).foregroundColor(Palette.ui(Palette.dimText))
                }
            }
            .frame(height: Kit.Height.regular)
        }
    }

    @ViewBuilder private func microphone(_ page: TimecodeSettingsPage) -> some View {
        HStack(spacing: Kit.controlGap) {
            switch page.microphone {
            case .notNeeded: dim(page.kind == .mtc ? Strings.text(.settingsTimecodeNotNeeded) : "–")
            case .notKnown: dim("–")
            case .allowed:
                Circle().fill(Palette.ui(Palette.outputting)).frame(width: 8, height: 8).accessibilityHidden(true)
                Text(Strings.text(.settingsTimecodeAllowed))
            case .notAllowed:
                RoundedRectangle(cornerRadius: 1.5).strokeBorder(Palette.ui(Palette.live), lineWidth: 1.5).frame(width: 8, height: 8).accessibilityHidden(true)
                Text(Strings.text(.settingsTimecodeNotAllowed))
                Button(Strings.text(.settingsTimecodeAskAgain)) { observer.model.askTimecode() }.disabled(observer.model.store.cannotSend != nil)
                Button(Strings.text(.settingsTimecodeSystemSettings)) {
                    if let url = URL(string: Self.microphoneSettings) { NSWorkspace.shared.open(url) }
                }
            }
        }
        .frame(height: Kit.Height.regular)
    }

    private func dim(_ words: String) -> some View { Text(words).foregroundColor(Palette.ui(Palette.dimText)) }

    private func number(_ value: Int, _ field: String) -> some View {
        SettingsField(text: String(value), width: 72, reset: observer.resets) { typed in
            observer.commit("timecode." + field, SettingsEdits.timecode(field, typed))
        }
    }

    // MARK: - The edits

    /// A kind chosen starts at its first device; with none of them on this Mac, the reason stands under the row.
    private func choose(_ kind: TimecodeSettingsPage.Kind) {
        guard kind != page.kind else { return }
        guard let input = TimecodeSettingsPage.input(kind, devices: observer.model.store.devices) else {
            return observer.refuse("timecode.input", Strings.text(kind == .ltc ? .settingsTimecodeNoAudio : .settingsTimecodeNoMidi))
        }
        send(input)
    }

    private func set(device id: String) {
        guard !id.isEmpty, id != page.device else { return }
        send(page.kind == .mtc ? .mtc(device: id) : .ltc(device: id, channel: 1))
    }

    private func set(channel: Int) {
        guard channel > 0, let device = page.device, channel != page.channel else { return }
        send(.ltc(device: device, channel: channel))
    }

    private func send(_ input: TimecodeInput?) {
        observer.commit("timecode.input", SettingsEdits.timecodeInput(input), asking: SettingsAskFirst.timecodeInput(facts: observer.facts))
    }
}
