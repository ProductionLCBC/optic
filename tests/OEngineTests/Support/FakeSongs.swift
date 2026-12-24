import Accelerate
import Foundation
import OCore
@testable import OEngine

/// Spec 13 §12, A set playing — "with tones as songs": songs whose every
/// sample says which song it is and how far into it, so what is heard can be
/// held against the timeline sample by sample. A song can refuse to open, take
/// as long to open as the test says, or break off partway.
final class FakeSongs: @unchecked Sendable {
    /// A song's sample: its own level, and a ramp over each second of it, a step of a millionth a frame.
    static func sample(_ song: Int, _ offset: Int) -> Float { level(song) + Float(offset % 48_000) * 1e-6 }
    static func level(_ song: Int) -> Float { 0.1 * Float(song + 1) }

    /// `count` frames of a song from `offset`, mono.
    static func samples(_ song: Int, _ offset: Int, _ count: Int) -> [Float] {
        var out = [Float](repeating: 0, count: count)
        var at = 0
        while at < count {
            let into = (offset + at) % 48_000, n = min(count - at, 48_000 - into)
            var first = Float(into), one: Float = 1, step: Float = 1e-6, level = level(song)
            out.withUnsafeMutableBufferPointer {
                vDSP_vramp(&first, &one, $0.baseAddress! + at, 1, vDSP_Length(n))
                vDSP_vsmsa($0.baseAddress! + at, 1, &step, &level, $0.baseAddress! + at, 1, vDSP_Length(n))
            }
            at += n
        }
        return out
    }

    private let lock = NSLock()
    private var log: [(song: Int, offset: Int, patience: TimeInterval)] = []
    private var readers: [Reader] = []
    private var refusing: Set<Int> = []
    private var slow: Set<Int> = []
    private var breaks: [Int: Int] = [:]

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    /// Songs that can't be read, and ones that open only when `ready` says.
    var refuses: Set<Int> { get { locked { refusing } } set { locked { refusing = newValue } } }
    var opensSlowly: Set<Int> { get { locked { slow } } set { locked { slow = newValue } } }
    /// The songs' lengths, when each is to begin and end softly, over 10 ms, as music does.
    var softEdges: [Int] = []
    /// The offset a song's file breaks off at.
    var breaksOff: [Int: Int] { get { locked { breaks } } set { locked { breaks = newValue } } }
    var opened: [(song: Int, offset: Int, patience: TimeInterval)] { locked { log } }
    /// How many are open now.
    var open: Int { locked { readers.filter { !$0.isClosed }.count } }

    func ready(_ song: Int) { for reader in locked({ readers }) where reader.song == song { reader.settle(refuses.contains(song) ? .failed : .ready) } }

    func opener(channels: Int = 1) -> AudioSetMixer.Opener {
        { [self] song, offset, patience in
            let reader = Reader(song: song, offset: offset, channels: channels, breaksAt: breaksOff[song], soft: softEdges.indices.contains(song) ? softEdges[song] : nil,
                                standing: opensSlowly.contains(song) ? .opening : refuses.contains(song) ? .failed : .ready)
            locked {
                log.append((song, offset, patience))
                readers.append(reader)
            }
            return reader
        }
    }

    final class Reader: SongReading, @unchecked Sendable {
        let song: Int
        private var at: Int
        private let channels: Int
        private let breaksAt: Int?
        private let soft: Int?
        private let lock = NSLock()
        private var stands: SongStanding
        private var closed = false

        init(song: Int, offset: Int, channels: Int, breaksAt: Int?, soft: Int?, standing: SongStanding) {
            self.soft = soft
            self.song = song
            at = offset
            self.channels = channels
            self.breaksAt = breaksAt
            stands = standing
        }

        var standing: SongStanding { lock.lock(); defer { lock.unlock() }; return stands }
        var isClosed: Bool { lock.lock(); defer { lock.unlock() }; return closed }
        func settle(_ standing: SongStanding) { lock.lock(); stands = standing; lock.unlock() }
        func close() { lock.lock(); closed = true; lock.unlock() }

        func next(_ most: Int) -> [Float]? {
            var count = most
            if let breaksAt {
                count = min(count, breaksAt - at)
                if count <= 0 { return nil }
            }
            var mono = FakeSongs.samples(song, at, count)
            if let soft { for i in 0..<count where at + i < 480 || at + i >= soft - 480 { mono[i] *= max(0, min(1, Float(min(at + i, soft - 1 - at - i)) / 480)) } }
            at += count
            guard channels > 1 else { return mono }
            return mono.flatMap { [Float](repeating: $0, count: channels) }
        }
    }

    /// A set of songs of these lengths, each at its gain.
    static func set(_ seconds: [Double], crossfadeMs: Int = 4000, gains: [Double] = []) -> AudioSet {
        let index = MediaIndex(entries: seconds.enumerated().map { i, length in
            MediaEntry(id: id(i), path: "songs/Song \(i + 1).wav", kind: .audio, size: 1, durationMs: Int(length * 1000), hasAudio: true,
                       defaults: MediaDefaults(gain: i < gains.count ? gains[i] : nil))
        })
        let entry = MediaEntry(id: "set:00000000-0000-4000-8000-000000000001", path: "", kind: .audioSet, size: 0, hasAudio: true, name: "Walk-in",
                               tracks: seconds.indices.map(id), crossfadeMs: crossfadeMs)
        return AudioSet(entry, library: index, machine: nil, isPresent: { _ in true })
    }

    static func id(_ song: Int) -> String { "sha256:" + String(repeating: String(format: "%08x", 0x50_4e_00 + song), count: 8) }
}
