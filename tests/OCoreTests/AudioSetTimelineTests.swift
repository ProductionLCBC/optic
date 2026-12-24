import Foundation
import XCTest
@testable import OCore

/// Spec 13 §9, How it plays — "Its timeline. Each song runs from its own In to
/// its own Out, and starts one crossfade before the last one ends, or half of
/// the shorter of the two when that is less. The first starts at 0. Each is
/// cut or filled to the length the index gives it, to the sample". Spec 13
/// §12, A set's timeline: "Crossfades, one longer than half a song, 0, one
/// song, the same song twice, trims, missing songs; its length"; and which
/// song is playing and where `skip` and `back` go.
final class AudioSetTimelineTests: XCTestCase {
    typealias S = AudioSetSample
    typealias Timeline = AudioSetTimeline
    typealias Cursor = AudioSetTimeline.Cursor

    /// Seconds as samples.
    func s(_ seconds: Double) -> Int { Int(seconds * 48_000) }

    /// Morning 200 s, Tide 120 s, Ocean 90 s, crossing over 4 s.
    let walkIn = Timeline(lengthsMs: [200_000, 120_000, 90_000], crossfadeMs: 4000)

    // MARK: - Where each song starts, and how long the set is

    func test_eachSongStartsOneCrossfadeBeforeTheLastEnds() {
        XCTAssertEqual(walkIn.starts, [0, s(196), s(312)])
        XCTAssertEqual(walkIn.end, s(402))
        XCTAssertEqual(walkIn.overlaps, [s(4), s(4), s(4)], "the last is the last song into the first")
        // "with Loop, it runs to where the first song starts again".
        XCTAssertEqual(walkIn.length(loops: false), s(402))
        XCTAssertEqual(walkIn.length(loops: true), s(398))
        XCTAssertEqual(walkIn.lengthMs(loops: true), 398_000)
        XCTAssertEqual(walkIn.startsMs, [0, 196_000, 312_000])
        XCTAssertEqual(walkIn.spanMs(of: 1).start, 196_000)
        XCTAssertEqual(walkIn.spanMs(of: 1).end, 316_000)
    }

    /// "or half of the shorter of the two when that is less".
    func test_aCrossfadeIsNeverOverHalfTheShorterSong() {
        let short = Timeline(lengthsMs: [60_000, 5_000, 60_000], crossfadeMs: 15_000)
        XCTAssertEqual(short.overlaps, [s(2.5), s(2.5), s(15)])
        XCTAssertEqual(short.starts, [0, s(57.5), s(60)], "the short song's two fades meet in its middle, and never cross")
        XCTAssertEqual(short.end, s(120))
        let odd = Timeline(lengthsMs: [3, 60_000], crossfadeMs: 4000)
        XCTAssertEqual(odd.overlaps[0], 72, "144 samples: half, in whole samples")
        XCTAssertEqual(odd.startsMs, [0, 2], "72 samples is 1.5 ms, written to the nearest")
    }

    func test_withNoCrossfadeOneSongPlaysStraightAfterAnother() {
        let plain = Timeline(lengthsMs: [200_000, 120_000], crossfadeMs: 0)
        XCTAssertEqual(plain.starts, [0, s(200)])
        XCTAssertEqual(plain.length(loops: true), s(320))
        XCTAssertEqual(plain.length(loops: false), s(320))
        XCTAssertEqual(plain.voices(at: Cursor(position: s(200) - 1)), [.init(song: 0, offset: s(200) - 1, fade: .none)])
        XCTAssertEqual(plain.voices(at: Cursor(position: s(200))), [.init(song: 1, offset: 0, fade: .none)])
    }

    func test_oneSongCrossesIntoItself() {
        let one = Timeline(lengthsMs: [60_000], crossfadeMs: 4000)
        XCTAssertEqual(one.starts, [0])
        XCTAssertEqual(one.length(loops: true), s(56))
        XCTAssertEqual(one.length(loops: false), s(60))
        let again = one.advanced(Cursor(position: s(55)), by: s(3), loops: true)
        XCTAssertEqual(again, Cursor(position: s(2), lead: s(4)))
        XCTAssertEqual(one.voices(at: again), [.init(song: 0, offset: s(58), fade: .falling(0.5)), .init(song: 0, offset: s(2), fade: .rising(0.5))])
    }

    func test_aSetWithNothingToPlayIsSilentAndHasNoLength() {
        let none = Timeline(lengthsMs: [], crossfadeMs: 4000)
        XCTAssertEqual(none.length(loops: true), 0)
        XCTAssertEqual(none.voices(at: Cursor(position: 0)), [])
        XCTAssertNil(none.song(at: Cursor(position: 0)))
        XCTAssertNil(none.moved(.skip, from: Cursor(position: 0), loops: true))
        XCTAssertEqual(none.advanced(Cursor(position: 0), by: 1_000_000, loops: true), Cursor(position: 0), "and never spins")
    }

    /// A length a damaged file or a hand edit gives is held to what a sound can be, and never overflows; a crossfade is held
    /// to "0 to 15,000".
    func test_absurdNumbersAreHeld() {
        let absurd = Timeline(lengthsMs: Array(repeating: Int.max, count: 40) + [Int.min, 60_000], crossfadeMs: Int.max)
        XCTAssertGreaterThan(absurd.end, 0)
        XCTAssertEqual(absurd.lengths[40], 0)
        XCTAssertEqual(absurd.overlaps[0], s(15))
        XCTAssertNotNil(absurd.song(at: Cursor(position: absurd.end)))
        XCTAssertEqual(absurd.advanced(Cursor(position: 0), by: Int.max / 4, loops: false).position, absurd.end)
        XCTAssertEqual(Timeline(lengthsMs: [60_000, 60_000], crossfadeMs: 20_000).overlaps[0], s(15))
        XCTAssertEqual(absurd.seeking(toMs: Int.max, loops: false).position, absurd.end)
    }

    // MARK: - What sounds when

    func test_whatSoundsThroughACrossfade() {
        XCTAssertEqual(walkIn.voices(at: Cursor(position: s(100))), [.init(song: 0, offset: s(100), fade: .none)])
        XCTAssertEqual(walkIn.voices(at: Cursor(position: s(196))), [.init(song: 0, offset: s(196), fade: .falling(0)), .init(song: 1, offset: 0, fade: .rising(0))])
        XCTAssertEqual(walkIn.voices(at: Cursor(position: s(198))),
                       [.init(song: 0, offset: s(198), fade: .falling(0.5)), .init(song: 1, offset: s(2), fade: .rising(0.5))], "the middle")
        XCTAssertEqual(walkIn.voices(at: Cursor(position: s(200))), [.init(song: 1, offset: s(4), fade: .none)], "the first has ended")
        // The last song of a pass that doesn't loop has no fade, and after it there is silence.
        XCTAssertEqual(walkIn.voices(at: Cursor(position: s(400))), [.init(song: 2, offset: s(88), fade: .none)])
        XCTAssertEqual(walkIn.voices(at: Cursor(position: s(402))), [])
    }

    /// "Loop ... crosses the last song into the first and goes on, its position back to 0 as the first song starts".
    func test_theSeamOfALoop() {
        let seam = walkIn.advanced(Cursor(position: s(397)), by: s(1), loops: true)
        XCTAssertEqual(seam, Cursor(position: 0, lead: s(4)))
        XCTAssertEqual(walkIn.voices(at: seam), [.init(song: 2, offset: s(86), fade: .falling(0)), .init(song: 0, offset: 0, fade: .rising(0))])
        let later = walkIn.advanced(seam, by: s(3), loops: true)
        XCTAssertEqual(walkIn.voices(at: later), [.init(song: 2, offset: s(89), fade: .falling(0.75)), .init(song: 0, offset: s(3), fade: .rising(0.75))])
        XCTAssertEqual(walkIn.voices(at: walkIn.advanced(seam, by: s(4), loops: true)), [.init(song: 0, offset: s(4), fade: .none)])
        // The first pass starts clean, and so does the place a seek lands.
        XCTAssertEqual(walkIn.voices(at: Cursor(position: 0)), [.init(song: 0, offset: 0, fade: .none)])
    }

    /// Hold "ends in silence": the position stays at the end.
    func test_aPassThatDoesntLoopEnds() {
        XCTAssertEqual(walkIn.advanced(Cursor(position: s(400)), by: s(10), loops: false), Cursor(position: s(402)))
        XCTAssertEqual(walkIn.advanced(Cursor(position: s(402)), by: s(10), loops: false), Cursor(position: s(402)))
    }

    /// "Loop changed to Hold while the first song is already coming in plays the whole set once more; and Hold changed to
    /// Loop when the last song is past the point where the crossfade would have begun brings the first song in as the last
    /// one ends."
    func test_anEndActionChangedAtTheSeam() {
        let comingIn = walkIn.advanced(Cursor(position: s(397)), by: s(2), loops: true)
        XCTAssertEqual(comingIn, Cursor(position: s(1), lead: s(4)))
        XCTAssertEqual(walkIn.advanced(comingIn, by: s(500), loops: false), Cursor(position: s(402), lead: s(4)), "once more, then silence")
        // Loop to Hold before the seam: this pass is the last.
        XCTAssertEqual(walkIn.advanced(Cursor(position: s(397)), by: s(2), loops: false), Cursor(position: s(399)))
        // Hold to Loop past it: no crossfade is left to make.
        XCTAssertEqual(walkIn.nextPass(after: s(399), loops: true), .init(at: s(402), lead: 0))
        XCTAssertEqual(walkIn.advanced(Cursor(position: s(399)), by: s(3), loops: true), Cursor(position: 0))
        XCTAssertEqual(walkIn.nextPass(after: s(398), loops: true), .init(at: s(398), lead: s(4)), "at the point itself it is made")
        XCTAssertNil(walkIn.nextPass(after: s(300), loops: false))
        // A set that had ended in silence starts again at once.
        XCTAssertEqual(walkIn.advanced(Cursor(position: s(402)), by: s(1), loops: true), Cursor(position: s(1)))
    }

    /// An hour of it, a tenth of a second at a time: the same place as in one step, and the arithmetic's own.
    func test_overAnHour() {
        var cursor = Cursor(position: 0)
        for _ in 0..<36_000 { cursor = walkIn.advanced(cursor, by: 4800, loops: true) }
        XCTAssertEqual(cursor, walkIn.advanced(Cursor(position: 0), by: 36_000 * 4800, loops: true))
        XCTAssertEqual(cursor.position, (36_000 * 4800) % s(398))
        XCTAssertEqual(cursor.lead, s(4))
    }

    // MARK: - The song playing

    /// "The song playing is the last to have come halfway through its crossfade".
    func test_theSongPlayingChangesHalfwayThroughItsCrossfade() {
        XCTAssertEqual(walkIn.song(at: Cursor(position: 0)), 0)
        XCTAssertEqual(walkIn.song(at: Cursor(position: s(198) - 1)), 0)
        XCTAssertEqual(walkIn.song(at: Cursor(position: s(198))), 1)
        XCTAssertEqual(walkIn.song(at: Cursor(position: s(314))), 2)
        XCTAssertEqual(walkIn.song(at: Cursor(position: s(402))), 2, "the last, once it has ended")
        // Over the seam the last song is still the one playing until the first is halfway in.
        XCTAssertEqual(walkIn.song(at: Cursor(position: s(2) - 1, lead: s(4))), 2)
        XCTAssertEqual(walkIn.song(at: Cursor(position: s(2), lead: s(4))), 0)
        XCTAssertEqual(walkIn.song(at: Cursor(position: s(1))), 0, "a pass that started clean")
        // With no crossfade it changes on the sample.
        let plain = Timeline(lengthsMs: [200_000, 120_000], crossfadeMs: 0)
        XCTAssertEqual(plain.song(at: Cursor(position: s(200) - 1)), 0)
        XCTAssertEqual(plain.song(at: Cursor(position: s(200))), 1)
    }

    // MARK: - skip and back

    func test_skipIsTheNextSongFromItsBeginning() {
        XCTAssertEqual(walkIn.moved(.skip, from: Cursor(position: s(50)), loops: true), Cursor(position: s(196), movedTo: 1))
        XCTAssertEqual(walkIn.moved(.skip, from: Cursor(position: s(200)), loops: true), Cursor(position: s(312), movedTo: 2))
        // "On the last song, the first with Loop, otherwise nothing".
        XCTAssertEqual(walkIn.moved(.skip, from: Cursor(position: s(350)), loops: true), Cursor(position: 0, movedTo: 0))
        XCTAssertNil(walkIn.moved(.skip, from: Cursor(position: s(350)), loops: false))
        // Early in a crossfade the song playing is still the one going out, so Next is the one coming in, from its beginning.
        XCTAssertEqual(walkIn.moved(.skip, from: Cursor(position: s(197)), loops: true), Cursor(position: s(196), movedTo: 1))
    }

    func test_backIsThisSongOrTheOneBefore() {
        // "More than three seconds into a song, that song from its beginning; otherwise the one before (choice OP-11)."
        XCTAssertEqual(walkIn.moved(.back, from: Cursor(position: s(196) + s(3) + 1), loops: true), Cursor(position: s(196), movedTo: 1))
        XCTAssertEqual(walkIn.moved(.back, from: Cursor(position: s(196) + s(3)), loops: true), Cursor(position: 0, movedTo: 0), "three seconds exactly")
        // "On the first song, its beginning."
        XCTAssertEqual(walkIn.moved(.back, from: Cursor(position: s(1)), loops: true), Cursor(position: 0, movedTo: 0))
        XCTAssertEqual(walkIn.moved(.back, from: Cursor(position: s(90)), loops: false), Cursor(position: 0, movedTo: 0))
        // Over the seam, with the last song still the one playing, 87 seconds into it.
        XCTAssertEqual(walkIn.moved(.back, from: Cursor(position: s(1), lead: s(4)), loops: true), Cursor(position: s(312), movedTo: 2))
        // Ended in silence, it starts the last song again.
        XCTAssertEqual(walkIn.moved(.back, from: Cursor(position: s(402)), loops: false), Cursor(position: s(312), movedTo: 2))
    }

    /// "after a move, the song moved to, at once. So two quick presses of Next go two songs on."
    func test_twoQuickMovesGoTwoSongs() throws {
        let once = try XCTUnwrap(walkIn.moved(.skip, from: Cursor(position: s(50)), loops: true))
        XCTAssertEqual(walkIn.song(at: once), 1, "though it is only just coming in")
        let soon = walkIn.advanced(once, by: s(0.4), loops: true)
        XCTAssertEqual(walkIn.song(at: soon), 1)
        XCTAssertEqual(walkIn.moved(.skip, from: soon, loops: true), Cursor(position: s(312), movedTo: 2))
        XCTAssertEqual(walkIn.moved(.back, from: soon, loops: true), Cursor(position: 0, movedTo: 0))
    }

    /// "A move never plays the end of the song before it, as a seek to the same moment would."
    func test_aMoveHasNothingOfTheSongBefore() throws {
        let moved = try XCTUnwrap(walkIn.moved(.skip, from: Cursor(position: s(50)), loops: true))
        XCTAssertEqual(walkIn.voices(at: moved), [.init(song: 1, offset: 0, fade: .none)], "its fade is the move's, not the set's")
        XCTAssertEqual(walkIn.voices(at: walkIn.advanced(moved, by: s(2), loops: true)), [.init(song: 1, offset: s(2), fade: .none)])
        XCTAssertEqual(walkIn.voices(at: Cursor(position: s(198))).count, 2, "a seek there plays both")
        // From there the set goes on as it would have.
        let onward = walkIn.advanced(moved, by: s(118), loops: true)
        XCTAssertEqual(walkIn.song(at: onward), 2)
        XCTAssertEqual(walkIn.voices(at: onward), [.init(song: 1, offset: s(118), fade: .falling(0.5)), .init(song: 2, offset: s(2), fade: .rising(0.5))])
        let around = walkIn.advanced(moved, by: s(210), loops: true)
        XCTAssertEqual(around, Cursor(position: s(8), lead: s(4)), "a new pass has forgotten the move")
    }

    func test_aSeekIsHeldInsideTheSet() {
        XCTAssertEqual(walkIn.seeking(toMs: 198_000, loops: true), Cursor(position: s(198)))
        XCTAssertEqual(walkIn.seeking(toMs: -5, loops: true), Cursor(position: 0))
        XCTAssertEqual(walkIn.seeking(toMs: 500_000, loops: true), Cursor(position: s(398)))
        XCTAssertEqual(walkIn.seeking(toMs: 500_000, loops: false), Cursor(position: s(402)))
    }

    // MARK: - A set as a write takes it

    func taken(_ change: (inout Library) -> Void = { _ in }, gone: Set<String> = []) throws -> AudioSet {
        var (library, machine) = S.roots()
        change(&library)
        let entry = try XCTUnwrap(library.mediaIndex.entry(S.walkIn))
        return AudioSet(entry, library: library.mediaIndex, machine: machine.mediaLocal, isPresent: { !gone.contains($0.id) })
    }

    func set(_ id: String, _ library: inout Library, _ change: (inout MediaEntry) -> Void) {
        if let i = library.mediaIndex.position(of: id) { change(&library.mediaIndex.entries[i]) }
    }

    /// "A write takes the set as it is then: its songs, their order, trims and gains, and the crossfade."
    func test_aSetIsItsSongsWithTheirTrimsAndGains() throws {
        let whole = try taken()
        XCTAssertEqual(whole.songs.map(\.ref), Array(S.songs.prefix(3)))
        XCTAssertEqual(whole.songs.map(\.label), ["Morning", "Tide", "Ocean"], "its file's name, without the extension")
        XCTAssertEqual(whole.timeline, walkIn)
        XCTAssertEqual(whole.leftOut, [])
        let trimmed = try taken { library in
            self.set(S.songs[1], &library) { $0.defaults = MediaDefaults(trimInMs: 10_000, trimOutMs: 70_000, gain: -6, syncOffsetMs: 40) }
            self.set(S.walkIn, &library) { $0.crossfadeMs = 0; $0.tracks = [S.songs[1], S.songs[0], S.songs[1]] }
        }
        XCTAssertEqual(trimmed.songs[0], AudioSet.Song(ref: S.songs[1], label: "Tide", inMs: 10_000, outMs: 70_000, gain: -6))
        XCTAssertEqual(trimmed.songs[0], trimmed.songs[2], "the same song twice")
        XCTAssertEqual(trimmed.timeline, Timeline(lengthsMs: [60_000, 200_000, 60_000], crossfadeMs: 0))
        // An out-point past what the file holds ends where the file does.
        let past = try taken { library in self.set(S.songs[2], &library) { $0.defaults.trimOutMs = 500_000 } }
        XCTAssertEqual(past.songs[2].outMs, 90_000)
    }

    /// "A song that is missing, or that a replace turned into something that isn't sound, is left out as the write lands".
    func test_aSongThatCantPlayIsLeftOut() throws {
        let short = try taken(gone: [S.songs[1]])
        XCTAssertEqual(short.songs.map(\.label), ["Morning", "Ocean"])
        XCTAssertEqual(short.leftOut, [S.songs[1]])
        XCTAssertEqual(short.timeline, Timeline(lengthsMs: [200_000, 90_000], crossfadeMs: 4000))
        let picture = try taken { $0.mediaIndex.replaced[S.songs[0]] = FixtureLibrary.dawn }
        XCTAssertEqual(picture.songs.map(\.label), ["Tide", "Ocean"])
        let instead = try taken { $0.mediaIndex.replaced[S.songs[0]] = S.songs[3] }
        XCTAssertEqual(instead.songs.map(\.ref), [S.songs[3], S.songs[1], S.songs[2]], "the song it resolves to")
        // One whose length isn't known, or whose In is past its end, has nothing to place.
        let blank = try taken { library in
            self.set(S.songs[0], &library) { $0.durationMs = nil }
            self.set(S.songs[1], &library) { $0.defaults.trimInMs = 130_000 }
        }
        XCTAssertEqual(blank.songs.map(\.label), ["Ocean"])
        XCTAssertEqual(blank.leftOut, [S.songs[0], S.songs[1]])
        XCTAssertEqual(try taken(gone: Set(S.songs)).songs, [])
    }

    /// Spec 13 §8 and §9 — "The engine works it out, and the `media` query and the `channels` topic give it".
    func test_theCatalogGivesASetsLength() throws {
        let (library, machine) = S.roots()
        func item(_ library: Library, gone: Set<String> = []) -> [String: JSONValue]? {
            MediaCatalog.entries(library: library, machine: machine, files: { gone.contains($0.path) ? .absent : .unhashed }, tile: { _ in nil })
                .compactMap(\.objectValue).first { $0["id"] == .string(S.walkIn) }
        }
        XCTAssertEqual(item(library)?["durationMs"], .number(398_000), "it loops")
        XCTAssertEqual(item(library)?["presence"], .string("ok"))
        var held = library
        set(S.walkIn, &held) { $0.defaults.loop = false }
        XCTAssertEqual(item(held)?["durationMs"], .number(402_000))
        XCTAssertEqual(item(library, gone: Set((0..<3).map(S.path)))?["presence"], .string("missing"))
        XCTAssertEqual(item(library, gone: Set((0..<3).map(S.path)))?["durationMs"], .null)
        XCTAssertNil(item(library)?["needs"], "a video's alone")
    }
}
