import Foundation
import OCore
import OFormats
import XCTest
@testable import OEngine

/// Spec 13 §12, Giving way — "On this Mac: converting beside the heavy show,
/// headless (`tests/soak/heavy.json`), costs no late frame." No screen and no
/// sound device: the heavier show's library over Metal with the real decoders,
/// ticked at 60 Hz in real time, its script followed; first alone, then with
/// the files `O_BENCH_CONVERT` names (one a line, by absolute path, read where
/// they are) imported one after another through the real helper, as a drop
/// would be. It says what each part cost the show and how far the conversions
/// got.
///
/// With `O_BENCH=1` alone, since it needs the Mac to itself; `O_BENCH_SECONDS`
/// is how long each part runs (60 by default), and `O_BENCH_HEAVY_MEDIA` a
/// folder that keeps the show's generated clips between runs. A release build,
/// or its times say nothing.
final class ConvertBesideShowTests: XCTestCase {
    private typealias Bench = EngineBenchmarkTests

    /// What one part of the run cost.
    private struct Part {
        var ticks = 0
        var late = 0
        var behind = 0
        var skippingAux = 0
        var startedLate = 0
        var overTick = 0
        var underruns: Int64 = 0

        var line: String {
            "\(ticks) ticks: \(late) late frames, \(behind) started with the GPU behind, \(skippingAux) skipped aux work, "
                + "\(startedLate) started over 2 ms late, \(overTick) took over a tick, \(underruns) samples of sound missed"
        }
    }

    func test_convertingBesideTheHeavierShow() throws {
        guard Bench.isFull else { throw XCTSkip("O_BENCH=1 runs it, with the Mac to itself") }
        let environment = ProcessInfo.processInfo.environment
        let seconds = max(1, Double(environment["O_BENCH_SECONDS"] ?? "") ?? 60)
        let files = (environment["O_BENCH_CONVERT"] ?? "").split(separator: "\n").map { URL(fileURLWithPath: String($0)) }
        guard !files.isEmpty else { throw XCTSkip("O_BENCH_CONVERT names no files") }

        // The show on a copy of its roots, its clips made once.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("oengine-beside-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for root in ["library", "machine"] { try FileManager.default.copyItem(at: HeavyShowTests.root.appendingPathComponent(root), to: folder.appendingPathComponent(root)) }
        let kept = environment["O_BENCH_HEAVY_MEDIA"].map { URL(fileURLWithPath: $0) } ?? folder.appendingPathComponent("made")
        try HeavyFixtures.write(into: kept, missingOnly: true)
        let mediaRoot = folder.appendingPathComponent("library/media")
        try? FileManager.default.removeItem(at: mediaRoot)
        try FileManager.default.copyItem(at: kept, to: mediaRoot)
        var roots = try LoadedRoots.load(libraryRoot: folder.appendingPathComponent("library"), machineRoot: folder.appendingPathComponent("machine"))
        roots.machine.settings.libraryMode = .writable

        // The engine as its process builds it, over sinks that show nothing.
        let metal = try MetalHarness.backend()
        let log = EngineLog(category: "beside")
        FontLibrary.shared.register(log: log)
        let geometry = MachineGeometry(library: roots.library, machine: roots.machine)
        let posters = ImagePosterProvider(backend: metal, media: roots.media, fit: ImagePosterProvider.fit(channels: roots.library.channels.map { geometry.channelSize($0.number) }),
                                          synchronous: false, log: log)
        let harness = try HeadlessEngine(library: roots.library, machine: roots.machine, media: roots.media, backend: metal,
                                         sourceFactory: MediaSourceFactory(backend: metal, log: log), posters: posters,
                                         text: TextCache(renderer: CoreTextLineRasterizer(fallbackFont: roots.machine.settings.fallbackFont), backend: metal, synchronous: false, log: log),
                                         audio: AudioSystem(outputs: roots.machine.audioOutputs, factory: SoftwareAudioDeviceFactory(), log: log), wallClock: { Date() }, log: log)
        defer { harness.stop() }
        harness.engine.audio?.start()
        let configure: @Sendable (CapturingSink) -> Void = { [metal] sink in
            sink.isComplete = { receipt in metal.completion(of: receipt).map { !$0.failed } ?? false }
            sink.capture = nil
        }
        harness.sinkFactory.configure = configure
        for sink in harness.sinks.values { configure(sink) }
        let render = harness.engine.render, events = TopicRecorder()
        harness.engine.publisher.subscribe(["media"]) { events.record($0) }
        let worker = try harness.attachMediaWorker(machineRoot: folder.appendingPathComponent("machine"), staging: folder.appendingPathComponent("Staging"),
                                                   seams: .live(blocked: { render.isSkippingAux }, converter: ConvertProcess(executable: ConvertProcessTests.program, log: log)))
        defer { worker.stopConverting() }

        pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
        var deadline = Bench.now() + Bench.tickNs
        /// Runs the script from its start for a while, `each` once a second.
        func run(_ seconds: Double, each: (Int) -> Void = { _ in }) throws -> Part {
            let script = try SoakScenario.load(HeavyShowTests.scenarioURL).schedule(durationMs: Int(seconds * 1000))
            var part = Part(), next = 0
            let sound = harness.engine.audio?.underruns ?? 0
            for tick in 0..<Int(seconds * 60) {
                Bench.wait(until: deadline)
                let start = Bench.now()
                if start > deadline + 2_000_000 { part.startedLate += 1 }
                deadline += Bench.tickNs
                _ = harness.pullAudio(frames: Bench.soundFramesPerTick)
                while next < script.count, script[next].atMs <= tick * 1000 / 60 {
                    if let rejection = harness.send(script[next].step.cmd) { print("beside: rejected \(script[next].step.cmd): \(rejection)") }
                    next += 1
                }
                harness.tick()
                if Bench.now() - start > Bench.tickNs { part.overTick += 1 }
                for record in harness.drainMetrics() {
                    part.ticks += 1
                    part.late += record.videoRepeat.count
                    if record.gpuBehind > 0 { part.behind += 1 }
                    if record.auxSkipped > 0 { part.skippingAux += 1 }
                }
                if tick % 60 == 59 { each(tick / 60) }
            }
            part.underruns = (harness.engine.audio?.underruns ?? 0) - sound
            return part
        }

        // The launch walk, the decoders and the caches settle first.
        _ = try run(10)
        let alone = try run(seconds)
        print("beside: alone, \(alone.line)")
        let first = events.all.count
        for file in files { if let rejection = harness.send("media import \"\(file.path)\"", source: .ui) { XCTFail("\(rejection)") } }
        let beside = try run(seconds)
        print("beside: converting, \(beside.line)")
        let told = events.all.dropFirst(first)
        for file in files {
            let own = told.filter { $0["file"] == .string(file.lastPathComponent) }
            let pauses = zip(own, own.dropFirst()).filter { $0["paused"] != .bool(true) && $1["paused"] == .bool(true) }.count
            let last = own.last
            print("beside: \(file.lastPathComponent): \(last?["state"]?.stringValue ?? "?") \(last?["outcome"]?.stringValue ?? "") \(last?["note"]?.stringValue ?? "") "
                + "at \(last?["progress"]?.doubleValue ?? 1), paused \(pauses) times")
        }
        XCTAssertTrue(told.contains { $0["state"] == .string("converting") && ($0["progress"]?.doubleValue ?? 0) > 0 }, "something was converted beside it")
        XCTAssertLessThanOrEqual(beside.late, alone.late, "it cost no late frame")
        XCTAssertLessThanOrEqual(beside.underruns, alone.underruns, "nor any sound")
    }
}
