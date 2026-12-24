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
