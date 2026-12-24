// OCore — Spec 12 §4, **A song's start**: the item's, else the list's, else the hour its place gives it.

import Foundation

/// Spec 12 §4 — "**A song's start** is the first of these that is set: 1.
/// The playlist item's `timecodeStart` ... 2. The list's own, `timeline.start`
/// ... 3. **Its slot**: the first song that uses timecode starts at this Mac's
/// first hour ..., the second at the hour after, and so on, hour 0 after 23."
public struct TimecodeSongs: Sendable {
    let library: Library
    let machine: Machine
    /// Whether any item's own defaults follow the song: with none, a write that doesn't say so itself can't.
    private let someItemFollows: Bool

    public init(library: Library, machine: Machine) {
        self.library = library
        self.machine = machine
        func follows(_ entry: MediaEntry) -> Bool {
            if case .song? = entry.defaults.timecode?.follow { return true }
            return false
        }
        someItemFollows = library.mediaIndex.entries.contains(where: follows) || machine.mediaLocal.entries.contains(where: follows)
    }

    /// Spec 12 §4 — where a start comes from.
    public enum Origin: String, Equatable, Sendable {
        case item, list, place
    }

    // MARK: - Which songs use timecode

    /// Spec 12 §4 — "A song uses timecode when any of its cues writes a file
    /// that follows the song, whether or not its start is typed, so typing one
    /// start never moves the others." The commands of a macro a cue runs count
    /// as the cue's own (Adam, 2026-12-23), whatever its guards say.
    public func usesTimecode(_ list: List) -> Bool {
        list.cues.contains { cue in cue.commands.contains { followsSong($0.command, levels: MacroCalls.maxDepth) } }
    }

    private func followsSong(_ command: Command, levels: Int) -> Bool {
        switch command {
        case .channelWrite(let write):
            guard case .media(let media) = write.content else { return false }
            // The write's own word first: most say nothing, and finding an item costs more than reading every command.
            if let own = media.timecode?.follow {
                guard case .song = own else { return false }
            } else if !someItemFollows {
                return false
            }
            let entry = MediaResolver.resolve(media.ref, library: library, machine: machine)?.entry
            guard case .song? = Self.follow(media, item: entry) else { return false }
            return true
        case .macro(let number):
            guard levels > 0, let macro = MacroCalls.macro(number, library: library, machine: machine) else { return false }
            return macro.commands.contains { followsSong($0.command, levels: levels - 1) }
        default:
            return false
        }
    }

    /// Spec 12 §4 — what a write follows: its own `follow`, else the item's,
    /// else nothing. "Stills, text, audio sets and missing files don't follow"
    /// (§5): a video and a sound do, and an item no index describes is taken at
    /// the write's word.
    static func follow(_ media: MediaContent, item: MediaEntry?) -> TimecodeFollow? {
        if let kind = item?.kind, kind != .video, kind != .audio { return nil }
        guard let follow = media.timecode?.follow ?? item?.defaults.timecode?.follow, follow.follows else { return nil }
        return follow
    }

    /// Spec 12 §4 — what it does when timecode stops: the write's own, else
    /// the item's; "one that follows and names no `stop` plays on (choice TC-4)".
    static func stop(_ media: MediaContent, item: MediaEntry?) -> TimecodeStop {
        media.timecode?.stop ?? item?.defaults.timecode?.stop ?? .play
    }

    // MARK: - Starts

    /// Spec 12 §4 — the start of `list`, at an item that may have one of its
    /// own, and with neither at the `hour` its place gives it; "A list fired
    /// from the library has no slot, and starts at the first hour unless it has
    /// a start of its own".
    func start(of list: List, itemStart: TimecodeStart?, hour: @autoclosure () -> Int) -> TimecodeStart {
        if let own = itemStart, own.label != nil { return own }
        if let own = list.timecodeStart, own.label != nil { return own }
        return Self.start(hour: hour())
    }

    /// The hours the songs of `playlist` have by their places, by item (`ProjectionContext.songHours`).
    public func hours(of playlist: Playlist) -> [UUID: Int] {
        var used = 0
        var out: [UUID: Int] = [:]
        for item in playlist.items {
            guard let list = CueAddressing.list(for: item.kind, library: library, machine: machine) else { continue }
            out[item.uuid] = hour(used: used)
            if usesTimecode(list) { used += 1 }
        }
        return out
    }

    /// Spec 12 §4 — the hour a song's place gives it: this Mac's first, and
    /// one more for each song before it that uses timecode. "over headers, a
    /// missing list, a song that uses no timecode and one whose start is typed" (§11).
    func hour(after items: ArraySlice<PlaylistItem>) -> Int {
        let used = items.reduce(0) { count, item in
            guard let list = CueAddressing.list(for: item.kind, library: library, machine: machine), usesTimecode(list) else { return count }
            return count + 1
        }
        return hour(used: used)
    }

    /// "and so on, hour 0 after 23".
    private func hour(used: Int) -> Int {
        (((machine.clocks.timecode.firstHour + used) % 24) + 24) % 24
    }

    static func start(hour: Int) -> TimecodeStart {
        TimecodeStart(tc: (hour < 10 ? "0" : "") + "\(hour):00:00:00")
    }

    /// Spec 10 §3, the `timecodeStarts` query — one song of a playlist.
    public struct Song: Equatable, Sendable {
        public var item: UUID
        public var uses: Bool
        /// None when the item's list is missing.
        public var start: TimecodeStart?
        public var from: Origin?
        /// The list's own start.
        public var list: TimecodeStart?
        /// The hour its place gives it, whatever start is typed.
        public var hour: Int?
    }

    /// Spec 10 §3, `timecodeStarts` — "where each of its songs starts in
    /// timecode, one entry an item but the headers, in order (Spec 12 §4)".
    public func songs(of playlist: Playlist) -> [Song] {
        var used = 0
        var out: [Song] = []
        for item in playlist.items {
            if case .header = item.kind { continue }
            guard let list = CueAddressing.list(for: item.kind, library: library, machine: machine) else {
                out.append(Song(item: item.uuid, uses: false))
                continue
            }
            let hour = hour(used: used)
            let uses = usesTimecode(list)
            let own = item.timecodeStart.flatMap { $0.label != nil ? $0 : nil }, lists = list.timecodeStart.flatMap { $0.label != nil ? $0 : nil }
            out.append(Song(item: item.uuid, uses: uses, start: own ?? lists ?? Self.start(hour: hour),
                            from: own != nil ? .item : lists != nil ? .list : .place, list: lists, hour: hour))
            if uses { used += 1 }
        }
        return out
    }
}

extension Fold {
    /// Spec 3 §4, Timecode — "its start is worked out as the write lands: from
    /// the item and list of the cue being fired, which the pointer doesn't name
    /// until the cue's commands have run (§5), or from the pointer's for a write
    /// no cue makes." With nothing live, "the first hour" (Spec 12 §4).
    func songStart() -> TimecodeStart {
        let list: List, playlist: Playlist?, item: Int?
        if let firing {
            (list, playlist, item) = (firing.list, firing.playlist, firing.item)
        } else if case .placed(let place) = placer.placement(of: state.pointer) {
            (list, playlist, item) = (place.list, place.playlist, place.itemPosition)
        } else {
            return TimecodeSongs.start(hour: context.machine.clocks.timecode.firstHour)
        }
        let songs = TimecodeSongs(library: context.library, machine: context.machine)
        guard let playlist else { return songs.start(of: list, itemStart: nil, hour: songs.hour(after: [])) }
        guard let item, item >= 1, item <= playlist.items.count else {
            // The item is gone from the playlist and its song finishes first (Spec 7 §4): its hour is the one of its place.
            return songs.start(of: list, itemStart: nil, hour: songs.hour(after: goneItemsBefore(playlist)))
        }
        let own = playlist.items[item - 1]
        return songs.start(of: list, itemStart: own.timecodeStart, hour: context.songHours?[own.uuid] ?? songs.hour(after: playlist.items[..<(item - 1)]))
    }

    /// The items before the live item's place, once the item itself is gone.
    private func goneItemsBefore(_ playlist: Playlist) -> ArraySlice<PlaylistItem> {
        guard case .placed(let place) = placer.placement(of: state.pointer), case .after(let position)? = place.item,
              position <= playlist.items.count else { return [] }
        return playlist.items[..<position]
    }

    /// Spec 3 §4, Timecode — "On a machine with a timecode input the instance
    /// takes the expression's `timecode`, each of its two parts falling back to
    /// the item's". Nil where there is no input, or it doesn't follow.
    func mediaTimecode(_ media: MediaContent, item: MediaEntry?) -> MediaTimecode? {
        guard context.machine.timecodeInput != nil, let follow = TimecodeSongs.follow(media, item: item) else { return nil }
        let stop = TimecodeSongs.stop(media, item: item)
        switch follow {
        case .off: return nil
        case .at(let start): return start.label == nil ? nil : MediaTimecode(start: start, stop: stop)
        case .song(let offsetMs): return MediaTimecode(start: songStart(), offsetMs: offsetMs, stop: stop)
        }
    }
}
