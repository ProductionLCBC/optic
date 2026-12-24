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
        let lengths = (0..<19).map { 150 + Double(($0 * 37) % 101) + 0.123 * Double($0) }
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
        XCTAssertTrue(songs.opened.dropFirst().allSatisfy { $0.patience > 4 }, "each opened with time to try again")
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
        same(render(mixer, s(4)), expected(set, at: Cursor(position: s(8)), s(4), loops: true))
    }

    func test_aSetWithNothingInItIsSilent() {
        let mixer = mixer(FakeSongs.set([]), FakeSongs())
        XCTAssertEqual(mixer.render(2_400), [])
    }
}
