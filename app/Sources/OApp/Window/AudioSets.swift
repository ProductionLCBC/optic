// OApp — Spec 13 §9, audio sets in the app: a set's songs among the pool's items, and Edit Set…'s draft.

import Foundation
import OCore

/// Spec 13 §9 — a set's songs, looked up among the pool's items as the engine finds them: a replaced one leads to what
/// replaced it, and "A song that is missing, or that a replace turned into something that isn't sound, is left out".
public struct SongLookup {
    private let items: [String: MediaItem]

    public init(_ media: [MediaItem]) {
        items = Dictionary(media.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// The item a track names now, there or not.
    public func item(_ track: String) -> MediaItem? {
        guard let item = items[track] else { return nil }
        return item.replacedBy.flatMap { items[$0] } ?? item
    }

    /// The item a track plays, or nil where it is left out: missing, deleted, not sound, or with no length to place
    /// (G-256).
    public func playing(_ track: String) -> MediaItem? {
        guard let item = item(track), !item.isMissing, !item.isDeleted, item.entry.kind == .audio, lengthMs(of: item) != nil else { return nil }
        return item
    }

    /// How long a song plays, from its own In to its own Out; nil when that is nothing.
    public func lengthMs(of item: MediaItem) -> Int? {
        guard let duration = item.entry.durationMs else { return nil }
        let start = max(0, item.entry.defaults.trimInMs ?? 0), end = min(duration, item.entry.defaults.trimOutMs ?? duration)
        return end > start ? end - start : nil
    }

    /// Spec 13 §9 — the set's length: "with Loop, it runs to where the first song starts again". Nil while nothing plays.
    public func lengthMs(of tracks: [String], crossfadeMs: Int, loops: Bool) -> Int? {
        let lengths = tracks.compactMap { playing($0).flatMap(lengthMs) }
        return lengths.isEmpty ? nil : AudioSetTimeline(lengthsMs: lengths, crossfadeMs: crossfadeMs).lengthMs(loops: loops)
    }
}

/// Spec 13 §9, "Editing one" — "Edit Set… ...: its name; its songs, each with its place and length, dragged into order, taken
/// out with −, added with the + row ...; the crossfade; At the end; gain; and the drop channel, with the set's length at the
/// foot. Save waits for a name and a song, and sends what changed as one group ... All are undone as one step." The panel's
/// contents before any view: a new set's, or one's of the library as it was when the panel opened.
public struct SetDraft: Equatable, Sendable {
    /// The set edited; nil for a new one.
    public let id: String?
    public var name: String
    /// The songs in the order they play, as the set names them.
    public private(set) var songs: [String]
    public var crossfadeMs: Int
    public var end: EndBehavior
    public var gain: Double?
    public var channel: Int?
    /// The names of songs just imported, until the pool lists them.
    public private(set) var names: [String: String] = [:]
    private let was: MediaEntry?

    /// A new one: "Loop, which a new set has (choice OP-10)", its crossfade "4,000 at first".
    public init(songs: [String] = []) {
        id = nil
        name = ""
        self.songs = songs
        crossfadeMs = AudioSet.defaultCrossfadeMs
        end = .loop
        was = nil
    }

    /// The set as it is now.
    public init(_ entry: MediaEntry) {
        id = entry.id
        name = entry.name ?? ""
        songs = entry.tracks ?? []
        crossfadeMs = entry.crossfadeMs ?? AudioSet.defaultCrossfadeMs
        end = Self.end(of: entry.defaults)
        gain = entry.defaults.gain
        channel = entry.defaults.defaultChannel
        was = entry
    }

    private static func end(of defaults: MediaDefaults) -> EndBehavior {
        defaults.loop ? .loop : (defaults.end?.action == .clear ? .clear : .hold)
    }

    // MARK: Its songs

    /// Adds songs before the one at `index`, or at the end. The same one may be in the list twice.
    public mutating func add(_ ids: [String], at index: Int? = nil, name: String? = nil) {
        songs.insert(contentsOf: ids, at: min(songs.count, max(0, index ?? songs.count)))
        if let name { for id in ids { names[id] = name } }
    }

    public mutating func remove(at index: Int) {
        if songs.indices.contains(index) { songs.remove(at: index) }
    }

    /// Moves a song so it stands before the one now at `slot` (`songs.count` for the end). Says whether that moved it.
    @discardableResult
    public mutating func move(from index: Int, toSlot slot: Int) -> Bool {
        guard songs.indices.contains(index), (0...songs.count).contains(slot), slot != index, slot != index + 1 else { return false }
        let song = songs.remove(at: index)
        songs.insert(song, at: slot > index ? slot - 1 : slot)
        return true
    }

    /// One of its rows: "each with its place and length", and whether it plays.
    public struct Row: Equatable, Sendable {
        public var name: String
        public var lengthMs: Int?
        public var isMissing: Bool
    }

    public func rows(_ media: [MediaItem]) -> [Row] {
        let lookup = SongLookup(media)
        return songs.map { track in
            let item = lookup.item(track), plays = lookup.playing(track)
            // One that has just come in isn't missing: the pool hasn't been read since.
            return Row(name: item?.entry.fileTitle ?? names[track] ?? String(track.prefix(19)), lengthMs: (plays ?? item).flatMap(lookup.lengthMs),
                       isMissing: plays == nil && !(item == nil && names[track] != nil))
        }
    }

    /// "with the set's length at the foot"; nil while nothing of it plays.
    public func lengthMs(_ media: [MediaItem]) -> Int? {
        SongLookup(media).lengthMs(of: songs, crossfadeMs: crossfadeMs, loops: end == .loop)
    }

    // MARK: Save

    public enum Refusal: Error, Equatable, Sendable {
        case noName, noSong, crossfade, gain
    }

    /// The gains a set may have, as an item's default gain may (Spec 2 §8: ±60 dB).
    public static let gainRange = -60.0...60.0

    /// "Save waits for a name and a song (corrected 2026-12-23)": why it can't be saved as it stands.
    public var refusal: Refusal? {
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .noName }
        if songs.isEmpty { return .noSong }
        if !AudioSet.crossfadeRange.contains(crossfadeMs) { return .crossfade }
        if let gain, !Self.gainRange.contains(gain) { return .gain }
        return nil
    }

    /// What Save sends: a new set's one `edit media create`, or "what changed as one group: `edit media set:… name
    /// "Walk-in"`, `edit media set:… tracks […]`, `edit media set:… crossfadeMs 4000` and its `defaults`". Nil when nothing
    /// changed, or it can't be saved.
    public var sending: Sending? {
        guard refusal == nil else { return nil }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let id, let was else {
            var defaults: [String: JSONValue] = ["loop": .bool(end == .loop)]
            if end == .clear { defaults["end"] = .object(["action": .string("clear")]) }
            if let gain { defaults["gain"] = .number(gain) }
            if let channel { defaults["defaultChannel"] = .number(Double(channel)) }
            return Edits.newSet(name: name, songs: songs, crossfadeMs: crossfadeMs, defaults: defaults)
        }
        var commands: [Command] = []
        func set(_ path: String, _ value: JSONValue) { commands += Edits.media(id, path: path, value: value).commands }
        if name != was.name { set("name", .string(name)) }
        if songs != was.tracks ?? [] { set("tracks", .array(songs.map(JSONValue.string))) }
        if crossfadeMs != was.crossfadeMs ?? AudioSet.defaultCrossfadeMs { set("crossfadeMs", .number(Double(crossfadeMs))) }
        if end != Self.end(of: was.defaults) {
            // The loop, then the end action it wins over (Spec 3 §4): Hold is none, and Clear keeps nothing of an old one.
            if was.defaults.loop != (end == .loop) { set("defaults.loop", .bool(end == .loop)) }
            if end == .clear { set("defaults.end", .object(["action": .string("clear")])) } else if was.defaults.end != nil { set("defaults.end", .null) }
        }
        if gain != was.defaults.gain { set("defaults.gain", gain.map(JSONValue.number) ?? .null) }
        if channel != was.defaults.defaultChannel { set("defaults.defaultChannel", channel.map { .number(Double($0)) } ?? .null) }
        return commands.isEmpty ? nil : Sending(commands)
    }
}

extension ShowModel {
    // MARK: - Optimize (Spec 13 §7)

    /// "Optimize is in every video's menu": `media optimize HASH`. Its job shows as every job does.
    public func optimize(media id: String) {
        guard Menus.cannotOptimize(id, media: store.media, cannotEditMasters: cannotEditMasters, cannotEditMachine: cannotEditMachine) == nil else { return }
        edit(Sending([.media(.optimize(id: id))]), at: .pool)
    }

    // MARK: - Audio sets (Spec 13 §9)

    /// A set as its editor opens on it, or nil for one that is gone.
    public func draft(ofSet id: String) -> SetDraft? {
        store.media.first { $0.id == id && $0.entry.kind == .audioSet && !$0.isDeleted }.map { SetDraft($0.entry) }
    }

    /// "Add to Set ▸, with each set": the song goes at the set's end.
    public func add(song: String, toSet id: String) {
        guard var draft = draft(ofSet: id), let set = store.media.first(where: { $0.id == id }) else { return }
        if let cannot = cannotEdit(media: id) ?? Menus.cannotJoin(song: song, set: set, media: store.media) { return say(.notSent(cannot), at: .pool) }
        draft.add([song])
        if let sending = draft.sending { edit(sending, at: .pool) }
    }

    /// Why a song can't go in the set a draft is of: a library set never names one that only this machine has.
    public func cannotAdd(song: String, to draft: SetDraft) -> CannotEdit? {
        guard let id = draft.id, let set = store.media.first(where: { $0.id == id }) else { return nil }
        return Menus.cannotJoin(song: song, set: set, media: store.media)
    }

    /// Why a set can't be saved now, or made: the lock, the engine away, or a library this Mac doesn't write.
    public func cannotSave(_ draft: SetDraft) -> CannotEdit? {
        guard let id = draft.id else { return cannotEditMachine.map(CannotEdit.unavailable) }
        return cannotEdit(media: id)
    }

    /// Save: one group, so one Undo takes it back.
    public func save(_ draft: SetDraft) -> CannotEdit? {
        if let cannot = cannotSave(draft) { return cannot }
        let isMaster = draft.id.map { id in store.media.first { $0.id == id }?.index == "library" } ?? false
        return commit(draft.sending, master: isMaster, at: .pool)
    }
}
