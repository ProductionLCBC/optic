// OApp — Spec 10 §6 and §7: what the pool's header and the cells say about imports and drops, and the selected item's details.

import Foundation
import OCore

/// The words for imports and drops, from the catalog.
@MainActor
public enum ImportWording {
    /// How far an import is, as the Mac's region writes a part of a whole: "42%".
    static func part(_ fraction: Double, locale: Locale) -> String {
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .percent
        formatter.maximumFractionDigits = 0
        let clamped = min(1, max(0, fraction))
        return formatter.string(from: NSNumber(value: clamped)) ?? "\(Int(clamped * 100))%"
    }

    /// Why what waited on an import wasn't sent (Spec 10 §6, §7).
    public static func notSent(_ why: NotSent) -> String {
        switch why {
        case .cueGone: return Strings.text(.dropCueGone)
        case .cueChanged(let channel): return Strings.text(.dropCueChanged, channel)
        // "the cell then says so ("Not sent: channel 2 changed while importing")".
        case .channelChanged(let channel): return Strings.text(.dropChannelChanged, channel)
        // "so the cell says to drop the file again."
        case .engineEnded: return Strings.text(.dropEngineEnded)
        }
    }

    // MARK: Converting (Spec 13 §8)

    /// "why at its end, "HDR, rotated"": a reason in words, inside a list. `codec`, when the format has a name, is said by
    /// it: "AV1".
    static func reason(_ reason: OptimizeReason, format: String? = nil) -> String {
        switch reason {
        case .hdr: return Strings.text(.reasonHdr)
        case .wideColor: return Strings.text(.reasonWideColor)
        case .rotated: return Strings.text(.reasonRotated)
        case .fields: return Strings.text(.reasonFields)
        case .pixels: return Strings.text(.reasonPixels)
        case .size: return Strings.text(.reasonSize)
        case .decoder: return Strings.text(.reasonDecoder)
        case .codec: return format.map { self.format($0) } ?? Strings.text(.reasonCodec)
        case .heavy: return Strings.text(.reasonHeavy)
        }
    }

    public static func reasons(_ reasons: [OptimizeReason], format: String? = nil) -> String {
        reasons.map { reason($0, format: format) }.joined(separator: ", ")
    }

    /// Spec 13 §8, "A tile's tag" — ""HDR", "Wide color", "Rotated", "Interlaced", "Stretched", "Over 4096" or "No decoder"".
    public static func tag(_ reason: OptimizeReason) -> String {
        switch reason {
        case .hdr: return Strings.text(.tagHdr)
        case .wideColor: return Strings.text(.tagWideColor)
        case .rotated: return Strings.text(.tagRotated)
        case .fields: return Strings.text(.tagInterlaced)
        case .pixels: return Strings.text(.tagStretched)
        case .size: return Strings.text(.tagOver4096)
        case .decoder: return Strings.text(.tagNoDecoder)
        // The query leaves these two out of an item's needs; said as a row says them if one ever comes.
        case .codec, .heavy: return self.reason(reason)
        }
    }

    /// What a tile's amber tag says, the first of these, with the rest in its tooltip and to VoiceOver: why it wouldn't play
    /// right here (Spec 13 §8), or how many of a set's songs are missing (§9).
    public static func marks(_ tile: PoolTile) -> [String] {
        if tile.missingSongs > 0 { return [Strings.counted(.poolSongsMissing, tile.missingSongs)] }
        return tile.needs.map { tag($0) }
    }

    /// The names people know the formats by, from the four characters the engine gives ("av01 video"). A format's name is
    /// the same in every language.
    private static let formats: [String: String] = [
        "av01": "AV1", "vp09": "VP9", "vp08": "VP8", "jpeg": "Motion JPEG", "mjpa": "Motion JPEG", "mjpb": "Motion JPEG", "mjpg": "Motion JPEG",
        "mp1v": "MPEG-1", "mp2v": "MPEG-2", "mp4v": "MPEG-4", "s263": "H.263", "h263": "H.263",
        "dvc ": "DV", "dvcp": "DV PAL", "dvh5": "DVCPRO HD", "dvh6": "DVCPRO HD", "dvhp": "DVCPRO HD", "dvhq": "DVCPRO HD", "dv5n": "DVCPRO50", "dv5p": "DVCPRO50",
        "avc1": "H.264", "avc3": "H.264", "hvc1": "HEVC", "hev1": "HEVC", "avdn": "DNxHD", "avdh": "DNxHR", "cfhd": "CineForm",
    ]

    /// "Project O can't play AV1": the engine's own words for a format that isn't in the table.
    public static func format(_ engine: String) -> String {
        formats[String(engine.lowercased().prefix(4))] ?? engine
    }

    /// Why Use the Original can't be pressed (Spec 13 §8).
    public static func cannotUseOriginal(_ why: MediaImports.CannotUseOriginal) -> String {
        switch why {
        case .unavailable(let unavailable): return UnavailableWording.sentence(for: unavailable)
        case .unplayable(let format): return Strings.text(.importCannotPlay, self.format(format))
        }
    }

    /// "about 14 s left": seconds under a minute, and whole minutes from there, counted up.
    static func left(_ seconds: Int) -> String {
        seconds < 60 ? Strings.text(.timeSeconds, "\(max(1, seconds))") : Strings.text(.importLeftMinutes, (seconds + 59) / 60)
    }

    /// "Baptism.mov: converting… 42%, about 14 s left"; "waiting to convert"; "converting… 42%, paused". A cell says the
    /// same words without the time left, which its width has no room for. Nil for any other state.
    static func conversion(_ name: String, _ state: ImportRow.State, withTimeLeft: Bool, locale: Locale) -> String? {
        switch state {
        case .waiting: return Strings.text(.importWaiting, name)
        case .converting(nil, _, _): return Strings.text(.importConvertingStart, name)
        case .converting(let progress?, _, true): return Strings.text(.importConvertingPaused, name, part(progress, locale: locale))
        case .converting(let progress?, let left?, false) where withTimeLeft:
            return Strings.text(.importConvertingLeft, name, part(progress, locale: locale), self.left(left))
        case .converting(let progress?, _, false): return Strings.text(.importConverting, name, part(progress, locale: locale))
        default: return nil
        }
    }

    /// The widest a conversion's words get while it runs, so its row keeps one shape from start to end.
    public static func widest(_ name: String) -> [String] {
        [Strings.text(.importWaiting, name), Strings.text(.importConvertingLeft, name, "100%", left(3540)), Strings.text(.importConvertingPaused, name, "100%")]
    }

    /// What a cue's cell or a strip's cell says about a drop. `compact`, on a cue drawn without its picture, leaves the
    /// file's name out, as an import's words do.
    public static func note(_ note: DropNote, compact: Bool = false, locale: Locale = .current) -> String {
        switch note {
        case .copying: return Strings.text(.dropCopying)
        case .importing(_, let progress):
            return progress.map { Strings.text(.dropImportingPart, part($0, locale: locale)) } ?? Strings.text(.dropImporting)
        case .converting(_, _, .waiting) where compact: return Strings.text(.dropWaiting)
        case .converting(_, _, .converting(let progress, _, let paused)) where compact:
            return Strings.text(paused ? .dropConvertingPaused : .dropConverting, part(progress ?? 0, locale: locale))
        // Spec 13 §8 — "the cell says the same words".
        case .converting(_, let name, let state): return conversion(name, state, withTimeLeft: false, locale: locale) ?? name
        case .ready(let name): return Strings.text(.dropReady, name)
        // "A refusal shows its reason and writes nothing."
        case .refused(let code): return Strings.text(.dropRefused, EditWording.rejection(code: code))
        case .copyFailed(let message): return Strings.text(.dropCopyFailed, message)
        case .notSent(let why): return notSent(why)
        // "the cell says to drop them on the pool": the sentence alone says what to do.
        case .cannot(.dropOnThePool): return EditWording.reason(.dropOnThePool)
        case .cannot(let reason): return EditWording.notice(.notSent(reason))
        }
    }

    /// How far a conversion is and nothing else, for a cell with no room for a word more.
    public static func share(_ note: DropNote, locale: Locale = .current) -> String? {
        guard case .converting(_, _, .converting(let progress?, _, _)) = note else { return nil }
        return part(progress, locale: locale)
    }

    /// One row of the pool header's jobs: "each file's progress and outcome".
    public static func row(_ row: ImportRow, locale: Locale = .current) -> String {
        switch row.state {
        case .copying: return Strings.text(.importCopying, row.name)
        case .importing(let progress):
            return progress.map { Strings.text(.importImportingPart, row.name, part($0, locale: locale)) } ?? Strings.text(.importImporting, row.name)
        case .waiting, .converting: return conversion(row.name, row.state, withTimeLeft: true, locale: locale) ?? row.name
        // Spec 13 §7 — an Optimize ends with the new file in the old one's place, whether it was made now or was there already.
        case .done where row.isOptimize: return Strings.text(.importOptimized, row.name)
        case .done(let known): return Strings.text(known ? .importKnown : .importImported, row.name)
        // Spec 13 §5 — "Baptism.mov: couldn't be converted, brought in as it is".
        case .notConverted: return Strings.text(.importNotConverted, row.name)
        case .setMade(let known): return Strings.text(known ? .importKnown : .importSetMade, row.name)
        case .refused("canceled"): return Strings.text(.importCanceled, row.name)
        case .refused(ImportRow.emptyFolder): return Strings.text(.importEmptyFolder, row.name)
        case .refused(let code):
            let why = code == "convertFailed" ? row.unplayable.map { Strings.text(.importCannotPlayOrConvert, format($0)) } : nil
            return Strings.text(row.isOptimize ? .importNotOptimized : .importRefused, row.name, why ?? EditWording.rejection(code: code))
        case .copyFailed(let message): return Strings.text(.importCopyFailed, row.name, message)
        case .engineAway: return Strings.text(.importEngineAway, row.name)
        case .notSent(let why): return Strings.text(.importNotSent, row.name, notSent(why))
        }
    }

    /// Spec 10 §7 — "showing the live red and "Goes live on 2 Foreground"
    /// meanwhile"; a file says "Goes live on 2 Foreground when imported".
    public static func goesLive(channel: Int, label: String, whenImported: Bool) -> String {
        Strings.text(whenImported ? .dropGoesLiveImported : .dropGoesLive, channel, label)
    }

    /// What a strip cell says while a drag is held over it, or nil when it would take nothing.
    public static func hover(_ plan: DropPlan, label: String) -> String? {
        switch plan {
        case .live(_, let channel): return goesLive(channel: channel, label: label, whenImported: false)
        case .importLive(_, let channel): return goesLive(channel: channel, label: label, whenImported: true)
        default: return nil
        }
    }

    /// Spec 10 §6, "Single click selects and shows the item's size,
    /// duration, codec, sound and alpha, and its defaults, in the header."
    public static func details(_ item: MediaItem, locale: Locale = .current) -> String {
        let entry = item.entry
        var parts = [MediaPool.name(of: entry)]
        // Spec 13 §9 — a set's: "12 songs", its length and its crossfade.
        if entry.kind == .audioSet { parts.append(Strings.counted(.poolSongs, entry.tracks?.count ?? 0)) }
        // Pixels are written plain: 1920, never 1,920.
        if let width = entry.width, let height = entry.height { parts.append(Strings.text(.poolDetailsSize, String(width), String(height))) }
        if let duration = entry.durationMs { parts.append(TimeText.clock(ms: duration)) }
        if let codec = entry.codec, !codec.isEmpty { parts.append(codec) }
        if entry.kind == .audioSet {
            parts.append(Strings.text(.poolDetailsCrossfade, seconds(entry.crossfadeMs ?? AudioSet.defaultCrossfadeMs, locale: locale)))
        } else if entry.hasAudio {
            parts.append(Strings.text(.poolDetailsSound))
        }
        if entry.hasAlpha { parts.append(Strings.text(.poolDetailsAlpha)) }
        parts += conversionDetails(item, locale: locale)
        let defaults = entry.defaults
        if defaults.trimInMs != nil || defaults.trimOutMs != nil { parts.append(Strings.text(.poolDetailsTrim)) }
        if defaults.loop { parts.append(Strings.text(.poolDetailsLoop)) }
        if let gain = defaults.gain {
            let formatter = NumberFormatter()
            formatter.locale = locale
            formatter.maximumFractionDigits = 1
            formatter.positivePrefix = formatter.plusSign
            parts.append(Strings.text(.poolDetailsGain, formatter.string(from: NSNumber(value: gain)) ?? "\(gain)"))
        }
        if let grade = defaults.grade { parts.append(Strings.text(.poolDetailsGrade, grade)) }
        if let sync = defaults.syncOffsetMs { parts.append(Strings.text(.poolDetailsSync, sync)) }
        if let channel = defaults.defaultChannel { parts.append(Strings.text(.poolDetailsChannel, channel)) }
        return parts.joined(separator: " · ")
    }

    /// Spec 13 §8 — "The selected item's details gain "converted from HDR, rotated"; and, for any item whose sound and
    /// picture end more than half a second apart, "sound ends 0.8 s before the picture" or "after the picture". On a
    /// converted item with over half a second of silence added: "sound ended 0.8 s before the picture, silence added"."
    private static func conversionDetails(_ item: MediaItem, locale: Locale) -> [String] {
        var parts: [String] = []
        if let optimized = item.entry.optimized {
            // What was done to it for its size alone changed nothing that shows; a list of the rest says what it was.
            let reasons = optimized.known.filter { $0 != .heavy && $0 != .codec }
            parts.append(reasons.isEmpty ? Strings.text(.poolDetailsConverted) : Strings.text(.poolDetailsConvertedFrom, self.reasons(reasons)))
        }
        if let silence = item.entry.optimized?.silenceMs, silence > 500 {
            parts.append(Strings.text(.poolDetailsSilence, seconds(silence, locale: locale)))
        } else if let sound = item.soundEndMs, let picture = item.pictureEndMs, abs(sound - picture) > 500 {
            parts.append(Strings.text(sound < picture ? .poolDetailsSoundBefore : .poolDetailsSoundAfter, seconds(abs(sound - picture), locale: locale)))
        }
        return parts
    }

    /// Seconds to a tenth, as the Mac's region writes them: "0.8", "4".
    static func seconds(_ ms: Int, locale: Locale) -> String {
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 1
        return formatter.string(from: NSNumber(value: Double(ms) / 1000)) ?? "\(Double(ms) / 1000)"
    }
}
