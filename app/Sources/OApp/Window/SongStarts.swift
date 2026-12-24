// OApp — Spec 12 §4 and §7: where a playlist's songs start in timecode, and Timecode Start…, which sets one.

import Foundation
import OCore

/// Spec 10 §3, the `timecodeStarts` query — one song of a playlist: whether it uses timecode, its start, where that comes
/// from, the list's own start, and the hour its place gives it.
public struct SongStart: Equatable, Sendable {
    public var uses: Bool
    /// Nil for an item whose list is missing.
    public var start: TimecodeStart?
    public var list: TimecodeStart?
    public var hour: Int?

    public init(uses: Bool, start: TimecodeStart? = nil, list: TimecodeStart? = nil, hour: Int? = nil) {
        self.uses = uses
        self.start = start
        self.list = list
        self.hour = hour
    }

    /// The answer's songs, by their item's uuid.
    public static func all(answer: [String: JSONValue]) -> [String: SongStart] {
        func start(_ value: JSONValue?) -> TimecodeStart? { value.flatMap { try? JSONCoding.decode(TimecodeStart.self, from: $0) } }
        var songs: [String: SongStart] = [:]
        for value in answer.items("starts") ?? [] {
            guard let members = value.objectValue, let item = members.text("item") else { continue }
            songs[item] = SongStart(uses: members.flag("uses") ?? false, start: start(members["start"]), list: start(members["list"]), hour: members.integer("hour"))
        }
        return songs
    }
}

/// Spec 12 §7 — "**A song's start** is set in Timecode Start…, in a playlist item's menu and in a list's menu in the
/// Library: a field whose placeholder is what it would be otherwise ("Hour 2, by its place", or "05:00:00:00, the song's
/// own"), and Clear."
public struct SongStartForm: Equatable, Sendable {
    public enum Place: Equatable, Sendable {
        case item(UUID, playlist: UUID)
        case list(uuid: String, number: Int)
    }

    /// What the start would be with none typed here.
    public enum Otherwise: Equatable, Sendable {
        case hour(Int)
        case songsOwn(TimecodeStart)
        /// A list's, whose hour depends on the playlist it is in.
        case place
    }

    public let place: Place
    /// The one set here now.
    public let own: TimecodeStart?
    public let otherwise: Otherwise
    public var typed: String

    public init(place: Place, own: TimecodeStart?, otherwise: Otherwise) {
        self.place = place
        self.own = own
        self.otherwise = otherwise
        typed = own?.tc ?? ""
    }

    private var text: String { typed.trimmingCharacters(in: .whitespaces) }

    /// Whether what is typed can't be read as a timecode: Set is disabled and the form says how one is written.
    public var isWrong: Bool { !text.isEmpty && TimecodeEntry.label(text) == nil }
    /// Whether something is typed, and the form says what the start would be without it.
    public var saysOtherwise: Bool { !text.isEmpty && !isWrong }

    /// What Set sends: the start typed, holding the rate "being read when it was typed" (Spec 12 §4), or none when the
    /// field was emptied. The same start again is sent only when another rate is coming in now, which is how one typed at
    /// the wrong rate is put right. Nil when there is nothing to send.
    public func set(comingIn rate: TimecodeRate?) -> Sending? {
        if text.isEmpty { return clear() }
        guard let start = TimecodeEntry.start(text, comingIn: rate) else { return nil }
        if start.tc == own?.tc, rate == nil || rate == own?.typedRate { return nil }
        return Edits.timecodeStart(start, at: place)
    }

    /// "and Clear": nil when none is set.
    public func clear() -> Sending? {
        own == nil ? nil : Edits.timecodeStart(nil, at: place)
    }
}

extension Edits {
    /// Spec 12 §6 — "`edit list 42 timeline.start {…}`, `edit playlist P item I timecodeStart {…}`"; "`null` clears each".
    public static func timecodeStart(_ start: TimecodeStart?, at place: SongStartForm.Place) -> Sending {
        let value = start.flatMap { try? JSONCoding.encode($0) } ?? .null
        switch place {
        case .item(let item, let playlist):
            return Sending([.edit(EditCommand(.item(playlist: playlist, item: item), .set(path: "timecodeStart", value: value)))])
        case .list(_, let number):
            return Sending([.edit(EditCommand(.list(number), .set(path: "timeline.start", value: value)))])
        }
    }
}

extension ShowModel {
    /// The rate coming in now, which a start or a file's timecode typed now holds (Spec 12 §4); nil with none coming in.
    public var timecodeRateComingIn: TimecodeRate? {
        store.timecode.on && store.timecode.state == .running ? store.timecode.rate : nil
    }

    /// Timecode Start… on a playlist's item: the engine says what the start is and what it would be otherwise.
    public func timecodeStart(item: String, in playlist: String, then show: @escaping @MainActor (SongStartForm) -> Void) {
        ask(.query("timecodeStarts", ["playlist": .string(playlist)])) { [weak self] answer in
            guard let answer, let entry = self?.store.catalog?.playlist(uuid: playlist)?.playlist,
                  let kept = entry.items.first(where: { $0.uuid.uuidString.lowercased() == item }), let song = SongStart.all(answer: answer)[item] else { return }
            show(SongStartForm(place: .item(kept.uuid, playlist: entry.uuid), own: kept.timecodeStart,
                               otherwise: song.list.map(SongStartForm.Otherwise.songsOwn) ?? song.hour.map(SongStartForm.Otherwise.hour) ?? .place))
        }
    }

    /// Timecode Start… on a list in the Library: its own start, from the list the app holds or asks for.
    public func timecodeStart(list uuid: String, then show: @escaping @MainActor (SongStartForm) -> Void) {
        guard let number = store.catalog?.list(uuid: uuid)?.number else { return }
        let form: @MainActor (ListDocument) -> Void = { show(SongStartForm(place: .list(uuid: uuid, number: number), own: $0.list.timecodeStart, otherwise: .place)) }
        if let held = store.lists[uuid] { return form(held) }
        ask(.query("list", ["listUuid": .string(uuid)])) { answer in
            if let list = answer.flatMap(ListDocument.init(answer:)) { form(list) }
        }
    }

    /// Set and Clear. Answers why it couldn't be sent, or nil when it went or there was nothing to send.
    public func set(_ sending: Sending?, for place: SongStartForm.Place) -> CannotEdit? {
        guard let sending else { return nil }
        switch place {
        case .item: return commit(sending, master: false, at: .left)
        case .list(let uuid, _):
            guard let list = store.catalog?.list(uuid: uuid) else { return .missing }
            if let cannot = Menus.cannotEdit(list: list, cannotEditMasters: cannotEditMasters) { return cannot }
            return commit(sending, master: true, at: .left)
        }
    }
}

extension TimecodeWording {
    /// The field's placeholder: "Hour 2, by its place", or "05:00:00:00, the song's own".
    public static func placeholder(_ otherwise: SongStartForm.Otherwise) -> String {
        switch otherwise {
        case .hour(let hour): return Strings.text(.startByHour, hour)
        case .songsOwn(let start): return Strings.text(.startSongsOwn, start.tc)
        case .place: return Strings.text(.startByPlace)
        }
    }

    /// The line under what is typed: what the start would be without it, or how a timecode is written.
    public static func line(_ form: SongStartForm) -> String? {
        if form.isWrong { return Strings.text(.startWrong) }
        guard form.saysOtherwise else { return nil }
        switch form.otherwise {
        case .hour(let hour): return Strings.text(.startWithoutHour, hour)
        case .songsOwn(let start): return Strings.text(.startWithoutSongsOwn, start.tc)
        case .place: return Strings.text(.startWithoutPlace)
        }
    }
}
