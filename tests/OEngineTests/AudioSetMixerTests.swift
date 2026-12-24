import Accelerate
import Foundation
import OCore
import XCTest
@testable import OEngine

/// Spec 13 §12, A set playing — "with tones as songs: each song's samples
/// where the timeline has them, over an hour; the level through a crossfade;
/// Loop over the seam; Hold; ...; a seek into a song and into a crossfade;
/// `skip` and `back` ...; two moves within half a second; the end action
/// changed on both sides of the seam; a file gone". The mixing alone, asked for
/// frames as the decoder's thread asks.
final class AudioSetMixerTests: XCTestCase {
    typealias Cursor = AudioSetTimeline.Cursor

    private func s(_ seconds: Double) -> Int { Int((seconds * 48_000).rounded()) }

    private func mixer(_ set: AudioSet, _ songs: FakeSongs, from cursor: Cursor = Cursor(position: 0), loops: Bool = true) -> AudioSetMixer {
        AudioSetMixer(set: set, from: cursor, loops: loops, channels: 1, open: songs.opener())
    }

    /// What the timeline has sounding for `count` frames from a place, each song at its gain.
    private func expected(_ set: AudioSet, at cursor: Cursor, _ count: Int, loops: Bool) -> [Float] {
        let timeline = set.timeline
        var out: [Float] = []
        out.reserveCapacity(count)
        var c = cursor
        while out.count < count {
            let voices = timeline.voices(at: c)
            // Away from a fade, as far as nothing changes: the whole of it at once.
            if voices.count == 1, voices[0].fade == .none, c.movedTo == nil {
                let song = voices[0].song, next = song + 1 < timeline.starts.count ? timeline.starts[song + 1] : (loops ? timeline.loopPoint : timeline.end)
                let n = min(count - out.count, next - c.position)
                if n > 0 {
                    let gain = AudioGraph.linear(set.songs[song].gain)
                    out += FakeSongs.samples(song, voices[0].offset, n).map { $0 * gain }
                    c = timeline.advanced(c, by: n, loops: loops)
                    continue
                }
            }
            var sum: Float = 0
            for v in voices {
                let level: Double
                switch v.fade {
                case .none: level = 1
                case .rising(let t): level = sin(t * .pi / 2)
                case .falling(let t): level = cos(t * .pi / 2)
                }
                sum += FakeSongs.sample(v.song, v.offset) * Float(level) * AudioGraph.linear(set.songs[v.song].gain)
            }
            out.append(sum)
            c = timeline.advanced(c, by: 1, loops: loops)
        }
        return out
    }

    private func same(_ got: [Float], _ want: [Float], within: Float = 2e-6, _ message: String = "", line: UInt = #line) {
        guard got.count == want.count else { return XCTFail("\(got.count) frames of \(want.count) \(message)", line: line) }
        var off = [Float](repeating: 0, count: got.count), worst: Float = 0, at: vDSP_Length = 0
        vDSP_vsub(got, 1, want, 1, &off, 1, vDSP_Length(got.count))
        vDSP_maxmgvi(off, 1, &worst, &at, vDSP_Length(got.count))
        if worst > within { XCTFail("frame \(at): \(got[Int(at)]), not \(want[Int(at)]) \(message)", line: line) }
    }

    private func render(_ mixer: AudioSetMixer, _ frames: Int) -> [Float] {
        var out: [Float] = []
        while out.count < frames {
            let piece = mixer.render(min(2_400, frames - out.count))
            if piece.isEmpty { break }
            out += piece
        }
        return out
    }

    // MARK: - The timeline

    /// Spec 13 §12 — "each song's samples where the timeline has them, over an hour": nineteen songs, their gains their own,
    /// round and round.
    func test_everySampleIsWhereTheTimelineHasItOverAnHour() {
        let lengths = (0..<19).map { (n: Int) -> Double in
            let whole = 150 + (n * 37) % 101
            return Double(whole) + 0.123 * Double(n)
        }
        let set = FakeSongs.set(lengths, gains: (0..<19).map { Double($0 % 4) * -3 })
        let songs = FakeSongs(), mixer = mixer(set, songs)
        var cursor = Cursor(position: 0)
        let piece = 48_000
        for second in 0..<3600 {
            let got = render(mixer, piece)
            // Every fade is held to the sample; a plain stretch of a song, one second in five.
            let plain = set.timeline.voices(at: cursor).count == 1 && set.timeline.voices(at: set.timeline.advanced(cursor, by: piece, loops: true)).count == 1
            if !plain || second % 5 == 0 { same(got, expected(set, at: cursor, piece, loops: true), "second \(second)") }
            cursor = set.timeline.advanced(cursor, by: piece, loops: true)
        }
        XCTAssertLessThanOrEqual(songs.open, 3, "one playing, one to come, one just gone")
        XCTAssertTrue(songs.opened.dropFirst().allSatisfy { $0.patience > 4 }, "each opened with time to try again: \(songs.opened.filter { $0.patience <= 4 })")
    }

    /// "each song's gain follows a quarter of a sine, both at −3 dB in the middle", so two different songs keep one level.
    func test_theLevelThroughACrossfade() {
        let set = FakeSongs.set([20, 20]), mixer = mixer(set, FakeSongs(), from: Cursor(position: s(15)))
        let out = render(mixer, s(6))
        let middle = s(3)
        XCTAssertEqual(out[middle], FakeSongs.sample(0, s(18)) * 0.70711 + FakeSongs.sample(1, s(2)) * 0.70711, accuracy: 1e-5)
        for t in stride(from: 0.0, through: 1, by: 0.1) {
            XCTAssertEqual(pow(sin(t * .pi / 2), 2) + pow(cos(t * .pi / 2), 2), 1, accuracy: 1e-9)
        }
        same(out, expected(set, at: Cursor(position: s(15)), s(6), loops: true))
    }

    func test_aCrossfadeOfNothingOfHalfASongAndOfOneSong() {
        for (lengths, crossfade) in [([3.0, 2], 0), ([3.0, 1, 3], 15_000), ([3.0], 1000), ([0.4, 0.3], 200)] {
            let set = FakeSongs.set(lengths, crossfadeMs: crossfade)
            same(render(mixer(set, FakeSongs()), s(12)), expected(set, at: Cursor(position: 0), s(12), loops: true), "\(lengths) over \(crossfade)")
        }
    }

    func test_holdEndsInSilence() {
        let set = FakeSongs.set([3, 3], crossfadeMs: 1000), mixer = mixer(set, FakeSongs(), loops: false)
        same(render(mixer, s(30)), expected(set, at: Cursor(position: 0), s(5), loops: false))
        XCTAssertEqual(mixer.frame, Int64(s(5)))
        XCTAssertEqual(mixer.render(2_400), [])
    }

    /// "a seek into a song and into a crossfade", and into the last song of one that loops.
    func test_aStartAnywhere() {
        let set = FakeSongs.set([10, 10, 10])
        for seconds in [0.0, 3.21, 6, 7.5, 12.004, 13.1, 17.9] {
            let songs = FakeSongs(), at = Cursor(position: s(seconds))
            same(render(mixer(set, songs, from: at), s(20)), expected(set, at: at, s(20), loops: true), "from \(seconds)")
        }
    }

    // MARK: - skip and back

    /// A move as the decoder's thread makes one: the song opened, then written from a frame a little on.
    private func move(_ mixer: AudioSetMixer, to cursor: Cursor, from frame: Int64) -> Int64 {
        let opening = mixer.opening(for: cursor)
        XCTAssertTrue(opening.isDone)
        return mixer.move(to: cursor, opening, from: frame)
    }

    /// "The next song starts from its beginning, over one second, while the one playing fades out from where it was", with
    /// "nothing of the song before heard", from a frame already made.
    func test_skipFadesOutFromWhereItWasAndInFromTheBeginning() throws {
        let set = FakeSongs.set([20, 20, 20]), songs = FakeSongs(), mixer = mixer(set, songs)
        let before = render(mixer, s(5))
        let to = try XCTUnwrap(set.timeline.moved(.skip, from: Cursor(position: s(4.9)), loops: true))
        let at = Int(move(mixer, to: to, from: Int64(s(4.9))))
        XCTAssertEqual(at, s(4.9), "what was made and not heard is made again")
        let after = render(mixer, s(3))
        same(Array(before[..<at]), expected(set, at: Cursor(position: 0), at, loops: true))
        let want = (0..<s(3)).map { k -> Float in
            let t = Double(k) / 48_000
            let old = t < 1 ? FakeSongs.sample(0, at + k) * Float(cos(t * .pi / 2)) : 0
            return old + FakeSongs.sample(1, k) * Float(sin(min(1, t) * .pi / 2))
        }
        same(after, want, within: 3e-6)
        XCTAssertEqual(mixer.marks.last?.cursor, Cursor(position: s(16), movedTo: 1))
    }

    /// "two moves within half a second": two songs on, each going out from how loud it was, and no jump in level.
    func test_twoMovesInQuickSuccession() throws {
        let set = FakeSongs.set([20, 20, 20, 20]), mixer = mixer(set, FakeSongs())
        var heard = render(mixer, s(5))
        let first = try XCTUnwrap(set.timeline.moved(.skip, from: Cursor(position: s(5)), loops: true))
        _ = move(mixer, to: first, from: Int64(s(5)))
        heard += render(mixer, s(0.4))
        let second = try XCTUnwrap(set.timeline.moved(.skip, from: set.timeline.advanced(first, by: s(0.4), loops: true), loops: true))
        XCTAssertEqual(second.movedTo, 2)
        _ = move(mixer, to: second, from: Int64(s(5.4)))
        heard += render(mixer, s(2))
        for (a, b) in zip(heard[s(4.9)...], heard[s(4.9)...].dropFirst()) { XCTAssertLessThan(abs(a - b), 0.06, "a step a click would be"); if abs(a - b) >= 0.06 { break } }
        let k = s(0.3), risen = Float(sin(0.4 * .pi / 2))
        let want = FakeSongs.sample(0, s(5.7)) * Float(cos(0.7 * .pi / 2)) + FakeSongs.sample(1, s(0.7)) * risen * Float(cos(0.3 * .pi / 2))
            + FakeSongs.sample(2, k) * Float(sin(0.3 * .pi / 2))
        XCTAssertEqual(heard[s(5.7)], want, accuracy: 1e-5)
        same(Array(heard[s(6.5)...]), expected(set, at: Cursor(position: set.timeline.starts[2] + s(1.1), movedTo: 2), s(0.9), loops: true))
    }

    /// `back` to the beginning of the song that plays: the same song twice for a second, each where it is.
    func test_backToTheBeginningOfTheSameSong() throws {
        let set = FakeSongs.set([20, 20]), mixer = mixer(set, FakeSongs())
        _ = render(mixer, s(10))
        let to = try XCTUnwrap(set.timeline.moved(.back, from: Cursor(position: s(10)), loops: true))
        XCTAssertEqual(to, Cursor(position: 0, movedTo: 0))
        _ = move(mixer, to: to, from: Int64(s(10)))
        let out = render(mixer, s(2))
        XCTAssertEqual(out[s(0.5)], (FakeSongs.sample(0, s(10.5)) + FakeSongs.sample(0, s(0.5))) * 0.70711, accuracy: 1e-5)
        XCTAssertEqual(out[s(1.5)], FakeSongs.sample(0, s(1.5)), accuracy: 1e-6)
    }

    /// A move made in the middle of a crossfade: both songs go out from where they were.
    func test_aMoveInTheMiddleOfACrossfade() throws {
        let set = FakeSongs.set([20, 20, 20]), mixer = mixer(set, FakeSongs())
        _ = render(mixer, s(18))
        let to = try XCTUnwrap(set.timeline.moved(.skip, from: Cursor(position: s(18)), loops: true))
        _ = move(mixer, to: to, from: Int64(s(18)))
        let out = render(mixer, s(2))
        let half = Float(cos(0.5 * .pi / 2)), out0 = FakeSongs.sample(0, s(18.5)) * 0.70711 * half, out1 = FakeSongs.sample(1, s(2.5)) * 0.70711 * half
        XCTAssertEqual(out[s(0.5)], out0 + out1 + FakeSongs.sample(to.movedTo ?? 9, s(0.5)) * half, accuracy: 1e-5)
    }

    // MARK: - The end action

    /// "A change of the end action counts for the pass that plays, and a pass starts with its first song", heard a quarter of a
    /// second behind what is made, on both sides of the seam.
    func test_loopAndHoldChangedOnBothSidesOfTheSeam() throws {
        let set = FakeSongs.set([10, 10], crossfadeMs: 2000), t = set.timeline
        XCTAssertEqual(t.loopPoint, s(16))
        // Loop to Hold with the seam made and not heard: the last song goes on alone to its end.
        do {
            let mixer = mixer(set, FakeSongs())
            _ = render(mixer, s(16.2))
            let made = try XCTUnwrap(mixer.setLoop(false, heard: Int64(s(15.9)), from: Int64(s(15.95))))
            XCTAssertEqual(Int(made.frame), s(15.95))
            XCTAssertFalse(made.blends, "nothing it changes has begun")
            same(render(mixer, s(20)), expected(set, at: Cursor(position: s(15.95)), s(2.05), loops: false))
        }
        // The same with the first song already heard coming in: the whole set once more.
        do {
            let mixer = mixer(set, FakeSongs())
            _ = render(mixer, s(16.5))
            let made = try XCTUnwrap(mixer.setLoop(false, heard: Int64(s(16.3)), from: Int64(s(16.35))))
            XCTAssertFalse(made.blends)
            same(render(mixer, s(40)), expected(set, at: Cursor(position: s(0.35), lead: s(2)), s(17.65), loops: false))
        }
        // Heard short of the seam and past it before it can be written again: it holds, and what stood there is mixed in.
        do {
            let mixer = mixer(set, FakeSongs())
            _ = render(mixer, s(16.2))
            let made = try XCTUnwrap(mixer.setLoop(false, heard: Int64(s(15.99)), from: Int64(s(16.04))))
            XCTAssertTrue(made.blends)
            same(render(mixer, s(20)), expected(set, at: Cursor(position: s(16.04)), s(1.96), loops: false))
        }
        // Hold to Loop before the crossfade would have begun: it crosses.
        do {
            let mixer = mixer(set, FakeSongs(), loops: false)
            _ = render(mixer, s(16.2))
            _ = try XCTUnwrap(mixer.setLoop(true, heard: Int64(s(15.9)), from: Int64(s(15.95))))
            same(render(mixer, s(8)), expected(set, at: Cursor(position: s(15.95)), s(8), loops: true))
        }
        // And past it: "brings the first song in as the last one ends".
        do {
            let mixer = mixer(set, FakeSongs(), loops: false)
            _ = render(mixer, s(17))
            _ = try XCTUnwrap(mixer.setLoop(true, heard: Int64(s(16.8)), from: Int64(s(16.85))))
            same(render(mixer, s(8)), expected(set, at: Cursor(position: s(16.85)), s(1.15), loops: false) + expected(set, at: Cursor(position: 0), s(6.85), loops: true))
        }
        // Once it has all been made, and the end not heard.
        do {
            let mixer = mixer(set, FakeSongs(), loops: false)
            _ = render(mixer, s(30))
            _ = try XCTUnwrap(mixer.setLoop(true, heard: Int64(s(17.9)), from: Int64(s(17.95))))
            same(render(mixer, s(3)), expected(set, at: Cursor(position: s(17.95)), s(0.05), loops: false) + expected(set, at: Cursor(position: 0), s(2.95), loops: true))
        }
        XCTAssertNil(mixer(set, FakeSongs()).setLoop(true, heard: 0, from: 0), "no change")
    }

    // MARK: - Songs that can't be read

    /// "A song that can't be read once it is playing is skipped as `skip` does": found out before its turn, so the one after it
    /// is open.
    func test_aSongThatCantBeOpenedIsSkippedInItsTurn() {
        let set = FakeSongs.set([10, 10, 10, 10]), songs = FakeSongs()
        songs.refuses = [1, 2]
        let mixer = mixer(set, songs)
        let out = render(mixer, s(9))
        XCTAssertEqual(mixer.takeFailures(), [1, 2], "each named once")
        same(Array(out[..<s(6)]), expected(set, at: Cursor(position: 0), s(6), loops: true))
        // At its turn, over one second, not the set's four.
        XCTAssertEqual(out[s(6.5)], FakeSongs.sample(0, s(6.5)) * 0.70711 + FakeSongs.sample(3, s(0.5)) * 0.70711, accuracy: 1e-5)
        XCTAssertEqual(out[s(7.5)], FakeSongs.sample(3, s(1.5)), accuracy: 1e-6)
        XCTAssertEqual(mixer.marks.last?.cursor.movedTo, 3)
        XCTAssertEqual(mixer.marks.last?.isMove, false)
        // The next time round they have another try.
        songs.refuses = []
        let later = render(mixer, s(20))
        same(Array(later[s(3.5)...]), expected(set, at: Cursor(position: s(0.5), lead: s(4)), s(16.5), loops: true), within: 3e-6)
        XCTAssertEqual(mixer.takeFailures(), [])
    }

    func test_aFileThatBreaksOffPartway() {
        let set = FakeSongs.set([10, 10]), songs = FakeSongs()
        songs.breaksOff = [0: s(3)]
        let mixer = mixer(set, songs), out = render(mixer, s(6))
        XCTAssertEqual(mixer.takeFailures(), [0])
        let turned = Int(mixer.marks.last?.frame ?? 0)
        XCTAssertGreaterThan(turned, s(2.9))
        XCTAssertLessThanOrEqual(turned, s(3))
        same(Array(out[..<turned]), expected(set, at: Cursor(position: 0), turned, loops: true))
        XCTAssertEqual(out[turned + s(1.5)], FakeSongs.sample(1, s(1.5)), accuracy: 1e-6)
    }

    /// The last song of a set that doesn't loop: the one before it goes out as it always does, and the set has ended.
    func test_theLastSongOfASetThatHoldsCantBeRead() {
        let set = FakeSongs.set([10, 60]), songs = FakeSongs()
        songs.refuses = [1]
        let mixer = mixer(set, songs, loops: false)
        let out = render(mixer, s(100))
        XCTAssertEqual(out.count, s(10))
        XCTAssertEqual(out[s(8)], FakeSongs.sample(0, s(8)) * 0.70711, accuracy: 1e-5)
        XCTAssertEqual(set.timeline.advanced(mixer.marks.last!.cursor, by: 1, loops: false).position, set.timeline.end)
        XCTAssertFalse(mixer.hasFailed)
    }

    private final class Box<T>: @unchecked Sendable { var value: T? }

    /// `work` on a thread of its own, so one that never comes back is a failure and not a test that never ends.
    private func within<T: Sendable>(_ seconds: Double = 20, line: UInt = #line, _ work: @escaping @Sendable () -> T) -> T? {
        let box = Box<T>(), done = DispatchSemaphore(value: 0)
        Thread { box.value = work(); done.signal() }.start()
        guard done.wait(timeout: .now() + seconds) == .success else {
            XCTFail("it never came back", line: line)
            return nil
        }
        return box.value
    }

    /// Found by the review of 2026-12-24: the last song of a set that holds failing once it had begun to come in, which was
    /// skipped over and over for good.
    func test_theLastSongOfASetThatHoldsBreaksOffAsItComesIn() {
        for at in [0.0, 1, 3.9, 5] {
            let out = within { () -> (Int, [Int], Float) in
                let set = FakeSongs.set([10, 60]), songs = FakeSongs()
                songs.breaksOff = [1: Int(at * 48_000)]
                let mixer = AudioSetMixer(set: set, from: Cursor(position: 0), loops: false, channels: 1, open: songs.opener())
                var out: [Float] = []
                while case let piece = mixer.render(2_400), !piece.isEmpty { out += piece }
                return (out.count, mixer.takeFailures(), out[7 * 48_000])
            }
            guard let out else { return }
            XCTAssertEqual(Double(out.0) / 48_000, max(10, 6 + at), accuracy: 0.051, "the song before it goes out as it always does, and the set has ended")
            XCTAssertEqual(out.1, [1])
            XCTAssertGreaterThan(out.2, 0.05)
        }
    }

    /// The same by `skip`, and every song but the first gone at once, as a drive that is pulled out takes them.
    func test_aMoveToALastSongThatCantBeRead() {
        let out = within { () -> (Int, Bool) in
            let set = FakeSongs.set([20, 20, 20]), songs = FakeSongs()
            let mixer = AudioSetMixer(set: set, from: Cursor(position: 0), loops: false, channels: 1, open: songs.opener())
            _ = mixer.render(48_000)
            songs.refuses = [1, 2]
            let to = Cursor(position: set.timeline.starts[1], movedTo: 1)
            _ = mixer.move(to: to, mixer.opening(for: to), from: 48_000)
            var made = 0
            while case let piece = mixer.render(2_400), !piece.isEmpty { made += piece.count }
            return (made, mixer.hasFailed)
        }
        guard let out else { return }
        XCTAssertLessThanOrEqual(out.0, s(1.1), "what played goes out over its second, and the set has ended")
        XCTAssertFalse(out.1)
    }

    /// Walk-in music left on its channel through a service: a set that has ended costs nothing more.
    func test_aSetThatHasEndedKeepsNothingMore() {
        let mixer = mixer(FakeSongs.set([1]), FakeSongs(), loops: false)
        _ = render(mixer, s(2))
        for _ in 0..<5_000 { XCTAssertEqual(mixer.render(2_400), []) }
        XCTAssertLessThan(mixer.remembered, 40)
    }

    /// An end action and a move that come in one breath: the move goes on from the set as the end action left it.
    func test_theEndActionThenAMove() throws {
        let set = FakeSongs.set([10, 10], crossfadeMs: 1000), mixer = mixer(set, FakeSongs())
        _ = render(mixer, s(3))
        _ = try XCTUnwrap(mixer.setLoop(false, heard: mixer.frame, from: mixer.frame))
        _ = move(mixer, to: Cursor(position: s(9), movedTo: 1), from: mixer.frame)
        XCTAssertEqual(mixer.marks.last?.loops, false)
        XCTAssertEqual(render(mixer, s(60)).count, s(10), "it plays out, and ends")
    }

    /// `back` onto a song that can't be read goes on to the one before it, so it is never in the way.
    func test_backPastASongThatCantBeRead() {
        let set = FakeSongs.set([10, 10, 10]), songs = FakeSongs(), mixer = mixer(set, songs, from: Cursor(position: s(12.5)))
        _ = render(mixer, s(1))
        songs.refuses = [1]
        let to = Cursor(position: s(6), movedTo: 1), opening = mixer.opening(for: to)
        _ = mixer.move(to: to, opening, from: mixer.frame, back: true)
        XCTAssertEqual(mixer.marks.last?.cursor, Cursor(position: 0, movedTo: 0))
        XCTAssertEqual(mixer.marks.last?.isMove, true)
        songs.refuses = [0, 1]
        let first = Cursor(position: 0, movedTo: 0)
        _ = render(mixer, s(2))
        _ = mixer.move(to: first, mixer.opening(for: first), from: mixer.frame, back: true)
        XCTAssertEqual(mixer.marks.last?.cursor.movedTo, 2, "with none before it, the next that can")
    }

    /// Songs opened for a turn that a move took away are let go of.
    func test_nothingStaysOpenThatWontBePlayed() throws {
        let set = FakeSongs.set([20, 20, 20, 20, 20]), songs = FakeSongs(), mixer = mixer(set, songs)
        for _ in 0..<12 {
            _ = render(mixer, s(8))
            let to = try XCTUnwrap(set.timeline.moved(.skip, from: try XCTUnwrap(mixer.marks.last).cursor, loops: true))
            _ = move(mixer, to: to, from: mixer.frame)
            _ = render(mixer, s(2))
            XCTAssertLessThanOrEqual(songs.open, 3)
        }
    }

    /// A piece that ends exactly at a song's turn, the song's own start being the next one's.
    func test_aPieceThatEndsAtASongsTurn() {
        let set = FakeSongs.set([11, 11, 11]), songs = FakeSongs(), mixer = mixer(set, songs)
        same(render(mixer, s(40)), expected(set, at: Cursor(position: 0), s(40), loops: true))
        XCTAssertEqual(set.timeline.starts[1] % 2_400, 0)
        XCTAssertEqual(songs.opened.filter { $0.patience == 0 }.count, 1, "only the first is opened as it is needed")
    }

    /// Songs of a few milliseconds, round and round: only so many files open at once.
    func test_aSetOfHardlyAnything() {
        let songs = FakeSongs(), mixer = mixer(FakeSongs.set([0.01], crossfadeMs: 0), songs)
        XCTAssertEqual(render(mixer, s(3)).count, s(3))
        XCTAssertLessThanOrEqual(songs.open, 16)
    }

    /// One that opens after its turn comes in without a click.
    func test_aSongThatOpensLateComesInSoftly() {
        let set = FakeSongs.set([10, 10], crossfadeMs: 0), songs = FakeSongs()
        songs.opensSlowly = [1]
        let mixer = mixer(set, songs)
        _ = render(mixer, s(10.2))
        songs.ready(1)
        let out = render(mixer, s(1))
        XCTAssertLessThan(out[0], 0.002)
        for (a, b) in zip(out[..<s(0.5)], out[1...]) where abs(a - b) > 0.001 { return XCTFail("a step of \(abs(a - b))") }
        XCTAssertEqual(out[s(0.5)], FakeSongs.sample(1, s(0.7)), accuracy: 1e-6)
    }

    /// "when none of a playing set's songs can be read each is tried once, then silent with the badge".
    func test_noneCanBeRead() {
        for loops in [true, false] {
            let set = FakeSongs.set([10, 10, 10]), songs = FakeSongs()
            songs.refuses = [0, 1, 2]
            let mixer = mixer(set, songs, loops: loops)
            XCTAssertEqual(render(mixer, s(5)).filter { $0 != 0 }, [])
            XCTAssertTrue(mixer.hasFailed)
            XCTAssertEqual(mixer.takeFailures(), [0, 1, 2])
            XCTAssertEqual(songs.opened.count, 3)
        }
    }

    /// The first can't: the set begins with the second, at once.
    func test_theFirstSongCantBeRead() {
        let set = FakeSongs.set([10, 10]), songs = FakeSongs()
        songs.refuses = [0]
        let mixer = mixer(set, songs), out = render(mixer, s(3))
        XCTAssertEqual(out[s(2)], FakeSongs.sample(1, s(2)), accuracy: 1e-6)
        XCTAssertEqual(mixer.marks.last?.cursor, Cursor(position: set.timeline.starts[1], movedTo: 1))
    }

    /// One that opens late is silent until it does, and is then where it would have been: "the timeline and the sound never drift
    /// apart".
    func test_aSongThatOpensLateIsInItsPlace() {
        let set = FakeSongs.set([10, 10]), songs = FakeSongs()
        songs.opensSlowly = [1]
        let mixer = mixer(set, songs)
        let out = render(mixer, s(8))
        XCTAssertEqual(out[s(7)], FakeSongs.sample(0, s(7)) * Float(cos(0.25 * .pi / 2)), accuracy: 1e-5, "the song before it alone")
        songs.ready(1)
        same(Array(render(mixer, s(4))[480...]), expected(set, at: Cursor(position: s(8) + 480), s(4) - 480, loops: true))
    }

    /// Whatever is asked of it, in whatever order: next, back, Loop and Hold, heard up to a quarter of a second behind what is
    /// made, with songs that can't be read or open late. It always comes back; a level never jumps; what is heard is the song
    /// it says, at the place it says; and nothing is left open. The numbers are the same every run.
    func test_anythingInAnyOrder() {
        struct Dice: RandomNumberGenerator {
            var state: UInt64
            mutating func next() -> UInt64 {
                state &+= 0x9E37_79B9_7F4A_7C15
                var z = state
                z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
                z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
                return z ^ (z >> 31)
            }
        }
        // `O_SET_SEEDS=100-400` for more of it.
        let asked = (ProcessInfo.processInfo.environment["O_SET_SEEDS"] ?? "0-30").split(separator: "-").compactMap { Int($0) }
        let wrong = within(600) { () -> [String] in
            var wrong: [String] = []
            for seed in (asked.first ?? 0)..<max(asked.first ?? 0, asked.last ?? 30) {
                var dice = Dice(state: UInt64(seed))
                let lengths = (0..<Int.random(in: 1...5, using: &dice)).map { _ in Double.random(in: 1.5...9, using: &dice) }
                let set = FakeSongs.set(lengths, crossfadeMs: [200, 1000, 4000].randomElement(using: &dice) ?? 1000), songs = FakeSongs(), t = set.timeline
                if Int.random(in: 0..<3, using: &dice) == 0 { songs.refuses = Swift.Set(set.songs.indices.filter { _ in Int.random(in: 0..<3, using: &dice) == 0 }) }
                if Int.random(in: 0..<3, using: &dice) == 0 { songs.opensSlowly = [0, 1] }
                songs.softEdges = t.lengths
                let start = Cursor(position: Int.random(in: 0..<t.end, using: &dice))
                let mixer = AudioSetMixer(set: set, from: start, loops: Bool.random(using: &dice), channels: 1, open: songs.opener())
                for song in set.songs.indices { songs.ready(song) }
                var out: [Float] = [], calm = 48_000, said: [String] = ["\(t.starts.map { Double($0) / 48_000 }) to \(Double(t.end) / 48_000), without \(songs.refuses.sorted()), from \(Double(start.position) / 48_000)"]
                var stood: [Float] = []
                func note(_ what: String) { if wrong.count < 12 { wrong.append("seed \(seed) at \(Double(out.count) / 48_000): \(what); \(said)") } }
                for _ in 0..<240 where !mixer.hasFailed {
                    var piece = mixer.render(2_400)
                    // As the decoder's thread does: what stood where an end action changed goes out under what comes.
                    for (i, old) in stood.enumerated() where i < piece.count {
                        let part = Float(i + 1) / Float(stood.count + 1)
                        piece[i] = old * (1 - part) + piece[i] * part
                    }
                    stood = []
                    out += piece
                    for song in [0, 1] where Int.random(in: 0..<6, using: &dice) == 0 { songs.ready(song) }
                    let heard = max(0, mixer.frame - Int64.random(in: 2_400...12_000, using: &dice)), soon = heard + 2_400
                    func cursor(_ frame: Int64) -> Cursor {
                        let mark = mixer.marks.last { $0.isMove || $0.frame <= frame } ?? mixer.marks[0]
                        return t.advanced(mark.cursor, by: Int(max(0, frame - mark.frame)), loops: mark.loops)
                    }
                    let loops = mixer.marks.last?.loops ?? true
                    switch Int.random(in: 0..<24, using: &dice) {
                    case 0, 1, 2:
                        let direction: TrackDirection = Bool.random(using: &dice) ? .skip : .back
                        guard let to = t.moved(direction, from: cursor(heard), loops: loops) else { continue }
                        let opening = mixer.opening(for: to)
                        for song in set.songs.indices { songs.ready(song) }
                        let at = mixer.move(to: to, opening, from: soon, back: direction == .back)
                        out.removeLast(max(0, out.count - Int(at)))
                        stood = []
                        said.append("\(direction) to \(to.movedTo ?? -1) at \(Double(at) / 48_000)")
                        calm = out.count + 50_000
                    case 3:
                        if let made = mixer.setLoop(!loops, heard: heard, from: soon) {
                            if made.blends { stood = Array(out.dropFirst(Int(made.frame)).prefix(AudioSetMixer.blendFrames)) }
                            out.removeLast(max(0, out.count - Int(made.frame)))
                            said.append("\(loops ? "hold" : "loop") at \(Double(made.frame) / 48_000)\(made.blends ? " blending" : "")")
                            if made.blends { calm = max(calm, out.count + 500) }
                        }
                    default:
                        guard !piece.isEmpty, out.count > calm, let last = mixer.marks.last, Int(last.frame) + 50_000 < out.count else { continue }
                        // Calm: the last frame made is the song and the place it is said to be.
                        let voices = t.voices(at: cursor(mixer.frame - 1))
                        guard voices.count == 1, songs.opensSlowly.isEmpty, songs.refuses.isEmpty,
                              voices[0].offset > 480, voices[0].offset < t.lengths[voices[0].song] - 480 else { continue }
                        if abs((out.last ?? 0) - FakeSongs.sample(voices[0].song, voices[0].offset)) > 2e-5 { note("heard \(out.last ?? 0), said song \(voices[0].song) at \(voices[0].offset)") }
                    }
                    if songs.open > 16 { note("\(songs.open) files open") }
                }
                var steps = 0
                for (i, (a, b)) in zip(out, out.dropFirst()).enumerated() where abs(a - b) > 0.0605 && steps < 2 {
                    steps += 1
                    note("a step of \(a) to \(b) at \(Double(i) / 48_000)")
                }
                mixer.close()
                if songs.open != 0 { note("\(songs.open) left open") }
            }
            return wrong
        }
        XCTAssertEqual(wrong ?? [], [])
    }

    func test_aSetWithNothingInItIsSilent() {
        let mixer = mixer(FakeSongs.set([]), FakeSongs())
        XCTAssertEqual(mixer.render(2_400), [])
    }
}
