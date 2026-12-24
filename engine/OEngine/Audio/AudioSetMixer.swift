// OEngine — Spec 13 §9, an audio set mixed into one long sound, as its timeline says.

import Accelerate
import Foundation
import OCore

/// Spec 13 §9, How it plays — "From there it is one long sound": the set's
/// songs read in their order and mixed where `AudioSetTimeline` has them, each
/// at its own gain, the crossfades "a quarter of a sine, both at −3 dB in the
/// middle". It makes frames as it is asked and can go back a little, since what
/// is asked of a set (`skip`, `back`, its end action) is about what is heard,
/// and it has made more than that already.
///
/// On the decoder's own thread, or a test's; it waits for nothing. A song
/// whose reader isn't ready when its turn comes is silent until it is, and is
/// then where it would have been, so "the timeline and the sound never drift
/// apart". One that can't be read is skipped "as `skip` does".
final class AudioSetMixer {
    typealias Cursor = AudioSetTimeline.Cursor

    /// Where the set stands from one of its frames on: what the channel's
    /// position and song are read from as that frame is heard.
    struct Mark: Equatable, Sendable {
        var frame: Int64
        var cursor: Cursor
        var loops: Bool
        /// Whether it is where `skip` or `back` went, which counts at once
        /// (Spec 13 §9, "after a move, the song moved to, at once").
        var isMove = false
    }

    /// Opens a song from a place in it, tried for so many seconds before it counts as one that can't be read.
    typealias Opener = (_ song: Int, _ offset: Int, _ patience: TimeInterval) -> any SongReading

    /// Spec 13 §9 — "over one second".
    static let moveFrames = 48_000
    /// How long before its turn a song is opened (the plan's ten seconds), and when one that can't be yet is given up, so
    /// the one after it is open in time.
    static let aheadFrames = 480_000
    static let givingUpFrames = 240_000
    /// How far back it can go: more than a ring holds and a piece still to be written.
    static let history = 24_000
    /// A splice whose two sides differ is mixed over this: 5 ms.
    static let blendFrames = 240
    /// A song that opened after its turn comes in over this: 10 ms.
    static let lateFrames = 480
    /// The most files open at once: a set of songs of a few milliseconds would open them faster than they can be let go.
    static let mostOpen = 16

    /// One playing of a song: which, in which pass since which turn. A turn is known by its frame, so going back over one
    /// comes to the same playings.
    private struct Key: Hashable {
        var move: Int64
        var pass: Int
        var song: Int
    }

    /// A song that a move left behind, fading out from where it was.
    private struct Leaving {
        var key: Key
        /// Where in the song it was at `from`, and how loud.
        var offset: Int
        var from: Int64
        var gain: Float
        /// A second, or what is left of the song: it is never cut off at its end.
        var length: Int
        var end: Int64 { from + Int64(length) }
    }

    /// Everything that says what sounds from a frame on; a value, so going back is keeping an old one.
    private struct State {
        var frame: Int64 = 0
        var cursor: Cursor
        var loops: Bool
        var move: Int64 = 0
        var pass = 0
        /// The song moved to comes in over a second from this frame.
        var rise: Int64?
        /// Where the set ends early: its last song can't be read, and the one before it has gone out as it always does.
        var endsAt: Int?
        var leaving: [Leaving] = []
        var marks: [Mark]
    }

    /// A song being read: what was read of it lately, so it can be asked for again.
    fileprivate final class Voice {
        let reader: any SongReading
        /// The offset into the song `samples` starts at.
        var start: Int
        var samples: [Float] = []
        var used: Int64 = 0
        /// Whether its turn came before it had opened, and the frame it was first heard from.
        var waited = false
        var began: Int64?
        let channels: Int

        init(_ reader: any SongReading, from start: Int, channels: Int) {
            self.reader = reader
            self.start = start
            self.channels = channels
        }

        private var loaded: Int { start + samples.count / channels }

        func has(_ offset: Int, _ count: Int) -> Bool { offset >= start && offset + count <= loaded }

        /// Has `count` frames from `offset` on in `samples`, reading up to there: false once it can't be read.
        func load(_ offset: Int, _ count: Int) -> Bool {
            while loaded < offset + count {
                // One that opened late reads up to its place, and keeps only what it may be asked for again.
                let extra = min(samples.count / channels, offset - AudioSetMixer.history - start)
                if extra > AudioSetMixer.history { samples.removeFirst(extra * channels); start += extra }
                guard let more = reader.next(max(4_800, offset + count - loaded)), !more.isEmpty else { return false }
                samples.append(contentsOf: more)
            }
            let extra = offset - AudioSetMixer.history - start
            if extra > AudioSetMixer.history { samples.removeFirst(extra * channels); start += extra }
            return true
        }
    }

    let set: AudioSet
    let channels: Int
    private let open: Opener
    private let gains: [Float]
    private var state: State
    private var voices: [Key: Voice] = [:]
    /// The song to come, open before its turn.
    private var ahead: [Int: Voice] = [:]
    /// The songs that couldn't be read in this pass, by their place, and every one the log has been told of.
    private var unreadable: Set<Int> = []
    private var said: Set<Int> = []
    private var past: [State] = []
    /// The songs that have come to be unreadable since they were last asked for.
    private(set) var failures: [Int] = []
    /// Spec 13 §9 (the plan's reading) — "when none of a playing set's songs can be read each is tried once, then silent
    /// with the badge".
    private(set) var hasFailed = false

    private let timeline: AudioSetTimeline

    init(set: AudioSet, from cursor: Cursor, loops: Bool, channels: Int, open: @escaping Opener) {
        self.set = set
        timeline = set.timeline
        self.channels = max(1, channels)
        self.open = open
        gains = set.songs.map { AudioGraph.linear($0.gain) }
        state = State(cursor: cursor, loops: loops, marks: [Mark(frame: 0, cursor: cursor, loops: loops)])
        for voice in sounding(state) { voices[voice.key] = opened(voice.key.song, from: voice.offset, patience: 0) }
    }

    /// The next frame it makes.
    var frame: Int64 { state.frame }
    /// Where the set stands, from the oldest frame that may still be heard on.
    var marks: [Mark] { state.marks }

    /// Whether the songs it starts with have opened, or can't be.
    var isPrimed: Bool { voices.values.allSatisfy { $0.reader.standing != .opening } }

    func takeFailures() -> [Int] {
        defer { failures = [] }
        return failures
    }

    private func opened(_ song: Int, from offset: Int, patience: TimeInterval) -> Voice {
        Voice(voices.count + ahead.count < Self.mostOpen ? open(song, offset, patience) : Unopened(), from: offset, channels: channels)
    }

    /// A song that isn't opened, there being too many open: silent for its few milliseconds.
    private final class Unopened: SongReading {
        var standing: SongStanding { .opening }
        func next(_ most: Int) -> [Float]? { nil }
        func close() {}
    }

    func close() {
        for voice in Array(voices.values) + Array(ahead.values) { voice.reader.close() }
        voices = [:]
        ahead = [:]
    }

    // MARK: - What sounds

    private struct Sounding {
        var key: Key
        var offset: Int
        var fade: AudioSetTimeline.Fade
    }

    /// The timeline's voices at a state, each with the playing of its song it is.
    private func sounding(_ s: State) -> [Sounding] {
        let voices = timeline.voices(at: s.cursor)
        return voices.enumerated().map { i, v in
            // Under a seam the one going out is the pass before's last.
            let before = voices.count == 2 && i == 0 && s.cursor.position < s.cursor.lead
            return Sounding(key: Key(move: s.move, pass: before ? s.pass - 1 : s.pass, song: v.song), offset: v.offset, fade: v.fade)
        }
    }

    /// How many frames from a state on nothing begins, ends or turns: what one piece of mixing may cover.
    private func span(_ s: State) -> Int {
        let p = s.cursor.position
        var next = [Int]()
        func at(_ place: Int) { if place > p { next.append(place - p) } }
        at(s.cursor.lead)
        at(timeline.end)
        if let pass = timeline.nextPass(after: p, loops: s.loops) { at(pass.at) }
        if let end = s.endsAt { at(end) }
        if let i = timeline.starts.lastIndex(where: { $0 <= p }) {
            if i > 0 { at(timeline.starts[i] + timeline.overlaps[i - 1]) }
            if i + 1 < timeline.starts.count { at(timeline.starts[i + 1]) }
        }
        func until(_ frame: Int64) { if frame > s.frame { next.append(Int(frame - s.frame)) } }
        if let rise = s.rise { until(rise + Int64(Self.moveFrames)) }
        for one in s.leaving { until(one.end) }
        return next.min() ?? 0
    }

    private func isOver(_ s: State) -> Bool {
        s.cursor.position >= timeline.end && timeline.nextPass(after: s.cursor.position, loops: s.loops) == nil && s.leaving.isEmpty
    }

    // MARK: - Going on

    /// Goes `count` frames on, which no more than reach what is next to happen.
    private func step(_ s: inout State, by count: Int) {
        s.frame += Int64(count)
        s.cursor.position = min(max(timeline.end, s.cursor.position), s.cursor.position + count)
        if let rise = s.rise, s.frame >= rise + Int64(Self.moveFrames) { s.rise = nil }
        s.leaving.removeAll { s.frame >= $0.end }
    }

    /// What happens where a state stands: a pass begins, a song's turn comes.
    /// False when nothing of it is left to play.
    private func arrive(_ s: inout State) -> Bool {
        if let end = s.endsAt, s.cursor.position >= end {
            s.endsAt = nil
            s.cursor = Cursor(position: timeline.end)
            s.marks.append(Mark(frame: s.frame, cursor: s.cursor, loops: s.loops))
        }
        if timeline.loopPoint > 0, let pass = timeline.nextPass(after: s.cursor.position, loops: s.loops), s.cursor.position >= pass.at {
            s.cursor = Cursor(position: 0, lead: pass.lead)
            s.pass += 1
            s.rise = nil
            // Every song has another try in a new pass: a drive may be back.
            unreadable = []
            take(0, in: &s)
        } else if s.cursor.position > 0, s.cursor.movedTo.map({ timeline.starts[$0] != s.cursor.position }) ?? true,
                  let song = timeline.starts.firstIndex(of: s.cursor.position), s.cursor.position < timeline.end {
            take(song, in: &s)
        }
        return !isOver(s)
    }

    /// A song's turn: its reader, open by now, or the song after it when it can't be read.
    private func take(_ song: Int, in s: inout State) {
        guard !unreadable.contains(song) else { return skip(song, in: &s) }
        let key = Key(move: s.move, pass: s.pass, song: song)
        if let there = voices[key], there.start == 0 { return }
        let voice = ahead.removeValue(forKey: song) ?? opened(song, from: 0, patience: 0)
        voices[key] = voice
        voice.used = s.frame
        if voice.reader.standing == .failed { skip(song, in: &s) }
    }

    /// Spec 13 §9 — "A song that can't be read once it is playing is skipped
    /// as `skip` does". One that ends a set which doesn't loop has no next: the
    /// song before it goes out as it always does, and the set has ended.
    private func skip(_ song: Int, in s: inout State) {
        lose(song)
        let count = set.songs.count
        var to: Int?
        for i in 1..<max(1, count) {
            let next = song + i
            if next >= count, !s.loops { break }
            if !unreadable.contains(next % count) {
                to = next % count
                break
            }
        }
        guard let to else {
            if unreadable.count >= count { hasFailed = true }
            let start = timeline.starts[song], p = s.cursor.position
            // After a move nothing of the song before it sounds.
            let crosses = song > 0 && s.cursor.movedTo != song && p < start + timeline.overlaps[song - 1]
            s.endsAt = crosses ? start + timeline.overlaps[song - 1] : p
            return
        }
        turn(to: Cursor(position: timeline.starts[to], movedTo: to), in: &s, isMove: false, without: song)
    }

    private func lose(_ song: Int) {
        unreadable.insert(song)
        ahead.removeValue(forKey: song)?.reader.close()
        if said.insert(song).inserted { failures.append(song) }
    }

    /// Spec 13 §9, the table of moves — "The next song starts from its
    /// beginning, over one second, while the one playing fades out from where it
    /// was": everything that sounds goes out from how loud it is.
    private func turn(to cursor: Cursor, in s: inout State, isMove: Bool, voice: Voice? = nil, without broken: Int? = nil) {
        for one in sounding(s) where one.key.song != broken {
            guard voices[one.key]?.reader.standing == .ready else { continue }
            let gain = level(one, in: s, at: s.frame), length = min(Self.moveFrames, timeline.lengths[one.key.song] - one.offset)
            if gain > 0, length > 0 { s.leaving.append(Leaving(key: one.key, offset: one.offset, from: s.frame, gain: gain, length: length)) }
        }
        // More presses in a second than anyone makes: the quietest of what is going out is let go.
        func left(_ one: Leaving) -> Double { Double(one.gain) * cos(Double(s.frame - one.from) / Double(one.length) * .pi / 2) }
        while s.leaving.count > 12, let quietest = s.leaving.indices.min(by: { left(s.leaving[$0]) < left(s.leaving[$1]) }) { s.leaving.remove(at: quietest) }
        s.move = s.frame + 1
        s.pass = 0
        s.cursor = cursor
        s.rise = s.frame
        s.endsAt = nil
        s.marks.append(Mark(frame: s.frame, cursor: cursor, loops: s.loops, isMove: isMove))
        if let song = cursor.movedTo {
            let key = Key(move: s.move, pass: 0, song: song)
            // Moved to twice at one frame: the one opened first is heard no more.
            if let voice, let there = voices[key] { there.reader.close() }
            voices[key] = voice ?? voices[key] ?? ahead.removeValue(forKey: song) ?? opened(song, from: 0, patience: 0)
            voices[key]?.used = s.frame
        }
    }

    // MARK: - How loud

    /// A song's gain at a frame, its own gain left out: its crossfade, and the second a move brings it in over.
    private func level(_ one: Sounding, in s: State, at frame: Int64) -> Float {
        var level: Double
        switch one.fade {
        case .none: level = 1
        case .rising(let t): level = sin(t * .pi / 2)
        case .falling(let t): level = cos(t * .pi / 2)
        }
        if let rise = s.rise, one.key.song == s.cursor.movedTo { level *= sin(min(1, Double(frame - rise) / Double(Self.moveFrames)) * .pi / 2) }
        return Float(level)
    }

    /// A quarter of a sine over `count` frames, `from` and `by` in quarter turns, into `gain`.
    private func quarter(_ gain: inout [Float], from: Double, by: Double, count: Int, falling: Bool) {
        // Counted in whole frames, then scaled: a ramp of the turn itself gathers rounding as it goes.
        var start = Float(from * .pi / 2), step = Float(by * .pi / 2), zero: Float = 0, one: Float = 1
        var n = Int32(count)
        var frames = [Float](repeating: 0, count: count), curve = frames
        vDSP_vramp(&zero, &one, &frames, 1, vDSP_Length(count))
        vDSP_vsmsa(frames, 1, &step, &start, &curve, 1, vDSP_Length(count))
        var turned = [Float](repeating: 0, count: count)
        if falling { vvcosf(&turned, curve, &n) } else { vvsinf(&turned, curve, &n) }
        vDSP_vmul(gain, 1, turned, 1, &gain, 1, vDSP_Length(count))
    }

    // MARK: - Making frames

    /// The next `count` frames, interleaved; fewer once the set has ended.
    func render(_ count: Int) -> [Float] {
        prepare()
        // One state for a frame: a set that has ended stays at its last, however often it is asked.
        if past.last?.frame == state.frame { past.removeLast() }
        past.append(state)
        past.removeAll { $0.frame < state.frame - Int64(Self.history) }
        var out = [Float](repeating: 0, count: count * channels)
        var made = 0, skipped = 0
        while made < count, !hasFailed {
            guard arrive(&state) else { break }
            let span = min(count - made, max(1, self.span(state)))
            // One that breaks off, or has failed since it was opened, is skipped before anything of this is made.
            if let broken = broken(within: span) {
                skip(broken, in: &state)
                // Each song is skipped once in a place: this goes on whatever the files do.
                skipped += 1
                if skipped > set.songs.count { hasFailed = true }
                continue
            }
            skipped = 0
            mix(span, into: &out, at: made)
            step(&state, by: span)
            made += span
        }
        tidy()
        if made < count { out.removeLast((count - made) * channels) }
        return out
    }

    /// Reads what the next `count` frames are made of. The song to skip, when
    /// the last to have started can't be read; one going out that can't is
    /// silent, its end being all that is lost.
    private func broken(within count: Int) -> Int? {
        var broken: Int?
        func reads(_ key: Key, from offset: Int) -> Bool {
            guard let voice = voices[key] else { return true }
            voice.used = state.frame + Int64(count)
            switch voice.reader.standing {
            // Silent, and in its place once it is ready.
            case .opening:
                voice.waited = true
                return true
            case .failed: return false
            case .ready: return offset < voice.start || voice.load(offset, count)
            }
        }
        for one in sounding(state) where !reads(one.key, from: one.offset) {
            // One found out already, the set ending where it would have come in, is only silent.
            if state.endsAt != nil, unreadable.contains(one.key.song) { continue }
            if one.key.song == playing(state), one.key.pass == state.pass { broken = one.key.song }
        }
        for one in state.leaving { _ = reads(one.key, from: one.offset + Int(state.frame - one.from)) }
        return broken
    }

    private func mix(_ count: Int, into out: inout [Float], at made: Int) {
        for one in sounding(state) {
            guard let voice = voices[one.key], voice.reader.standing == .ready else { continue }
            var gain = [Float](repeating: gains[one.key.song], count: count)
            switch one.fade {
            case .none:
                break
            case .rising(let t), .falling(let t):
                let p = state.cursor.position
                let length: Int
                if p < state.cursor.lead {
                    length = state.cursor.lead
                } else {
                    length = timeline.overlaps[(timeline.starts.lastIndex { $0 <= p } ?? 1) - 1]
                }
                var falling = false
                if case .falling = one.fade { falling = true }
                quarter(&gain, from: t, by: 1 / Double(max(1, length)), count: count, falling: falling)
            }
            if let rise = state.rise, one.key.song == state.cursor.movedTo {
                quarter(&gain, from: Double(state.frame - rise) / Double(Self.moveFrames), by: 1 / Double(Self.moveFrames), count: count, falling: false)
            }
            add(voice, from: one.offset, count, gain, into: &out, at: made)
        }
        for one in state.leaving {
            guard let voice = voices[one.key], voice.reader.standing == .ready else { continue }
            let into = Int(state.frame - one.from)
            var gain = [Float](repeating: gains[one.key.song] * one.gain, count: count)
            quarter(&gain, from: Double(into) / Double(one.length), by: 1 / Double(one.length), count: count, falling: true)
            add(voice, from: one.offset + into, count, gain, into: &out, at: made)
        }
    }

    /// The last song to have started: the one whose failing moves the set on.
    private func playing(_ s: State) -> Int {
        timeline.starts.lastIndex { $0 <= s.cursor.position } ?? 0
    }

    private func add(_ voice: Voice, from offset: Int, _ count: Int, _ gain: [Float], into out: inout [Float], at made: Int) {
        guard voice.has(offset, count) else { return }
        var gain = gain
        if voice.waited {
            let began = voice.began ?? state.frame
            voice.began = began
            let into = state.frame - began
            if into < Int64(Self.lateFrames) { for i in 0..<count { gain[i] *= min(1, max(0, Float(into + Int64(i)) / Float(Self.lateFrames))) } }
        }
        let first = (offset - voice.start) * channels
        voice.samples.withUnsafeBufferPointer { samples in
            out.withUnsafeMutableBufferPointer { out in
                guard let from = samples.baseAddress, let to = out.baseAddress else { return }
                for c in 0..<channels {
                    let target = to + made * channels + c
                    vDSP_vma(from + first + c, channels, gain, 1, target, channels, target, channels, vDSP_Length(count))
                }
            }
        }
    }

    /// The songs to come opened before their turn, and one that can't be read found out in time for the one after it.
    private func prepare() {
        let wanted = wantedNext()
        // One opened for a turn that a move has taken away.
        for (song, voice) in ahead where song != wanted {
            voice.reader.close()
            ahead[song] = nil
        }
    }

    /// The song to have open now for its turn, opened if it wasn't; nil while its turn is further off.
    private func wantedNext() -> Int? {
        let count = set.songs.count
        guard count > 0, !hasFailed, state.endsAt == nil else { return nil }
        let p = state.cursor.position
        // The last song whose turn has been taken: one that stands exactly at its turn is still to come.
        let last = timeline.starts.indices.last { i in
            timeline.starts[i] < p || (timeline.starts[i] == p && voices[Key(move: state.move, pass: state.pass, song: i)] != nil)
        } ?? 0
        // Hold may still become Loop: the first song waits for that too.
        for i in 1...count {
            let song = (last + i) % count
            guard !unreadable.contains(song) else { continue }
            let start = last + 1 < count ? timeline.starts[last + 1] : timeline.loopPoint
            guard start - p <= Self.aheadFrames else { return nil }
            if let voice = ahead[song] {
                guard voice.reader.standing == .failed else { return song }
                // Only its own turn makes it one that is skipped: found out now, so the one after it opens in time.
                lose(song)
                continue
            }
            ahead[song] = opened(song, from: 0, patience: Double(max(0, start - p - Self.givingUpFrames)) / 48_000)
            return song
        }
        return nil
    }

    /// Lets go of what can't be asked for again.
    private func tidy() {
        let oldest = state.frame - Int64(Self.history)
        for (key, voice) in voices where voice.used < oldest {
            voice.reader.close()
            voices[key] = nil
        }
        while state.marks.count > 1, state.marks[1].frame < oldest { state.marks.removeFirst() }
    }

    // MARK: - Going back

    /// The state at a frame made lately, worked out from one kept.
    private func state(at frame: Int64) -> State {
        // What was asked a moment ago is in the state now, and in no kept one yet.
        guard frame < state.frame else { return state }
        var s = past.last { $0.frame <= frame } ?? past.first ?? state
        advance(&s, to: frame)
        return s
    }

    private func advance(_ s: inout State, to frame: Int64) {
        while s.frame < frame, arrive(&s) { step(&s, by: max(1, min(Int(frame - s.frame), span(s)))) }
        s.frame = max(s.frame, frame)
    }

    /// The earliest frame anything may change at: what was asked last still comes first.
    private func earliest(_ frame: Int64) -> Int64 {
        min(state.frame, max(frame, state.marks.last?.frame ?? 0, past.first?.frame ?? 0))
    }

    /// Spec 13 §9, At the end — "A change of the end action counts for the
    /// pass that plays, and a pass starts with its first song": the pass at
    /// `heard`, the frame being heard. What is made from `frame` on is made
    /// again where it comes out otherwise; the frame it goes on from, and
    /// whether what stood there has to be mixed into what comes.
    func setLoop(_ loops: Bool, heard: Int64, from frame: Int64) -> (frame: Int64, blends: Bool)? {
        guard loops != state.loops else { return nil }
        let heard = earliest(heard)
        let frame = max(heard, earliest(frame))
        var s = state(at: heard)
        s.loops = loops
        s.marks.append(Mark(frame: heard, cursor: s.cursor, loops: loops))
        advance(&s, to: frame)
        let before = state(at: frame)
        resume(from: s)
        return (frame, before.cursor != s.cursor)
    }

    /// Spec 13 §9 — `skip` and `back`, from `frame` on, once the song moved to
    /// has opened (`opening`). One that can't be read is skipped the way the
    /// move was going, so `back` is never held up by it.
    func move(to cursor: Cursor, _ opening: Opening, from frame: Int64, back: Bool = false) -> Int64 {
        let frame = earliest(frame)
        var s = state(at: frame)
        if opening.voice.reader.standing == .failed, back, let song = cursor.movedTo {
            opening.close()
            lose(song)
            if let before = (0..<song).last(where: { !unreadable.contains($0) }) {
                turn(to: Cursor(position: timeline.starts[before], movedTo: before), in: &s, isMove: true)
                resume(from: s)
                letGo(s)
                return frame
            }
        }
        turn(to: cursor, in: &s, isMove: true, voice: opening.voice)
        if opening.voice.reader.standing == .failed, let song = cursor.movedTo {
            skip(song, in: &s)
            if var mark = s.marks.last {
                mark.isMove = true
                s.marks.removeAll { $0.frame == frame }
                s.marks.append(mark)
            }
        }
        resume(from: s)
        letGo(s)
        return frame
    }

    /// After a move nothing goes back to before it, so what isn't heard from it on is let go of: presses in quick succession
    /// leave no files open behind them.
    private func letGo(_ s: State) {
        let heard = Set(sounding(s).map(\.key) + s.leaving.map(\.key))
        for (key, voice) in voices where !heard.contains(key) {
            voice.reader.close()
            voices[key] = nil
        }
    }

    /// How many states it keeps to go back to.
    var remembered: Int { past.count }

    private func resume(from s: State) {
        state = s
        past.removeAll { $0.frame >= s.frame }
    }

    /// The song a move goes to, opening while what plays goes on.
    struct Opening {
        fileprivate let voice: Voice
        var isDone: Bool { voice.reader.standing != .opening }
        func close() { voice.reader.close() }
    }

    func opening(for cursor: Cursor) -> Opening { Opening(voice: Voice(open(cursor.movedTo ?? 0, 0, 0), from: 0, channels: channels)) }
}
