// OCore — Spec 13 §9, an audio set's timeline, counted in whole samples.

/// Spec 13 §9, How it plays — "From there it is one long sound. Its timeline.
/// Each song runs from its own In to its own Out, and starts one crossfade
/// before the last one ends, or half of the shorter of the two when that is
/// less. The first starts at 0. Each is cut or filled to the length the index
/// gives it, to the sample, so the timeline and the sound never drift apart."
///
/// Pure arithmetic over the songs' lengths: where each starts, what sounds at
/// a sample and how far through its fade it is, which song is playing, and
/// where `skip` and `back` go. The engine reads the files and mixes them as
/// this says; the gain a fade gives, "a quarter of a sine", is the engine's.
public struct AudioSetTimeline: Equatable, Sendable {
    /// Spec 4 §11 — every sound is 48 kHz by the time it is mixed.
    public static let samplesPerMs = 48
    /// Spec 13 §9, `back` — "More than three seconds into a song".
    static let backSamples = 3000 * samplesPerMs

    /// Each song's length.
    public let lengths: [Int]
    /// Where each song starts in the pass; the first at 0.
    public let starts: [Int]
    /// How long each song and the next sound together, the last one's with
    /// the first song of the next pass.
    public let overlaps: [Int]

    /// The longest a song counts as, eleven days: past any sound there is, and
    /// far enough inside a whole number that no list of them can overflow it. A
    /// damaged file or a hand edit may say any length at all.
    static let longestMs = 1_000_000_000

    /// Spec 13 §9 — the songs' lengths, In to Out, and the set's crossfade,
    /// "0 to 15,000" whatever the index says.
    public init(lengthsMs: [Int], crossfadeMs: Int) {
        let lengths = lengthsMs.map { min(max(0, $0), Self.longestMs) * Self.samplesPerMs }
        let crossfade = min(max(0, crossfadeMs), AudioSet.crossfadeRange.upperBound) * Self.samplesPerMs
        var starts: [Int] = []
        var overlaps: [Int] = []
        var at = 0
        for (i, length) in lengths.enumerated() {
            starts.append(at)
            // "or half of the shorter of the two when that is less": so a song's two fades never cross.
            let overlap = min(crossfade, min(length, lengths[(i + 1) % lengths.count]) / 2)
            overlaps.append(overlap)
            at += length - overlap
        }
        self.lengths = lengths
        self.starts = starts
        self.overlaps = overlaps
    }

    /// Where the last song ends.
    public var end: Int { (starts.last ?? 0) + (lengths.last ?? 0) }
    /// Where the first song comes in again under the last, when the set loops.
    public var loopPoint: Int { end - (overlaps.last ?? 0) }

    /// Spec 13 §9 — "`durationMs` ... with Loop, it runs to where the first song starts again".
    public func length(loops: Bool) -> Int { loops ? loopPoint : end }

    public func lengthMs(loops: Bool) -> Int { Self.ms(length(loops: loops)) }

    /// Spec 13 §9 — "`songStarts`, where each of them starts in the set, in milliseconds".
    public var startsMs: [Int] { starts.map(Self.ms) }

    /// Spec 13 §9 — a song's `startMs` and `endMs` in the `channels` event.
    public func spanMs(of song: Int) -> (start: Int, end: Int) {
        guard starts.indices.contains(song) else { return (0, 0) }
        return (Self.ms(starts[song]), Self.ms(starts[song] + lengths[song]))
    }

    /// Samples as milliseconds, to the nearest.
    static func ms(_ samples: Int) -> Int { (samples + samplesPerMs / 2) / samplesPerMs }

    // MARK: - A place in the set

    /// Where a playing set stands.
    public struct Cursor: Equatable, Sendable {
        /// Samples from where the pass's first song started.
        public var position: Int
        /// How long the last song of the pass before sounds on into this one; 0 for a pass that starts clean, as the first
        /// does, and one a seek or a move lands in.
        public var lead: Int
        /// The song `skip` or `back` went to in this pass, which is the one playing at once and has nothing of the song before
        /// it.
        public var movedTo: Int?

        public init(position: Int, lead: Int = 0, movedTo: Int? = nil) {
            self.position = position
            self.lead = lead
            self.movedTo = movedTo
        }
    }

    /// One song sounding at a sample: how far into it (from its In), and
    /// where it is in a crossfade.
    public struct Voice: Equatable, Sendable {
        public var song: Int
        public var offset: Int
        public var fade: Fade

        public init(song: Int, offset: Int, fade: Fade) {
            self.song = song
            self.offset = offset
            self.fade = fade
        }
    }

    /// Spec 13 §9 — "each song's gain follows a quarter of a sine, both at −3
    /// dB in the middle": how far through it a song is, 0 to 1.
    public enum Fade: Equatable, Sendable {
        case none
        /// Coming in: the sine of a quarter turn times this.
        case rising(Double)
        /// Going out: its cosine.
        case falling(Double)
    }

    /// Spec 13 §9 — what sounds at a place: one song, two where they cross,
    /// none past the end. The one going out comes first.
    public func voices(at cursor: Cursor) -> [Voice] {
        let p = cursor.position
        guard p >= 0, let last = starts.indices.last else { return [] }
        if p < cursor.lead {
            // The seam of a loop: the last song's end under the first song's start.
            let t = Double(p) / Double(cursor.lead)
            return [Voice(song: last, offset: lengths[last] - cursor.lead + p, fade: .falling(t)), Voice(song: 0, offset: p, fade: .rising(t))]
        }
        guard p < end else { return [] }
        let i = lastStarted(at: p)
        let into = p - starts[i]
        if i > 0, into < overlaps[i - 1] {
            // "A move never plays the end of the song before it"; its own fade is the move's.
            if cursor.movedTo == i { return [Voice(song: i, offset: into, fade: .none)] }
            let t = Double(into) / Double(overlaps[i - 1])
            return [Voice(song: i - 1, offset: p - starts[i - 1], fade: .falling(t)), Voice(song: i, offset: into, fade: .rising(t))]
        }
        return [Voice(song: i, offset: into, fade: .none)]
    }

    /// The last song to have started by `position`, which is before the end.
    private func lastStarted(at position: Int) -> Int {
        var low = 0
        var high = starts.count
        while low < high {
            let mid = (low + high) / 2
            if starts[mid] <= position { low = mid + 1 } else { high = mid }
        }
        return max(0, low - 1)
    }

    /// Spec 13 §9 — "The song playing is the last to have come halfway
    /// through its crossfade; after a move, the song moved to, at once." The
    /// last song once the set has ended. Nil for a set with no song.
    public func song(at cursor: Cursor) -> Int? {
        guard let last = starts.indices.last else { return nil }
        let p = max(0, cursor.position)
        if p * 2 < cursor.lead { return last }
        var i = lastStarted(at: p)
        if i > 0, (p - starts[i]) * 2 < overlaps[i - 1] { i -= 1 }
        return max(i, cursor.movedTo ?? 0)
    }

    // MARK: - Going on

    /// Where the next pass starts, and how long the last song sounds on into it.
    public struct Pass: Equatable, Sendable {
        public var at: Int
        public var lead: Int

        public init(at: Int, lead: Int) {
            self.at = at
            self.lead = lead
        }
    }

    /// Spec 13 §9, At the end — where the first song comes in again, seen from
    /// `position` with the end action in force now; nil when the pass is the
    /// last. "Hold changed to Loop when the last song is past the point where
    /// the crossfade would have begun brings the first song in as the last one
    /// ends."
    public func nextPass(after position: Int, loops: Bool) -> Pass? {
        guard loops, end > 0 else { return nil }
        return position <= loopPoint ? Pass(at: loopPoint, lead: overlaps.last ?? 0) : Pass(at: end, lead: 0)
    }

    /// The place `samples` on from here, with the end action in force: through
    /// as many passes as that is, "its position back to 0 as the first song
    /// starts", or held at the end.
    public func advanced(_ cursor: Cursor, by samples: Int, loops: Bool) -> Cursor {
        var c = cursor
        var left = max(0, samples)
        while left > 0 {
            guard let next = nextPass(after: c.position, loops: loops) else {
                c.position = min(end, c.position + left)
                return c
            }
            let room = max(0, next.at - c.position)
            if left < room {
                c.position += left
                return c
            }
            left -= room
            c = Cursor(position: 0, lead: next.lead)
            // Whole passes that begin and end alike are taken at once.
            if loopPoint > 0, left >= loopPoint { left %= loopPoint; c.lead = overlaps.last ?? 0 }
        }
        return c
    }

    /// Spec 13 §9 — "Position, time left, seek, pause, stop and a relaunch are
    /// Spec 4 §6's": a seek, held inside the set, into a pass that starts clean.
    public func seeking(toMs ms: Int, loops: Bool) -> Cursor {
        let most = length(loops: loops)
        guard ms > 0 else { return Cursor(position: 0) }
        return Cursor(position: ms >= most / Self.samplesPerMs ? most : ms * Self.samplesPerMs)
    }

    // MARK: - skip and back

    /// Spec 13 §9, the table of moves — `skip`: "The next song starts from its
    /// beginning ... On the last song, the first with Loop, otherwise
    /// nothing"; `back`: "More than three seconds into a song, that song from
    /// its beginning; otherwise the one before (choice OP-11). On the first
    /// song, its beginning". Nil where there is nothing to do.
    public func moved(_ direction: TrackDirection, from cursor: Cursor, loops: Bool) -> Cursor? {
        guard let playing = song(at: cursor), let last = starts.indices.last else { return nil }
        let to: Int
        switch direction {
        case .skip:
            if playing < last {
                to = playing + 1
            } else if loops {
                to = 0
            } else {
                return nil
            }
        case .back:
            // Over the seam the song playing is the pass before's last, whose end this pass's start is under.
            let seam = cursor.position * 2 < cursor.lead
            let into = seam ? lengths[last] - cursor.lead + cursor.position : cursor.position - starts[playing]
            to = into > Self.backSamples ? playing : max(0, playing - 1)
        }
        return Cursor(position: starts[to], movedTo: to)
    }
}
