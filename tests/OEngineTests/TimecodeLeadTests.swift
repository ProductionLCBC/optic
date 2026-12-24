import AVFoundation
import XCTest
import OCore
@testable import OEngine

/// Spec 12 §5 — "The lead is 500 ms; a reader that misses it is opened again with twice the lead, up to two seconds. ...
/// Area 30 set these two numbers by how long readers take". How it was measured, and can be again.
///
/// `O_START_FILES=<paths, one a line> swift test -c release --filter TimecodeLeadTests`, over files kept out of the
/// repository (licensed media), each named by its codec and size alone. A move opens a second reader, picture and
/// sound, while the file plays on: so each is opened at twelve spots through the whole file with the same file playing
/// beside it, and timed until both could be put on, its first frame decoded and 20 ms of its sound in the ring.
final class TimecodeLeadTests: XCTestCase {
    private static let spots = 12

    /// The file playing at its speed on a thread of its own, as the channel's own reader does while another opens.
    private final class Playing: @unchecked Sendable {
        let source: VideoFileSource
        private let lock = NSLock()
        private var stopped = false

        init(_ url: URL, fromMs: Double) {
            source = VideoFileSource(url: url, inMs: 0, outMs: nil, loop: true, device: nil, startMs: fromMs)
            source.start()
            let thread = Thread { [self] in
                while !source.isReady, !isStopped { usleep(1000) }
                let began = DispatchTime.now().uptimeNanoseconds
                var frame = PickedFrame()
                while !isStopped {
                    _ = source.pick(mediaTimeMs: fromMs + Double(DispatchTime.now().uptimeNanoseconds - began) / 1e6, into: &frame)
                    usleep(16_000)
                }
                frame.clear()
                source.release()
            }
            thread.start()
        }

        private var isStopped: Bool { lock.withLock { stopped } }
        func stop() { lock.withLock { stopped = true } }
    }

    private struct Kind {
        var name: String
        var ready: [Double] = []
        var picture: [Double] = []
        var sound: [Double] = []
    }

    func test_howLongAReaderTakesToOpenAhead() throws {
        guard let list = ProcessInfo.processInfo.environment["O_START_FILES"], !list.isEmpty else {
            throw XCTSkip("set O_START_FILES to video files to time readers opened partway")
        }
        var kinds: [Kind] = []
        for path in list.split(separator: "\n").map(String.init) {
            let url = URL(fileURLWithPath: path)
            let stream = try AVAssetReaderDemuxer().open(url, startMs: 0)
            let about = stream.description
            stream.close()
            var kind = Kind(name: "\(about.codec) \(about.size.width) x \(about.size.height), \(String(format: "%.2f", about.rate)) fps")
            let hasSound = !AVURLAsset(url: url).tracks(withMediaType: .audio).isEmpty
            let playing = Playing(url, fromMs: about.durationMs / 3)
            usleep(400_000)
            for n in 0..<Self.spots {
                // Off the round numbers, where a keyframe is likelier.
                let at = about.durationMs * (Double(n) + 0.37) / Double(Self.spots)
                guard at < about.durationMs - 500 else { continue }
                let began = DispatchTime.now().uptimeNanoseconds
                let source = VideoFileSource(url: url, inMs: 0, outMs: nil, loop: false, device: nil, startMs: at)
                source.start()
                let decoder = hasSound ? AudioFileDecoder(url: url, inMs: 0, outMs: nil, loop: false, channels: 2, ringCount: 1, startMs: at) : nil
                decoder?.start()
                func soundIn() -> Bool {
                    guard let decoder, !decoder.isFailed else { return true }
                    return decoder.rings.allSatisfy { $0.framesAvailable >= AudioGraph.prerollFrames || $0.isEnded }
                }
                var picture = 0.0, sound = 0.0
                while picture == 0 || sound == 0 {
                    let ms = Double(DispatchTime.now().uptimeNanoseconds - began) / 1e6
                    if picture == 0, source.isReady || source.isFailed { picture = ms }
                    if sound == 0, soundIn() { sound = ms }
                    if ms > 30_000 { break }
                    usleep(200)
                }
                XCTAssertTrue(source.isReady, kind.name)
                source.release()
                decoder?.stop()
                kind.picture.append(picture)
                if hasSound { kind.sound.append(sound) }
                kind.ready.append(max(picture, sound))
                usleep(60_000)
            }
            playing.stop()
            if let n = kinds.firstIndex(where: { $0.name == kind.name }) {
                kinds[n].ready += kind.ready
                kinds[n].picture += kind.picture
                kinds[n].sound += kind.sound
            } else {
                kinds.append(kind)
            }
        }
        func part(_ values: [Double], _ share: Double) -> Double {
            let sorted = values.sorted()
            return sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count) * share))]
        }
        for kind in kinds {
            print(String(format: "lead: %@: %d opens, ready in %.0f ms (half), %.0f (nine in ten), %.0f (worst); its picture %.0f and its sound %.0f at worst; %d past the lead",
                         kind.name, kind.ready.count, part(kind.ready, 0.5), part(kind.ready, 0.9), kind.ready.max() ?? 0, kind.picture.max() ?? 0,
                         kind.sound.max() ?? 0, kind.ready.filter { $0 > FollowRun.firstLeadMs }.count))
        }
        let all = kinds.flatMap(\.ready)
        print(String(format: "lead: all: %d opens, %.0f ms (half), %.0f (nine in ten), %.0f (99 in 100), %.0f (worst)", all.count, part(all, 0.5), part(all, 0.9),
                     part(all, 0.99), all.max() ?? 0))
    }
}
