// OCore — Spec 13 §9, an audio set as a write takes it.

/// Spec 13 §9, How it plays — "A write takes the set as it is then: its songs,
/// their order, trims and gains, and the crossfade. Editing the set changes
/// the next write, never what is playing." A value, so what a channel plays
/// is its own copy; made too for the set's length in the `media` query.
public struct AudioSet: Equatable, Sendable {
    /// One song of it, as its item had it.
    public struct Song: Equatable, Sendable {
        /// The item the track resolved to: "Each file is found by its id when its turn comes".
        public var ref: String
        /// Its name, for "Ocean · 3 of 12".
        public var label: String
        public var inMs: Int
        public var outMs: Int
        /// The song's own gain in dB; "Each song's gain, the set's and the channel's add, in dB".
        public var gain: Double

        public init(ref: String, label: String, inMs: Int, outMs: Int, gain: Double) {
            self.ref = ref
            self.label = label
            self.inMs = inMs
            self.outMs = outMs
            self.gain = gain
        }
    }

    /// Spec 13 §9 — "0 to 15,000, 4,000 at first".
    public static let defaultCrossfadeMs = 4000
    public static let crossfadeRange = 0...15_000

    public var songs: [Song]
    /// The tracks that don't play now, as the set names them: "the set's tile says "1 missing"".
    public var leftOut: [String]
    public var timeline: AudioSetTimeline

    /// Spec 13 §9 — the set `entry` is, from the indexes and what is there
    /// now: "A song that is missing, or that a replace turned into something
    /// that isn't sound, is left out", and one with no length to place.
    public init(_ entry: MediaEntry, library: MediaIndex, machine: MediaLocalIndex?, isPresent: (MediaResolution) -> Bool) {
        var songs: [Song] = []
        var leftOut: [String] = []
        for track in entry.tracks ?? [] {
            guard let song = MediaResolver.song(track, library: library, machine: machine, isPresent: isPresent)?.entry,
                  let duration = song.durationMs else {
                leftOut.append(track)
                continue
            }
            let inMs = max(0, song.defaults.trimInMs ?? 0)
            let outMs = min(duration, song.defaults.trimOutMs ?? duration)
            guard outMs > inMs else {
                leftOut.append(track)
                continue
            }
            songs.append(Song(ref: song.id, label: song.fileTitle, inMs: inMs, outMs: outMs, gain: song.defaults.gain ?? 0))
        }
        self.songs = songs
        self.leftOut = leftOut
        timeline = AudioSetTimeline(lengthsMs: songs.map { $0.outMs - $0.inMs }, crossfadeMs: entry.crossfadeMs ?? Self.defaultCrossfadeMs)
    }

    /// Spec 13 §9 — "`durationMs` is null on disk. The engine works it out":
    /// the set's length with its own end action, nil while nothing of it plays.
    public func durationMs(loops: Bool) -> Int? {
        songs.isEmpty ? nil : timeline.lengthMs(loops: loops)
    }
}

extension MediaEntry {
    /// Spec 13 §9 — a song's name on the strip: its file's name without the
    /// extension (the plan's reading); a set's own name; the start of the id
    /// where there is neither.
    public var fileTitle: String {
        if let name { return name }
        guard let last = path.split(separator: "/").last, !last.isEmpty else { return String(id.prefix(19)) }
        return MediaImport.split(String(last)).0
    }
}
