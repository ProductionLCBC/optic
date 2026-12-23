import Foundation
import XCTest
import OCore
import OFormats
@testable import OEngine

/// Spec 4 §11 as corrected 2026-12-23, Transport — "a pass whose sound ends before its picture is filled with silence to
/// the picture's length, so sound and picture stay together however many passes play". The sound reader on its own, over
/// a clip of one second whose sound stops at 900 ms, a click at 200 ms: 48,000 frames a pass, whatever the file holds.
final class ShortSoundDecoderTests: XCTestCase {
    static let pass = 48_000
    static let click = 9_600

    func decoder(loop: Bool, outMs: Double? = 1000, startMs: Double? = nil) throws -> AudioFileDecoder {
        let decoder = AudioFileDecoder(url: try ClipFixtures.url(for: ClipFixtures.shortSound), inMs: 0, outMs: outMs, loop: loop, startMs: startMs)
        decoder.start()
        return decoder
    }

    /// Reads up to `count` frames as fast as they come: how many, where each click began, and whether the sound ended.
    func read(_ ring: AudioRing, upTo count: Int) -> (read: Int, clicks: [Int], ended: Bool) {
        var scratch = [Float](repeating: 0, count: 2)
        var (read, clicks, lastLoud) = (0, [Int](), -10_000)
        let deadline = Date().addingTimeInterval(10)
        while read < count, Date() < deadline {
            if scratch.withUnsafeMutableBufferPointer({ ring.readFrame(into: $0.baseAddress!) }) {
                if abs(scratch[0]) > 0.5 {
                    if read - lastLoud > 1_000 { clicks.append(read) }
                    lastLoud = read
                }
                read += 1
            } else if ring.isEnded {
                return (read, clicks, true)
            } else {
                Thread.sleep(forTimeInterval: 0.001)
            }
        }
        return (read, clicks, false)
    }

    /// Five passes: each click exactly a second after the last.
    func test_everyPassOfALoopIsAsLongAsThePicture() throws {
        let decoder = try decoder(loop: true)
        defer { decoder.stop() }
        let heard = read(decoder.ring, upTo: Self.pass * 5)
        XCTAssertEqual(heard.clicks, (0..<5).map { $0 * Self.pass + Self.click })
    }

    /// The same with no out-point given, the file's own length being the pass's.
    func test_aPassWithNoOutPointIsAsLongAsTheFile() throws {
        let decoder = try decoder(loop: true, outMs: nil)
        defer { decoder.stop() }
        let heard = read(decoder.ring, upTo: Self.pass * 3)
        XCTAssertEqual(heard.clicks, (0..<3).map { $0 * Self.pass + Self.click })
    }

    /// A sound started partway, by a seek or a move to other outputs: what is left of its first pass is filled, so the
    /// second starts where the picture's does.
    func test_aFirstPassStartedPartwayIsFilledToo() throws {
        let decoder = try decoder(loop: true, startMs: 400)
        defer { decoder.stop() }
        let heard = read(decoder.ring, upTo: Self.pass * 2)
        XCTAssertEqual(heard.clicks, [Self.pass * 600 / 1000 + Self.click, Self.pass * 1600 / 1000 + Self.click])
    }

    /// Without a loop the sound lasts as long as the picture too, then ends; Loop before that end is heard goes on into
    /// the next pass where the picture does.
    func test_aSoundThatDoesNotLoopLastsAsLongAsThePicture() throws {
        let once = try decoder(loop: false)
        defer { once.stop() }
        let heard = read(once.ring, upTo: Self.pass * 2)
        XCTAssertTrue(heard.ended)
        XCTAssertEqual(heard.read, Self.pass)

        let late = try decoder(loop: false)
        defer { late.stop() }
        XCTAssertEqual(read(late.ring, upTo: Self.pass * 95 / 100).clicks, [Self.click], "950 ms in, past the end of its sound")
        late.setLoop(true)
        XCTAssertTrue(waitUntil(5) { !late.ring.isEnded }, "the reader goes on, 50 ms of its pass still to be heard")
        XCTAssertEqual(read(late.ring, upTo: Self.pass).clicks, [Self.pass * 5 / 100 + Self.click], "the next pass starts at the out-point")
    }
}

/// The same with its picture, over Metal with the real decoders and the software audio device, the sound pulled a tick's
/// worth at a time: at every click, in each of five passes, the picture is at 200 ms of its own pass.
final class ShortSoundEngineTests: XCTestCase {
    static let id = "sha256:" + String(repeating: "5407beef", count: 8)

    func test_aLoopWhoseSoundIsShorterThanItsPictureStaysInSyncOverFivePasses() throws {
        let metal = try MetalHarness.backend()
        let url = try ClipFixtures.url(for: ClipFixtures.shortSound)
        var library = try EngineFixtures.library()
        library.mediaIndex.add(MediaEntry(id: Self.id, path: url.lastPathComponent, kind: .video, size: 1, durationMs: 1000, fps: FrameRate(num: 30),
                                          width: 320, height: 180, hasAudio: true, codec: "avc1"))
        let engine = try HeadlessEngine(library: library, machine: EngineFixtures.spikeMachine(mainSize: Size(width: 480, height: 270)),
                                        media: MediaFolders(mediaRoot: ClipFixtures.folder), metal: metal)
        // Only the channel is read, at each click: the outputs aren't read back at every tick.
        for sink in engine.sinks.values { sink.capture = nil }
        XCTAssertNil(engine.send("channel 1 write media \(Self.id) loop"))
        for _ in 0..<300 {
            engine.tick()
            if engine.control.model.channels[1]?.live.media?.ready == true { break }
            Thread.sleep(forTimeInterval: 0.01)
        }
        let ring = try XCTUnwrap(engine.control.model.channels[1]?.live.media?.audioDecoder?.ring)
        XCTAssertTrue(waitUntil(5) { ring.framesAvailable >= AudioGraph.prerollFrames })

        // At each click heard: the picture's place in its pass, and the frame on the channel.
        var clicks: [(ms: Double, frame: Int?)] = []
        var quiet = 100
        for _ in 0..<310 {
            XCTAssertTrue(waitUntil(5) { ring.framesAvailable >= 800 })
            let loud = engine.pullAudio(frames: 800).contains { abs($0) > 0.3 }
            Thread.sleep(forTimeInterval: 0.002)
            engine.tick()
            quiet += 1
            guard loud, quiet > 10 else { continue }
            quiet = 0
            guard case .instance(_, let ms)? = engine.lastPlan?.channelPasses.first(where: { $0.channel == 1 })?.incoming.source else { return XCTFail("live") }
            let frame = metal.readback(engine.control.channelTextures[1] ?? .none).flatMap { FixtureMedia.frameIndex(in: $0) }
            clicks.append((ms.truncatingRemainder(dividingBy: 1000), frame))
        }
        XCTAssertEqual(clicks.count, 5, "a click a pass: \(clicks)")
        for (pass, click) in clicks.enumerated() {
            XCTAssertEqual(click.ms, 200, accuracy: 2 * 1000.0 / 60, "pass \(pass + 1): the picture's place when the click is heard")
            XCTAssertEqual(Double(click.frame ?? -1), 6, accuracy: 1, "pass \(pass + 1): the frame shown")
        }
        XCTAssertEqual(engine.engine.audio?.underruns, 0)
    }
}
