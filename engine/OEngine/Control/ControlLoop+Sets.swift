// OEngine — Spec 13 §9, audio sets on the control thread: what a write takes, where a playing set stands, `skip` and `back`.

import Foundation
import OCore
import OFormats

/// Spec 13 §9 — an audio set as a channel plays it: "A write takes the set as
/// it is then: its songs, their order, trims and gains, and the crossfade.
/// Editing the set changes the next write, never what is playing."
public struct SetRuntime: Sendable {
    public var set: AudioSet
    /// Where it stood at `anchorMs` of the instance's media clock: what its place is counted from while no sound of it is
    /// heard, by the tick (Spec 4 §2, "Instances without audio run a media clock derived from the tick").
    var anchor = AudioSetTimeline.Cursor(position: 0)
    var anchorMs = 0.0

    var timeline: AudioSetTimeline { self.set.timeline }
}

extension ControlLoop {
    // MARK: - What a write takes

    /// Spec 13 §9 — the set `entry` is now, from the indexes and what is there:
    /// "A song that is missing ... is left out as the write lands".
    func audioSet(of entry: MediaEntry) -> AudioSet {
        let files = mediaFiles
        return AudioSet(entry, library: library.mediaIndex, machine: machine.mediaLocal, isPresent: { MediaResolver.presence($0, state: { files[$0] ?? .absent }) == .ok })
    }

    /// Spec 13 §9 — a set's sound from a place in it. "Each file is found by its
    /// id when its turn comes, so a song moved in the Finder meanwhile still
    /// plays": where the last build had it, asked for off this thread; where it
    /// was as the write landed while no build has named it yet. A file that is
    /// known to hold something else now isn't it.
    func setDecoder(_ m: MediaRuntime, _ playing: SetRuntime, from cursor: AudioSetTimeline.Cursor, rings: Int, channel: Int) -> AudioSetDecoder {
        let then = Dictionary(playing.set.songs.compactMap { song in
            songURL(song.ref, library: library, machine: machine, folders: media).map { (song.ref, $0) }
        }, uniquingKeysWith: { first, _ in first })
        let log = self.log
        let name = m.entry?.fileTitle ?? m.ref
        return AudioSetDecoder(set: playing.set, from: cursor, loops: m.endBehavior == .loop, ringCount: rings, find: { [weak self] id in
            guard let self else { return [] }
            let roots = publishedRoots, known = publishedMedia
            guard MediaResolver.entry(for: id, library: roots.library.mediaIndex, machine: roots.machine.mediaLocal) != nil else { return then[id].map { [$0] } ?? [] }
            guard MediaResolver.ownPresence(of: id, library: roots.library.mediaIndex, machine: roots.machine.mediaLocal, state: { known.files[$0] ?? .absent }) == .ok else { return [] }
            return songURL(id, library: roots.library, machine: roots.machine, folders: known.folders).map { [$0] } ?? []
        }, unreadable: { song in
            // Spec 13 §9 — "the channel's `errors` badge names it" (Spec 10 §3: the engine's errors, as it logs them).
            log.error("channel \(channel): the song \(song.label) of \(name) can't be read, so it is skipped")
        })
    }

    /// A song's file, by its own id: what a `replaced` map leads that to is another file than the write took.
    private nonisolated func songURL(_ id: String, library: Library, machine: Machine, folders: MediaFolders) -> URL? {
        guard let (entry, tier) = MediaResolver.entry(for: id, library: library.mediaIndex, machine: machine.mediaLocal), !entry.isDeleted else { return nil }
        return MediaResolver.location(of: entry, tier: tier, overrides: machine.mediaLocal.overrides).location.flatMap { folders.url(for: $0) }
    }

    // MARK: - Where it stands

    /// Spec 13 §9 — "Position, time left, seek, pause, stop and a relaunch are
    /// Spec 4 §6's and Spec 9 §4's, over the whole set": the place in the set
    /// that is heard at this frame, by its sound's clock while it has one and by
    /// the tick otherwise. While a seek waits it is the place sought.
    func setCursor(_ m: MediaRuntime, _ playing: SetRuntime, at frame: Int64) -> AudioSetTimeline.Cursor {
        if let pending = m.pendingSeek { return pending.cursor ?? playing.timeline.seeking(toMs: Int(pending.targetMs.rounded()), loops: m.loops) }
        guard m.transport != .stopped else { return AudioSetTimeline.Cursor(position: 0) }
        guard m.ready else { return playing.anchor }
        if let sound = m.audioDecoder as? AudioSetDecoder, let attachment = m.audio {
            return sound.cursor(heard: Self.frames(audioMediaTime(attachment, at: frame)))
        }
        let raw = m.clock.mediaTime(at: frame, millisecondsPerTick: pacing.millisecondsPerTick)
        return playing.timeline.advanced(playing.anchor, by: Int(Self.frames(raw - playing.anchorMs)), loops: m.loops)
    }

    /// Milliseconds as frames of sound.
    private static func frames(_ ms: Double) -> Int64 { Int64((max(0, ms) * Double(AudioSetTimeline.samplesPerMs)).rounded()) }

    /// A place in a set as media time, which starts at 0.
    static func milliseconds(_ cursor: AudioSetTimeline.Cursor) -> Double { Double(cursor.position) / Double(AudioSetTimeline.samplesPerMs) }

    /// Spec 13 §9 — a set's length with an end action: "with Loop, it runs to where the first song starts again".
    static func length(_ playing: SetRuntime, end: EndBehavior) -> Double {
        Double(playing.timeline.length(loops: end == .loop)) / Double(AudioSetTimeline.samplesPerMs)
    }

    /// Counts a set's place by the tick from here on.
    func anchor(_ m: inout MediaRuntime, at cursor: AudioSetTimeline.Cursor, frame: Int64) {
        m.set?.anchor = cursor
        m.set?.anchorMs = m.clock.mediaTime(at: frame, millisecondsPerTick: pacing.millisecondsPerTick)
    }

    // MARK: - The end action

    /// Spec 13 §9, At the end — "A change of the end action counts for the pass
    /// that plays". True when the set is held at its end and now loops: it plays
    /// again from its first song (Spec 4 §6, Loops).
    func changeEndAction(ofSet playing: SetRuntime, in m: inout MediaRuntime, to behavior: EndBehavior, frame: Int64) -> Bool {
        let cursor = setCursor(m, playing, at: frame), looped = m.loops, loops = behavior == .loop
        let held = !looped && m.ready && m.pendingSeek == nil && m.transport != .stopped && cursor.position >= playing.timeline.end
        if loops != looped {
            anchor(&m, at: cursor, frame: frame)
            if let sound = m.audioDecoder as? AudioSetDecoder, let attachment = m.audio {
                sound.setLoop(loops, heard: Self.frames(audioMediaTime(attachment, at: frame)))
            }
        }
        m.endBehavior = behavior
        m.outMs = Self.length(playing, end: behavior)
        return held && loops
    }

    // MARK: - skip and back (the table of moves)

    /// Spec 13 §9 — "`channel N skip` and `back` move between songs": over one
    /// second while the set plays; paused or stopped, "The same place, paused",
    /// where a seek would put it but with nothing of the song before. Nothing
    /// where there is no song to go to; one that was stopped is at its
    /// beginning, and paused there.
    func track(channel: Int, direction: TrackDirection, fromStart: Bool, frame: Int64) {
        guard var rt = model.channels[channel], case .media(var m) = rt.live, let playing = m.set, !m.missing, !m.parkedOpen,
              let instance = model.state.channels[channel]?.content.media, instance.ref == m.ref else { return }
        let start = AudioSetTimeline.Cursor(position: 0)
        guard let to = playing.timeline.moved(direction, from: fromStart ? start : setCursor(m, playing, at: frame), loops: m.loops) ?? (fromStart ? start : nil) else { return }
        guard m.transport == .playing, instance.transport == .playing, m.pendingSeek == nil else {
            beginSeek(channel: channel, targetMs: Self.milliseconds(to), holdsPoster: false, frame: frame, cursor: to)
            return
        }
        anchor(&m, at: to, frame: frame)
        (m.audioDecoder as? AudioSetDecoder)?.move(to: to, back: direction == .back)
        rt.live = .media(m)
        model.channels[channel] = rt
    }

    // MARK: - The song (Spec 13 §9, Feedback)

    /// Spec 13 §9 — "A `channels` event of a set gains `song`, on every change",
    /// and `songStarts`; nil for anything else.
    func song(of m: MediaRuntime, at frame: Int64) -> SetTiming? {
        guard let playing = m.set, let song = playing.timeline.song(at: setCursor(m, playing, at: frame)), playing.set.songs.indices.contains(song) else { return nil }
        let span = playing.timeline.spanMs(of: song), one = playing.set.songs[song]
        return SetTiming(place: song + 1, of: playing.set.songs.count, label: one.label, ref: one.ref, startMs: span.start, endMs: span.end,
                         starts: playing.timeline.startsMs)
    }

    /// Spec 2 §6 — "`/o/channel/N/song` | `s:name` `i:place` `i:count` | An audio
    /// set's song changes": this build's messages, and each channel's song for
    /// `/o/query`.
    func updateSongs(frame: Int64) -> [Int: SetTiming] {
        lastSongs = []
        var songs: [Int: SetTiming] = [:]
        for (channel, runtime) in model.channels.sorted(by: { $0.key < $1.key }) {
            guard case .media(let m) = runtime.live, !m.missing, let song = song(of: m, at: frame) else { continue }
            songs[channel] = song
            let started = model.state.channels[channel]?.content.media?.startedAtFrame ?? 0
            if let sent = songsSent[channel], sent.started == started, sent.place == song.place, sent.ref == song.ref { continue }
            songsSent[channel] = (started, song.place, song.ref)
            lastSongs.append(OSCFeedback.channelSong(channel, name: song.label, place: song.place, of: song.of))
        }
        songsSent = songsSent.filter { songs[$0.key] != nil }
        return songs
    }
}

/// Spec 13 §9 — which song a set plays, for the `channels` topic and OSC:
/// "`of` counts the songs that play, a missing one left out, and `place` is the
/// song's place among them".
public struct SetTiming: Equatable, Sendable {
    public var place: Int
    public var of: Int
    public var label: String
    public var ref: String
    public var startMs: Int
    public var endMs: Int
    /// "where each of them starts in the set, in milliseconds, for the scrubber's marks".
    public var starts: [Int]

    public init(place: Int, of: Int, label: String, ref: String, startMs: Int, endMs: Int, starts: [Int]) {
        self.place = place
        self.of = of
        self.label = label
        self.ref = ref
        self.startMs = startMs
        self.endMs = endMs
        self.starts = starts
    }
}
