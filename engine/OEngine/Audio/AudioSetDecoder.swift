// OEngine — Spec 13 §9, an audio set playing: its songs mixed on a thread of their own into the instance's rings.

import Foundation
import OCore
import Synchronization

/// Spec 13 §9 — an audio set as the sound of one instance. It fills the
/// instance's rings as `AudioFileDecoder` does for a file, with the songs mixed
/// as one long sound (`AudioSetMixer`), so the channel's gain, its audio
/// transition, pause, meters and clock are Spec 4 §11's as they are for any
/// sound.
///
/// What is heard says where the set is. The control side counts the frames that
/// have reached the device and asks here which place in the set that is
/// (`cursor(heard:)`), so the position, the song and the sound agree however
/// far ahead this has read. `skip`, `back` and a change of the end action take
/// back what was written and not heard yet, all but the next few milliseconds.
public final class AudioSetDecoder: SoundDecoder, @unchecked Sendable {
    typealias Cursor = AudioSetTimeline.Cursor

    /// The frames left alone in front of the device when something is written again: 50 ms, or what the device has been seen to
    /// take at once and 20 ms more where that is longer, as a wireless one's 4,096 frames are.
    static let margin: Int64 = 2_400
    static let spare: Int64 = 960
    /// How far a device's clock may run on past the last frame it was given and still be believed: 50 ms.
    static let beyond: Int64 = 2_400
    /// Made at a time: 50 ms.
    static let piece = 2_400

    public let rings: [AudioRing]
    let set: AudioSet
    private let channels: Int
    private let first: Cursor
    private let open: AudioSetMixer.Opener
    /// Spec 13 §9 — told, off the control thread, of each song that can't be read.
    private let unreadable: @Sendable (AudioSet.Song) -> Void
    private let running = Atomic<Bool>(false)
    private let failed = Atomic<Bool>(false)

    // What the control side asks and what it is answered from; never touched on a device's callback.
    private let lock = NSLock()
    private var marks: [AudioSetMixer.Mark]
    /// The place `skip` or `back` goes to, from when it is asked to when it is made.
    private var going: Cursor?
    private var asked = 0
    private var wanted: (cursor: Cursor, back: Bool, number: Int)?
    private var loops: (loops: Bool, heard: Int64)?

    init(set: AudioSet, from start: Cursor, loops: Bool, channels: Int = 2, ringCount: Int = 1, open: @escaping AudioSetMixer.Opener,
         unreadable: @escaping @Sendable (AudioSet.Song) -> Void = { _ in }) {
        self.set = set
        first = start
        self.open = open
        self.unreadable = unreadable
        self.channels = max(1, min(2, channels))
        startLoops = loops
        marks = [AudioSetMixer.Mark(frame: 0, cursor: start, loops: loops)]
        rings = (0..<max(1, ringCount)).map { [channels = self.channels] _ in AudioRing(channels: channels) }
    }

    private let startLoops: Bool

    /// Over the songs' own files, found by their ids as their turns come.
    convenience init(set: AudioSet, from start: Cursor, loops: Bool, ringCount: Int, find: @escaping @Sendable (String) -> [URL],
                     unreadable: @escaping @Sendable (AudioSet.Song) -> Void) {
        self.init(set: set, from: start, loops: loops, ringCount: ringCount, open: { song, offset, patience in
            SongFileReader(song: set.songs[song], from: offset, length: set.timeline.lengths[song], channels: 2, patience: patience, find: find)
        }, unreadable: unreadable)
    }

    public var isFailed: Bool { failed.load(ordering: .acquiring) }

    public func start() {
        guard !running.exchange(true, ordering: .acquiringAndReleasing) else { return }
        let thread = Thread { [self] in run() }
        thread.name = "o.engine.audio.set"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    public func stop() { running.store(false, ordering: .releasing) }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    // MARK: - The control side

    /// Spec 13 §9 — the place in the set that is heard as `frame` frames of
    /// this have reached the device. After a move it is the place moved to at
    /// once, held there until that is what is heard.
    func cursor(heard frame: Int64) -> Cursor {
        locked {
            if let going { return going }
            // A device's clock runs on past the last frame it was given: nothing past what it took is heard.
            let heard = min(max(0, frame), rings[0].framesRead + Self.beyond)
            let mark = marks.last { $0.isMove || $0.frame <= heard } ?? marks[0]
            return set.timeline.advanced(mark.cursor, by: Int(max(0, heard - mark.frame)), loops: mark.loops)
        }
    }

    /// Spec 13 §9, `skip` and `back`.
    func move(to cursor: Cursor, back: Bool = false) {
        locked {
            asked += 1
            going = cursor
            wanted = (cursor, back, asked)
        }
    }

    /// Spec 13 §9, At the end — the end action as it is from `frame`, the frame heard now.
    func setLoop(_ loop: Bool, heard frame: Int64) {
        locked { loops = (loop, min(max(0, frame), rings[0].framesRead + Self.beyond)) }
    }

    // MARK: - Its thread

    private func run() {
        let mixer = AudioSetMixer(set: set, from: first, loops: startLoops, channels: channels, open: open)
        defer { mixer.close() }
        while running.load(ordering: .relaxed), !mixer.isPrimed { Thread.sleep(forTimeInterval: 0.002) }
        var opening: (move: AudioSetMixer.Opening, cursor: Cursor, back: Bool, number: Int)?
        defer { opening?.move.close() }
        // What is made and not in every ring yet, and the frame it starts at.
        var pending: [Float] = []
        var pendingStart: Int64 = 0
        // What stood where something was written again, to be mixed into what comes.
        var blend: [Float] = []
        var ended = false

        /// Takes back what no device has come close to from `frame` on.
        func takeBack(to frame: Int64, blending: Bool) {
            blend = []
            for (i, ring) in rings.enumerated() {
                ring.takeBack(toFrame: frame, keeping: blending && i == 0 ? AudioSetMixer.blendFrames : 0) { blend = Array($0) }
            }
            let kept = max(0, Int(frame - pendingStart)) * channels
            if kept < pending.count { pending.removeLast(pending.count - kept) }
        }
        // What each device had taken when last looked at, and the most any took between two looks.
        var taken = rings.map(\.framesRead), most: Int64 = 0
        /// The first frame that may be written again.
        func soonest() -> Int64 { (rings.map(\.framesRead).max() ?? 0) + max(Self.margin, most + Self.spare) }

        while running.load(ordering: .relaxed) {
            for (i, ring) in rings.enumerated() {
                let now = ring.framesRead
                most = max(most, now - taken[i])
                taken[i] = now
            }
            let (change, move) = locked {
                defer { loops = nil; wanted = nil }
                return (loops, wanted)
            }
            if let change, let made = mixer.setLoop(change.loops, heard: change.heard, from: soonest()) { takeBack(to: made.frame, blending: made.blends) }
            if let move {
                opening?.move.close()
                opening = (mixer.opening(for: move.cursor), move.cursor, move.back, move.number)
            }
            if let next = opening, next.move.isDone {
                takeBack(to: mixer.move(to: next.cursor, next.move, from: soonest(), back: next.back), blending: false)
                opening = nil
                locked {
                    marks = mixer.marks
                    // Asked for again meanwhile: it is on its way there.
                    if asked == next.number { going = nil }
                }
            }
            for song in mixer.takeFailures() { unreadable(set.songs[song]) }
            if mixer.hasFailed {
                failed.store(true, ordering: .releasing)
                for ring in rings { ring.markEnded() }
                return
            }

            if pending.isEmpty {
                pendingStart = mixer.frame
                pending = mixer.render(Self.piece)
                if !blend.isEmpty { mixIn(&pending, blend) }
                blend = []
                locked { marks = mixer.marks }
                if pending.isEmpty, !mixer.hasFailed, !ended {
                    ended = true
                    for ring in rings { ring.markEnded() }
                }
            }
            var written = true
            for ring in rings {
                let from = Int(ring.framesWritten - pendingStart), total = pending.count / channels
                guard from < total else { continue }
                let count = pending.withUnsafeBufferPointer { ring.write(UnsafeBufferPointer(rebasing: $0[(max(0, from) * channels)...])) }
                if from + count < total { written = false }
            }
            if ended, !pending.isEmpty {
                // It goes on after its end: samples first, then the word that there are more.
                ended = false
                for ring in rings { ring.resume() }
            }
            if written, !pending.isEmpty {
                pending = []
            } else {
                Thread.sleep(forTimeInterval: 0.005)
            }
        }
    }

    /// What stood there before goes out under what comes, over 5 ms.
    private func mixIn(_ frames: inout [Float], _ old: [Float]) {
        let count = min(frames.count, old.count) / channels
        for i in 0..<count {
            let t = Float(i + 1) / Float(count + 1)
            for c in 0..<channels { frames[i * channels + c] = old[i * channels + c] * (1 - t) + frames[i * channels + c] * t }
        }
    }
}
