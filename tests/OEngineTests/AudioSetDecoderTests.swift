import AVFoundation
import Foundation
import OCore
import XCTest
@testable import OEngine

/// Spec 13 §9 — the ring gives back what was written and not heard, so `skip`, `back` and a change of the end action sound at
/// once.
final class AudioRingTakeBackTests: XCTestCase {
    private func read(_ ring: AudioRing, _ count: Int) -> [Float] {
        var out: [Float] = [], frame = [Float](repeating: 0, count: ring.channels)
        for _ in 0..<count where frame.withUnsafeMutableBufferPointer({ ring.readFrame(into: $0.baseAddress!) }) { out.append(frame[0]) }
        return out
    }

    func test_whatIsTakenBackIsNeverHeard() {
        let ring = AudioRing(channels: 1, capacityFrames: 100)
        XCTAssertEqual(ring.write((0..<80).map(Float.init)), 80)
        XCTAssertEqual(read(ring, 30), (0..<30).map(Float.init))
        var stood: [Float] = []
        XCTAssertEqual(ring.takeBack(toFrame: 50, keeping: 4) { stood = Array($0) }, 50)
        XCTAssertEqual(stood, [50, 51, 52, 53])
        XCTAssertEqual(ring.framesWritten, 50)
        XCTAssertEqual(ring.write((0..<70).map { Float(1000 + $0) }), 70, "all but what is still to be heard is free")
        let kept: [Float] = (30..<50).map { Float($0) }, again: [Float] = (1000..<1070).map { Float($0) }
        XCTAssertEqual(read(ring, 200), kept + again)
        // Nothing written past it, and a frame already heard.
        XCTAssertEqual(ring.takeBack(toFrame: 500), 120)
        ring.write([1, 2, 3])
        XCTAssertEqual(ring.takeBack(toFrame: 0), 120)
        XCTAssertEqual(read(ring, 10), [])
    }

    /// With a reader going as a device's does, thousands of times: every frame heard was written for its place, by the last
    /// writing that had it, and none is heard twice or lost.
    func test_aReaderGoingMeanwhileNeverHearsAFrameThatWasTakenBack() {
        final class Heard: @unchecked Sendable { var frames: [Float] = []; var stop = false; let lock = NSLock() }
        let ring = AudioRing(channels: 1, capacityFrames: 4_096), heard = Heard()
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            var frame = [Float](repeating: 0, count: 1), got: [Float] = []
            while !heard.lock.withLock({ heard.stop }) || ring.framesAvailable > 0 {
                for _ in 0..<64 where frame.withUnsafeMutableBufferPointer({ ring.readFrame(into: $0.baseAddress!) }) { got.append(frame[0]) }
                usleep(20)
            }
            heard.frames = got
            done.signal()
        }
        thread.start()
        // Each frame says its place; what is written again says it with a half.
        var next: Int64 = 0
        for turn in 0..<4_000 {
            var piece = (0..<256).map { Float((next + Int64($0)) % 100_000) + (turn % 2 == 0 ? 0 : 0.5) }
            while !piece.isEmpty {
                let n = ring.write(piece)
                next += Int64(n)
                piece.removeFirst(n)
                if n == 0 { usleep(50) }
            }
            if turn % 3 == 0 { next = ring.takeBack(toFrame: ring.framesRead + 512) }
        }
        heard.lock.withLock { heard.stop = true }
        done.wait()
        XCTAssertEqual(heard.frames.count, Int(next))
        XCTAssertNil(heard.frames.enumerated().first { Int($0.element) != $0.offset % 100_000 }, "each in its place")
    }
}

/// Spec 13 §9 and §12 — an audio set's sound as the control side has it: on its own thread, into rings a device empties.
final class AudioSetDecoderTests: XCTestCase {
    typealias Cursor = AudioSetTimeline.Cursor

    private func s(_ seconds: Double) -> Int { Int((seconds * 48_000).rounded()) }

    /// Empties a ring as a device does, a buffer at a time, until `count` frames have come or it has ended.
    private func hear(_ rings: [AudioRing], _ count: Int) -> [[Float]] {
        var out = rings.map { _ in [Float]() }, scratch = [Float](repeating: 0, count: 2)
        let end = Date().addingTimeInterval(20)
        while out.contains(where: { $0.count < count }), Date() < end {
            var got = false
            for (i, ring) in rings.enumerated() {
                for _ in 0..<min(512, count - out[i].count) where scratch.withUnsafeMutableBufferPointer({ ring.readFrame(into: $0.baseAddress!) }) {
                    out[i].append(scratch[0])
                    got = true
                }
            }
            if !got {
                if rings.allSatisfy({ $0.isEnded && $0.framesAvailable == 0 }) { break }
                usleep(500)
            }
        }
        return out
    }

    private func decoder(_ set: AudioSet, _ songs: FakeSongs, from: Cursor = Cursor(position: 0), loops: Bool = true, rings: Int = 1,
                         unreadable: @escaping @Sendable (AudioSet.Song) -> Void = { _ in }) -> AudioSetDecoder {
        let decoder = AudioSetDecoder(set: set, from: from, loops: loops, ringCount: rings, open: songs.opener(channels: 2), unreadable: unreadable)
        decoder.start()
        return decoder
    }

    /// Every device gets every sample, and where it is heard is where the set is said to be.
    func test_itFillsEveryRingAndSaysWhereItIs() {
        let set = FakeSongs.set([4, 4], crossfadeMs: 1000), decoder = decoder(set, FakeSongs(), rings: 2)
        defer { decoder.stop() }
        let heard = hear(decoder.rings, s(5))
        XCTAssertEqual(heard[0].count, s(5))
        XCTAssertEqual(heard[0], heard[1])
        XCTAssertEqual(heard[0][s(1)], FakeSongs.sample(0, s(1)), accuracy: 1e-6)
        XCTAssertEqual(heard[0][s(4.5)], FakeSongs.sample(1, s(1.5)), accuracy: 1e-6)
        XCTAssertEqual(decoder.cursor(heard: Int64(s(5))), Cursor(position: s(5)))
        XCTAssertEqual(decoder.cursor(heard: Int64(s(2))), Cursor(position: s(2)))
        // A device's clock runs on past what it was given.
        XCTAssertLessThanOrEqual(decoder.cursor(heard: Int64(s(60))).position, s(5) + 2_400)
    }

    /// "The next song starts from its beginning, over one second": heard within a few hundredths of a second, and shown at once.
    func test_aMoveIsHeardAtOnceAndShownAtOnce() throws {
        let set = FakeSongs.set([20, 20, 20]), songs = FakeSongs(), decoder = decoder(set, songs)
        defer { decoder.stop() }
        _ = hear(decoder.rings, s(2))
        songs.opensSlowly = [1]
        let to = try XCTUnwrap(set.timeline.moved(.skip, from: decoder.cursor(heard: Int64(s(2))), loops: true))
        decoder.move(to: to)
        XCTAssertEqual(decoder.cursor(heard: Int64(s(2))), to, "the song moved to, at once")
        // While its file opens, what plays goes on.
        var heard = hear(decoder.rings, s(1))[0]
        XCTAssertEqual(heard.last ?? 0, FakeSongs.sample(0, s(3) - 1), accuracy: 1e-6)
        XCTAssertEqual(decoder.cursor(heard: Int64(s(3))), to)
        songs.ready(1)
        songs.opensSlowly = []
        XCTAssertTrue(waitUntil(5) { decoder.rings[0].framesWritten < Int64(self.s(3)) + 12_000 && songs.open >= 2 })
        usleep(60_000)
        heard = hear(decoder.rings, s(3))[0]
        let turned = try XCTUnwrap(heard.firstIndex { abs($0 - FakeSongs.sample(0, 0)) > 0.06 })
        XCTAssertLessThan(turned, s(0.8), "it has risen past the one before well within its second")
        XCTAssertGreaterThan(heard.last ?? 0, 0.2)
        let position = decoder.cursor(heard: Int64(s(6)))
        XCTAssertEqual(position.movedTo, 1)
        XCTAssertEqual(Double(position.position - set.timeline.starts[1]) / 48_000, 2.95, accuracy: 0.06, "counted from when it was heard")
        XCTAssertEqual(heard.last ?? 0, FakeSongs.sample(1, position.position - set.timeline.starts[1] - 1), accuracy: 2e-6)
    }

    /// "So two quick presses of Next go two songs on."
    func test_twoQuickPresses() throws {
        let set = FakeSongs.set([20, 20, 20, 20]), decoder = decoder(set, FakeSongs())
        defer { decoder.stop() }
        _ = hear(decoder.rings, s(1))
        for _ in 0..<2 { decoder.move(to: try XCTUnwrap(set.timeline.moved(.skip, from: decoder.cursor(heard: Int64(s(1))), loops: true))) }
        XCTAssertEqual(decoder.cursor(heard: Int64(s(1))).movedTo, 2)
        let heard = hear(decoder.rings, s(3))[0]
        let position = decoder.cursor(heard: Int64(s(4)))
        XCTAssertEqual(position.movedTo, 2)
        XCTAssertEqual(heard.last ?? 0, FakeSongs.sample(2, position.position - set.timeline.starts[2] - 1), accuracy: 2e-6)
    }

    /// The end action changed with the seam already in the ring, both ways, and after all of it was written.
    func test_theEndActionChangedNearTheSeam() {
        let set = FakeSongs.set([3, 3], crossfadeMs: 1000)
        XCTAssertEqual(set.timeline.loopPoint, s(4))
        do {
            let decoder = decoder(set, FakeSongs())
            defer { decoder.stop() }
            var heard = hear(decoder.rings, s(3.8))[0]
            decoder.setLoop(false, heard: Int64(s(3.8)))
            usleep(50_000)
            heard += hear(decoder.rings, s(10))[0]
            XCTAssertEqual(heard.count, s(5), "it plays out, and ends")
            XCTAssertEqual(heard[s(4.5)], FakeSongs.sample(1, s(2.5)), accuracy: 1e-6, "alone, at its own level")
            XCTAssertEqual(decoder.cursor(heard: Int64(s(9))), Cursor(position: s(5)))
            // And again, held at its end: by a new sound from the start, which the control side makes; or before that is heard.
        }
        do {
            let decoder = decoder(set, FakeSongs(), loops: false)
            defer { decoder.stop() }
            var heard = hear(decoder.rings, s(4.9))[0]
            XCTAssertTrue(waitUntil(5) { decoder.rings[0].isEnded })
            decoder.setLoop(true, heard: Int64(s(4.9)))
            XCTAssertTrue(waitUntil(5) { !decoder.rings[0].isEnded })
            heard += hear(decoder.rings, s(2))[0]
            XCTAssertEqual(heard[s(5) - 1], FakeSongs.sample(1, s(3) - 1), accuracy: 1e-6)
            XCTAssertEqual(heard[s(5)], FakeSongs.sample(0, 0), accuracy: 1e-6, "the first song as the last one ends")
            XCTAssertEqual(decoder.cursor(heard: Int64(s(6))), Cursor(position: s(1)))
        }
    }

    /// A move once the set has ended: `back` plays its last song again.
    func test_backFromTheEnd() throws {
        let set = FakeSongs.set([5, 5], crossfadeMs: 1000), decoder = decoder(set, FakeSongs(), loops: false)
        defer { decoder.stop() }
        XCTAssertEqual(hear(decoder.rings, s(30))[0].count, s(9))
        let end = decoder.cursor(heard: Int64(s(40)))
        XCTAssertEqual(end.position, set.timeline.end)
        decoder.move(to: try XCTUnwrap(set.timeline.moved(.back, from: end, loops: false)))
        XCTAssertTrue(waitUntil(5) { !decoder.rings[0].isEnded })
        let heard = hear(decoder.rings, s(2))[0]
        XCTAssertEqual(heard.last ?? 0, FakeSongs.sample(1, s(2) - 1), accuracy: 2e-6)
        XCTAssertEqual(decoder.cursor(heard: Int64(s(11))), Cursor(position: s(6), movedTo: 1))
    }

    func test_songsThatCantBeRead() {
        final class Named: @unchecked Sendable { let lock = NSLock(); var songs: [String] = [] }
        let set = FakeSongs.set([2, 2, 2], crossfadeMs: 500), songs = FakeSongs(), named = Named()
        songs.refuses = [0, 1, 2]
        let decoder = decoder(set, songs) { song in named.lock.withLock { named.songs.append(song.label) } }
        defer { decoder.stop() }
        XCTAssertTrue(waitUntil(5) { decoder.isFailed })
        XCTAssertEqual(named.lock.withLock { named.songs }, ["Song 1", "Song 2", "Song 3"])
        XCTAssertEqual(songs.opened.count, 3, "each tried once")
    }

    /// A stop is heard whatever the set is doing.
    func test_itStopsAfterItsLastSongHasBrokenOff() {
        let set = FakeSongs.set([2, 10], crossfadeMs: 1000), songs = FakeSongs()
        songs.breaksOff = [1: s(0.5)]
        let decoder = decoder(set, songs, loops: false)
        XCTAssertEqual(Double(hear(decoder.rings, s(20))[0].count) / 48_000, 2, accuracy: 0.05)
        XCTAssertTrue(waitUntil(5) { decoder.rings[0].isEnded })
        decoder.stop()
        XCTAssertTrue(waitUntil(5) { songs.open == 0 })
    }

    /// A stop lets go of every file.
    func test_stoppedItLetsGo() {
        let set = FakeSongs.set([20, 3]), songs = FakeSongs(), decoder = decoder(set, songs)
        _ = hear(decoder.rings, s(1))
        XCTAssertGreaterThan(songs.open, 0)
        decoder.stop()
        XCTAssertTrue(waitUntil(5) { songs.open == 0 })
    }
}

/// Spec 13 §9 — one song from its own file: "cut or filled to the length the index gives it, to the sample", wherever it starts,
/// at any rate, and found by its id when its turn comes.
final class SongFileReaderTests: XCTestCase {
    private var folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("o-songs-\(UUID().uuidString)")

    override func setUpWithError() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    /// A file of `seconds` whose every sample says where it is: a slow saw, a click at each half second.
    private func file(_ name: String, seconds: Double, rate: Double, format: AudioFormatID = kAudioFormatLinearPCM) throws -> URL {
        let url = folder.appendingPathComponent(name)
        let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: format, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2]
            .merging(format == kAudioFormatLinearPCM ? [AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false] : [AVEncoderBitRateKey: 192_000]) { $1 })
        let count = Int(seconds * rate)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(count)))
        buffer.frameLength = AVAudioFrameCount(count)
        for c in 0..<2 { for i in 0..<count { buffer.floatChannelData![c][i] = i % Int(rate / 2) < Int(rate / 1000) ? 0.9 : 0.1 } }
        try file.write(from: buffer)
        return url
    }

    private func song(inMs: Int, outMs: Int) -> AudioSet.Song { AudioSet.Song(ref: "song", label: "Song", inMs: inMs, outMs: outMs, gain: 0) }

    private func read(_ reader: SongFileReader, _ count: Int) -> [Float]? {
        guard waitUntil(10, { reader.standing != .opening }), reader.standing == .ready else { return nil }
        var out: [Float] = []
        while out.count < count * 2 {
            guard let more = reader.next(4_800) else { return nil }
            out += more
        }
        return stride(from: 0, to: count * 2, by: 2).map { out[$0] }
    }

    /// Where each click begins, in frames from where the reading did.
    private func clicks(_ samples: [Float]) -> [Int] {
        samples.indices.filter { samples[$0] > 0.5 && ($0 == 0 || samples[$0 - 1] <= 0.5) }
    }

    func test_itStartsWhereItIsAskedToToTheSample() throws {
        let url = try file("a.wav", seconds: 3, rate: 48_000)
        for (inMs, offset) in [(0, 0), (250, 0), (250, 12_345), (0, 100_001)] {
            let song = song(inMs: inMs, outMs: 3000), length = (3000 - inMs) * 48
            let reader = SongFileReader(song: song, from: offset, length: length, channels: 2, patience: 0) { _ in [url] }
            let heard = try XCTUnwrap(read(reader, length - offset))
            let first = inMs * 48 + offset
            XCTAssertEqual(clicks(heard), (0..<6).map { $0 * 24_000 - first }.filter { $0 > 0 } .reduce(into: first % 24_000 < 48 ? [0] : []) { $0.append($1) }, "from \(first)")
        }
    }

    /// 44.1 kHz, AAC, and an MP3's kind of file with no table of its times: to within a sample or two of the rate's own.
    func test_otherRatesAndCodecs() throws {
        for (name, rate, format) in [("b.wav", 44_100.0, kAudioFormatLinearPCM), ("c.m4a", 48_000, kAudioFormatMPEG4AAC), ("d.m4a", 44_100, kAudioFormatMPEG4AAC)] {
            let url = try file(name, seconds: 3, rate: rate, format: format)
            let reader = SongFileReader(song: song(inMs: 1000, outMs: 3000), from: 0, length: 96_000, channels: 2, patience: 0) { _ in [url] }
            let heard = try XCTUnwrap(read(reader, 96_000), name), found = clicks(heard).filter { $0 > 1_000 }
            XCTAssertEqual(found.count, 3, "\(name): \(found)")
            for (got, want) in zip(found, [24_000, 48_000, 72_000]) { XCTAssertEqual(got, want, accuracy: 3, name) }
        }
    }

    /// A file shorter than its entry says is filled, and one longer is cut.
    func test_itIsCutOrFilledToItsLength() throws {
        let url = try file("a.wav", seconds: 1, rate: 48_000)
        let long = SongFileReader(song: song(inMs: 0, outMs: 2000), from: 0, length: 96_000, channels: 2, patience: 0) { _ in [url] }
        let heard = try XCTUnwrap(read(long, 96_000))
        XCTAssertGreaterThan(heard[47_999], 0.05)
        XCTAssertTrue(heard[48_000...].allSatisfy { $0 == 0 })
        let short = SongFileReader(song: song(inMs: 0, outMs: 400), from: 0, length: 19_200, channels: 2, patience: 0) { _ in [url] }
        let cut = try XCTUnwrap(read(short, 24_000))
        XCTAssertTrue(cut[19_200...].allSatisfy { $0 == 0 })
    }

    /// "Each file is found by its id when its turn comes, so a song moved in the Finder meanwhile still plays": asked again until
    /// the walk has found it, and given up in time for the one after it.
    func test_aFileThatMovedIsFoundAndOneThatWentIsGivenUp() throws {
        let url = try file("a.wav", seconds: 1, rate: 48_000), moved = folder.appendingPathComponent("moved.wav")
        try FileManager.default.moveItem(at: url, to: moved)
        final class Place: @unchecked Sendable { let lock = NSLock(); var url: URL; var asks = 0; init(_ url: URL) { self.url = url } }
        let place = Place(url)
        let find: @Sendable (String) -> [URL] = { _ in place.lock.withLock { place.asks += 1; return [place.url] } }
        let reader = SongFileReader(song: song(inMs: 0, outMs: 1000), from: 0, length: 48_000, channels: 2, patience: 5, find: find)
        XCTAssertTrue(waitUntil(5) { place.lock.withLock { place.asks > 0 } })
        XCTAssertEqual(reader.standing, .opening)
        place.lock.withLock { place.url = moved }
        XCTAssertNotNil(read(reader, 48_000))
        let gone = SongFileReader(song: song(inMs: 0, outMs: 1000), from: 0, length: 48_000, channels: 2, patience: 0) { _ in [url] }
        XCTAssertTrue(waitUntil(5) { gone.standing == .failed })
        // One whose volume answers nothing is given up too, though its open never comes back.
        let asleep = SongFileReader(song: song(inMs: 0, outMs: 1000), from: 0, length: 48_000, channels: 2, patience: 0, limit: 0.3) { _ in Thread.sleep(forTimeInterval: 2); return [moved] }
        XCTAssertEqual(asleep.standing, .opening)
        XCTAssertTrue(waitUntil(1) { asleep.standing == .failed })
        Thread.sleep(forTimeInterval: 2.2)
        XCTAssertEqual(asleep.standing, .failed, "and stays so")
        let nowhere = SongFileReader(song: song(inMs: 0, outMs: 1000), from: 0, length: 48_000, channels: 2, patience: 0) { _ in [] }
        XCTAssertTrue(waitUntil(5) { nowhere.standing == .failed })
    }

    /// Numbers no song has, from a damaged file or a hand edit: a song that can't be read, never a stop of the engine.
    func test_absurdNumbers() throws {
        let url = try file("a.wav", seconds: 1, rate: 48_000)
        for (inMs, outMs) in [(Int.max / 2, Int.max), (0, Int.max), (900, 1_000_000_000)] {
            let set = AudioSet(MediaEntry(id: "set:x", path: "", kind: .audioSet, size: 0, tracks: ["sha256:a"]),
                               library: MediaIndex(entries: [MediaEntry(id: "sha256:a", path: "a.wav", kind: .audio, size: 1, durationMs: outMs,
                                                                        defaults: MediaDefaults(trimInMs: inMs, trimOutMs: outMs))]), machine: nil) { _ in true }
            guard let one = set.songs.first else { continue }
            let reader = SongFileReader(song: one, from: 0, length: set.timeline.lengths[0], channels: 2, patience: 0) { _ in [url] }
            XCTAssertTrue(waitUntil(5) { reader.standing != .opening })
            if reader.standing == .ready { XCTAssertNotNil(reader.next(4_800)) }
        }
    }
}
