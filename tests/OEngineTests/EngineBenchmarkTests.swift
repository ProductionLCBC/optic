import XCTest
import OCore
import OFormats
@testable import OEngine

/// Area 21 — the headless engine benchmark, approved with the measuring plan on 2026-12-15 ("Run it whenever, while
/// I work"; his videos read where they are, never copied into the repository).
///
/// The engine over Metal with the real decoder, its text cache and posters working in the background as the engine
/// process's do, ticked at 60 Hz in real time on the test's thread: no screen and no audio device, so it can run beside
/// Adam's own work. The machine is his (2026-12-13): one 1920×1080 display at 60/1 fed by the main stack, the
/// confidence stack fed by no output and so drawn as aux work at the preview rate (Spec 4 §10). Each scene records what
/// Spec 4 §13 records for a tick (the render thread's encode, the GPU's channel, stack and sink time, late frames by
/// channel, the queues' depths, aux work skipped, text late) and, around the tick, the control side's work and the
/// sound pulled. The sinks neither wait for the GPU nor read back: what a display does with the frames is measured on
/// the screen (Spec 4 §13, a display's refresh), not here.
///
/// With `O_BENCH=1` each scene runs `O_BENCH_SECONDS` (30 by default) after five seconds of warm-up, and the table
/// goes to the log and, as JSON, to the file `O_BENCH_OUT` names. `O_BENCH_MEDIA` and `O_BENCH_MEDIA_B` name videos
/// by absolute path, read in place through a machine override (Spec 1 §7); without them two synthetic 3840×2160 clips
/// at 30 fps with sound stand in, whose flat bars decode far more cheaply than a real picture. `O_BENCH_ONLY` runs the
/// scenes whose name contains it, and `O_BENCH_DRAW_ALL=1` draws every channel pass, unchanged or not. Without
/// `O_BENCH` each scene runs about a second on small synthetic clips, a smoke test that the bench still works; no time
/// is asserted.
final class EngineBenchmarkTests: XCTestCase {
    static var environment: [String: String] { ProcessInfo.processInfo.environment }
    static var isFull: Bool { environment["O_BENCH"] == "1" }
    static var measuredSeconds: Double { isFull ? max(1, Double(environment["O_BENCH_SECONDS"] ?? "") ?? 30) : 0.5 }
    static var warmUpSeconds: Double { isFull ? 5 : 0.5 }
    static var only: String? { environment["O_BENCH_ONLY"].flatMap { $0.isEmpty ? nil : $0 } }
    /// The ticks between a scene's changes: as named under `O_BENCH=1`, an eighth of that in the smoke run.
    static func every(seconds: Double) -> Int { max(1, Int((seconds * 60 / (isFull ? 1 : 8)).rounded())) }
    /// One tick of the 60/1 master, and of sound at 48 kHz.
    static let tickNs: UInt64 = 16_666_667
    static let soundFramesPerTick = 800

    func test_engineScenes() throws {
        let media = try BenchMedia.make()
        var results: [SceneResult] = []
        for scene in Self.scenes() where Self.only.map({ scene.name.contains($0) }) ?? true {
            let rig = try Rig(media: media)
            defer { rig.finish() }
            let result = rig.run(scene)
            results.append(result)
            XCTAssertTrue(result.live, "\(scene.name): video A went live")
            XCTAssertEqual(result.ticks, Int(Self.measuredSeconds * 60), "\(scene.name): every tick measured")
        }
        Self.report(results, media: media)
    }

    // MARK: - Scenes

    /// A scene: what runs once video A is live, and before each tick from the start of the warm-up.
    struct Scene {
        var name: String
        var detail: String
        var prepare: (Rig) -> Void = { _ in }
        var step: (Rig, Int) -> Void = { _, _ in }
    }

    /// Public-domain lines (the fixture's hymn, Spec 1's fixtures), one at a time on channel 2.
    static let lines = ["Great is Thy faithfulness, O God my Father", "There is no shadow of turning with Thee",
                        "Thou changest not, Thy compassions, they fail not", "Great is Thy faithfulness! Great is Thy faithfulness!"]

    /// Adam's answers of 2026-12-13: the large videos with sound, in steady playback and while working in the app.
    static func scenes() -> [Scene] {
        let lyricsEvery = every(seconds: 2)
        let dissolveEvery = every(seconds: 4)
        let lyrics: (Rig, Int) -> Void = { rig, tick in
            guard tick % lyricsEvery == 0 else { return }
            rig.send("channel 2 write text \"\(lines[(tick / lyricsEvery) % lines.count])\"")
        }
        return [
            Scene(name: "video", detail: "video A plays, looping; nothing else changes"),
            Scene(name: "video+lyrics", detail: "video A plays; a new line on channel 2 every two seconds", step: lyrics),
            Scene(name: "dissolves", detail: "video A and video B by turns, a one-second dissolve every four seconds", step: { rig, tick in
                guard tick > 0, tick % dissolveEvery == 0 else { return }
                let next = (tick / dissolveEvery) % 2 == 1 ? rig.media.b : rig.media.a
                rig.send("channel 1 write media \(next.entry.id) loop transition 2 1.0 once")
            }),
            Scene(name: "app", detail: "video+lyrics with an app attached: the channel pictures and the preview notices on, list 42's thumbnails drawn",
                  prepare: { rig in rig.attachApp() }, step: lyrics),
        ]
    }

    // MARK: - Media

    /// Video A and video B: Adam's, named by path and read where they are through a machine override (Spec 1 §7), or
    /// the synthetic stand-ins, written to the clips' temporary folder.
    struct BenchMedia {
        struct Video {
            var entry: MediaEntry
            var override: String?
            var name: String
        }

        var a: Video
        var b: Video
        var folder: URL

        var hasSound: Bool { a.entry.hasAudio || b.entry.hasAudio }

        static func make() throws -> BenchMedia {
            func synthetic(_ letter: String, hz: Double) throws -> Video {
                let clip = isFull
                    ? FixtureMedia.Clip(name: "bench-\(letter)-3840x2160-30-10s", codec: .h264, width: 3840, height: 2160, fps: 30, seconds: 10,
                                        audio: .tone(hz: hz, gain: 0.1), keyframeInterval: 30, frameReordering: true)
                    : FixtureMedia.Clip(name: "bench-\(letter)-640x360-30-2s", codec: .h264, width: 640, height: 360, fps: 30, seconds: 2,
                                        audio: .tone(hz: hz, gain: 0.1))
                let url = try ClipFixtures.url(for: clip)
                let id = "sha256:" + String(repeating: letter == "a" ? "be4c05ea" : "be4c05eb", count: 8)
                return Video(entry: MediaEntry(id: id, path: url.lastPathComponent, kind: .video, size: 1, durationMs: clip.durationMs,
                                               fps: FrameRate(num: clip.fps), width: clip.width, height: clip.height, hasAudio: true, codec: "avc1"),
                             override: nil, name: "synthetic \(clip.width)×\(clip.height) at \(clip.fps) fps, H.264 with B-frames, sound")
            }
            func named(_ key: String, letter: String) throws -> Video? {
                guard isFull, let path = environment[key], !path.isEmpty else { return nil }
                let url = URL(fileURLWithPath: path)
                guard case .media(let read)? = AVMediaProbe().read(url), read.kind == .video else { throw BenchError("\(key) names no video v1 plays: \(path)") }
                let id = "sha256:" + String(repeating: letter == "a" ? "be4c0a0a" : "be4c0b0b", count: 8)
                let rate = read.fps.map { "\($0.num)/\($0.den)" } ?? "?"
                return Video(entry: MediaEntry(id: id, path: url.lastPathComponent, kind: .video, size: LocalFiles.mediaStat(url)?.size ?? 1,
                                               durationMs: read.durationMs, fps: read.fps, width: read.width, height: read.height,
                                               hasAudio: read.hasAudio, hasAlpha: read.hasAlpha, codec: read.codec),
                             override: url.path,
                             name: "\(url.lastPathComponent): \(read.width ?? 0)×\(read.height ?? 0) at \(rate), \(read.codec ?? "?")\(read.hasAudio ? ", sound" : "")")
            }
            let a = try named("O_BENCH_MEDIA", letter: "a") ?? synthetic("a", hz: 440)
            let b = try named("O_BENCH_MEDIA_B", letter: "b") ?? synthetic("b", hz: 660)
            return BenchMedia(a: a, b: b, folder: ClipFixtures.folder)
        }
    }

    struct BenchError: Error, CustomStringConvertible {
        var description: String
        init(_ description: String) { self.description = description }
    }

    // MARK: - The rig

    /// One engine for one scene: Metal, the real decoder, the text cache and posters in the background, a software
    /// audio device pulled a tick's worth at a time, sinks that neither wait for the GPU nor read back.
    final class Rig {
        let harness: HeadlessEngine
        let media: BenchMedia
        let list42: List?

        init(media: BenchMedia) throws {
            self.media = media
            let metal = try MetalHarness.backend()
            // `O_BENCH_DRAW_ALL=1` draws every channel pass, as before Spec 4 §2's correction of 2026-12-19, to weigh it.
            metal.skipsUnchangedChannels = EngineBenchmarkTests.environment["O_BENCH_DRAW_ALL"] != "1"
            var library = try EngineFixtures.library()
            var machine = try EngineFixtures.fixtureMachine()
            // Adam's machine (2026-12-13): one display, 1920×1080 at 60/1, on the main stack.
            machine.outputs = [Output(number: 1, defaultStack: 1, transitions: OutputTransitions(switch: 2, blackout: 3), label: "V247Y E",
                                      uuid: EngineFixtures.uuid("0d7d", 1), kind: .display, device: "display:bench",
                                      format: VideoFormat(width: 1920, height: 1080, rate: .fps60, interlaced: false))]
            for video in [media.a, media.b] {
                library.mediaIndex.add(video.entry)
                if let override = video.override { machine.mediaLocal.overrides[video.entry.id] = override }
            }
            list42 = library.lists.first { $0.number == 42 }
            let folders = MediaFolders(mediaRoot: media.folder)
            let log = EngineLog(category: "bench")
            // As the engine process builds it (HeadlessEngine's Metal harness), with the raster and the posters off the
            // control thread as the engine's are, and the wall clock moving so the [Time] box changes once a second.
            FontLibrary.shared.register(log: log)
            let renderer = CoreTextLineRasterizer(fallbackFont: machine.settings.fallbackFont)
            let geometry = MachineGeometry(library: library, machine: machine)
            let posters = ImagePosterProvider(backend: metal, media: folders, fit: ImagePosterProvider.fit(channels: library.channels.map { geometry.channelSize($0.number) }),
                                              synchronous: false, log: log)
            harness = try HeadlessEngine(library: library, machine: machine, media: folders, backend: metal,
                                         sourceFactory: MediaSourceFactory(backend: metal, log: log), posters: posters,
                                         text: TextCache(renderer: renderer, backend: metal, synchronous: false, log: log),
                                         audio: AudioSystem(outputs: machine.audioOutputs, factory: SoftwareAudioDeviceFactory(), log: log),
                                         wallClock: { Date() }, log: log)
            let thumbnails = FileManager.default.temporaryDirectory.appendingPathComponent("oengine-bench-thumbnails-\(UUID().uuidString)")
            harness.engine.thumbnails = try ThumbnailService(library: library, machine: machine, media: folders, backend: metal, posters: posters,
                                                             variables: harness.variables, cacheFolder: thumbnails, log: log)
            harness.engine.audio?.start()
            let configure: @Sendable (CapturingSink) -> Void = { [metal] sink in
                sink.isComplete = { receipt in metal.completion(of: receipt).map { !$0.failed } ?? false }
                sink.capture = nil
            }
            harness.sinkFactory.configure = configure
            for sink in harness.sinks.values { configure(sink) }
        }

        func send(_ text: String) {
            if let rejection = harness.send(text) { print("bench-engine: rejected \(text): \(rejection)") }
        }

        /// What the engine does while the app holds the Mach channel (Spec 10 §2): the channel pictures on preview
        /// ticks and the preview notices; and the thumbnail job's work on a list (Spec 4 §10), both kinds.
        func attachApp() {
            harness.control.picturesWanted.store(true, ordering: .releasing)
            harness.renderLoop.auxListening.store(true, ordering: .releasing)
            if let list42 {
                harness.engine.thumbnails?.warm(list: list42)
                harness.engine.thumbnails?.warm(list: list42, kind: .changes)
            }
        }

        func mediaTime(channel: Int) -> Double? {
            guard case .instance(_, let ms)? = harness.lastPlan?.channelPasses.first(where: { $0.channel == channel })?.incoming.source else { return nil }
            return ms
        }

        /// The tick's worth of sound a device takes between two ticks, which moves the clips' audio clocks.
        func pullSound() {
            if media.hasSound { _ = harness.pullAudio(frames: EngineBenchmarkTests.soundFramesPerTick) }
        }

        func run(_ scene: Scene) -> SceneResult {
            pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
            var result = SceneResult(name: scene.name, detail: scene.detail)
            send("channel 1 write media \(media.a.entry.id) loop")
            var deadline = EngineBenchmarkTests.now() + EngineBenchmarkTests.tickNs
            // Paced ticks until video A is live: at most ten seconds.
            for _ in 0..<600 {
                EngineBenchmarkTests.wait(until: deadline)
                deadline += EngineBenchmarkTests.tickNs
                pullSound()
                harness.tick()
                _ = harness.drainMetrics()
                if mediaTime(channel: 1) != nil {
                    result.live = true
                    break
                }
            }
            guard result.live else { return result }
            scene.prepare(self)
            let warmUp = Int(EngineBenchmarkTests.warmUpSeconds * 60)
            let measured = Int(EngineBenchmarkTests.measuredSeconds * 60)
            var samples: [Sample] = []
            samples.reserveCapacity(measured)
            var records: [TickRecord] = []
            records.reserveCapacity(measured + 8)
            for tick in 0..<(warmUp + measured) {
                let overslept = EngineBenchmarkTests.wait(until: deadline)
                let start = EngineBenchmarkTests.now()
                let late = start > deadline ? start - deadline : 0
                deadline += EngineBenchmarkTests.tickNs
                pullSound()
                let afterSound = EngineBenchmarkTests.now()
                scene.step(self, tick)
                let afterCommands = EngineBenchmarkTests.now()
                harness.tick()
                let end = EngineBenchmarkTests.now()
                let ticked = harness.drainMetrics()
                guard tick >= warmUp else { continue }
                samples.append(Sample(oversleptNs: overslept, lateNs: late, soundNs: afterSound - start, commandsNs: afterCommands - afterSound,
                                      tickNs: end - afterCommands))
                records += ticked
            }
            result.take(samples: samples, records: records)
            return result
        }

        /// The clips cleared and the sound stopped, so the next scene's engine has the GPU and the decoder to itself.
        func finish() {
            send("channel 1 clear")
            send("channel 2 clear")
            harness.tick(count: 3)
            harness.engine.thumbnails?.waitUntilIdle()
            harness.engine.audio?.stop()
            harness.stop()
        }
    }

    // MARK: - Time

    static func now() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

    /// Sleep to within four milliseconds of `deadline`, then spin to it, so the ticks keep time; returns how late the
    /// sleep woke against the moment it asked for (the timer slack a thread of this priority gets), 0 when it didn't
    /// sleep. The smoke run found sleeps waking up to five milliseconds late.
    @discardableResult
    static func wait(until deadline: UInt64) -> UInt64 {
        var overslept: UInt64 = 0
        let start = now()
        if start + 5_000_000 < deadline {
            let wake = deadline - 4_000_000
            var span = timespec(tv_sec: 0, tv_nsec: Int(min(wake - start, 999_999_999)))
            nanosleep(&span, nil)
            let woke = now()
            overslept = woke > wake ? woke - wake : 0
        }
        while now() < deadline {}
        return overslept
    }

    // MARK: - Results

    struct Sample {
        /// How late the sleep before the tick woke (`wait(until:)`).
        var oversleptNs: UInt64
        /// How late after its moment the tick started.
        var lateNs: UInt64
        var soundNs: UInt64
        /// The scene's commands, parsed and queued (the command intake's share of the control side).
        var commandsNs: UInt64
        /// The tick: the control side's build and its work after, the render thread's encode, the sinks' present.
        var tickNs: UInt64
    }

    /// The median, the 99th percentile and the worst, in milliseconds.
    struct Stats {
        var p50 = 0.0
        var p99 = 0.0
        var worst = 0.0

        init(_ values: [Double]) {
            guard !values.isEmpty else { return }
            let sorted = values.sorted()
            func at(_ q: Double) -> Double { sorted[min(sorted.count - 1, Int((q * Double(sorted.count - 1)).rounded()))] }
            p50 = at(0.5)
            p99 = at(0.99)
            worst = sorted[sorted.count - 1]
        }

        var text: String { String(format: "%.2f / %.2f / %.2f", p50, p99, worst) }
        var json: JSONValue { .object(["p50": .number(p50), "p99": .number(p99), "max": .number(worst)]) }
    }

    struct SceneResult {
        var name: String
        var detail: String
        var live = false
        var ticks = 0
        var overslept = Stats([])
        var lateStart = Stats([])
        var sound = Stats([])
        var commands = Stats([])
        var tick = Stats([])
        var encode = Stats([])
        /// The tick less the render thread's encode: the control side's build and its work after, and the present.
        var control = Stats([])
        var gpuChannel = Stats([])
        var gpuStack = Stats([])
        /// The tick's sink buffer: the test sink's encode, standing in for the display's on its own thread, and the
        /// aux passes (the previews, and the channel pictures while an app is attached).
        var gpuSink = Stats([])
        var gpuTotal = Stats([])
        /// Ticks whose own work took longer than a tick, and ticks that started more than two milliseconds late.
        var overTick = 0
        var startedLate = 0
        /// Spec 4 §6 as corrected 2026-12-15 — late frames by channel.
        var lateFrames: [Int: Int] = [:]
        /// Every instance's queue depth on every tick: how many ticks found it at each depth.
        var depths: [Int: Int] = [:]
        var auxPasses = 0
        var auxSkipped = 0
        var ticksSkippingAux = 0
        var textLate = 0
        var planReused = 0
        var gpuFailed = 0
        /// Spec 4 §2 as corrected 2026-12-19 — the channel passes drawn, those kept unchanged not counted (Spec 4 §13).
        var channelPasses = 0
        /// Spec 4 §13 as corrected 2026-12-19 — ticks on which a channel showed a new video frame (`videoNew`).
        var newVideoTicks = 0

        mutating func take(samples: [Sample], records: [TickRecord]) {
            func ms(_ ns: UInt64) -> Double { Double(ns) / 1e6 }
            func ms(_ ns: Int64) -> Double { Double(ns) / 1e6 }
            ticks = samples.count
            overslept = Stats(samples.map { ms($0.oversleptNs) })
            lateStart = Stats(samples.map { ms($0.lateNs) })
            sound = Stats(samples.map { ms($0.soundNs) })
            commands = Stats(samples.map { ms($0.commandsNs) })
            tick = Stats(samples.map { ms($0.tickNs) })
            encode = Stats(records.map { ms($0.cpuEncodeNs) })
            control = Stats(zip(samples, records).map { ms($0.tickNs) - ms($1.cpuEncodeNs) })
            gpuChannel = Stats(records.map { ms($0.gpuChannelNs) })
            gpuStack = Stats(records.map { ms($0.gpuStackNs) })
            gpuSink = Stats(records.map { ms($0.gpuSinkNs) })
            gpuTotal = Stats(records.map { ms($0.gpuTotalNs) })
            overTick = samples.filter { $0.soundNs + $0.commandsNs + $0.tickNs > EngineBenchmarkTests.tickNs }.count
            startedLate = samples.filter { $0.lateNs > 2_000_000 }.count
            for record in records {
                for channel in record.videoRepeat { lateFrames[channel, default: 0] += 1 }
                for depth in record.instanceQueueDepths { depths[depth, default: 0] += 1 }
                auxPasses += Int(record.auxPasses)
                auxSkipped += Int(record.auxSkipped)
                if record.auxSkipped > 0 { ticksSkippingAux += 1 }
                textLate += Int(record.textLate)
                if record.planReused { planReused += 1 }
                if record.gpuFailed { gpuFailed += 1 }
                channelPasses += Int(record.channelPasses)
                if record.videoNewChannels != 0 { newVideoTicks += 1 }
            }
        }

        static let header = ["scene", "ticks", "tick ms p50/p99/max", "control", "render encode", "GPU channel", "GPU stack", "GPU sink+aux",
                             "GPU total", "over a tick", "started late", "late frames", "aux skipped", "text late", "channel passes",
                             "ticks with a new video frame"].joined(separator: "\t")

        var line: String {
            let late = lateFrames.keys.sorted().map { "ch\($0) \(lateFrames[$0] ?? 0)" }.joined(separator: ", ")
            return [name, String(ticks), tick.text, control.text, encode.text, gpuChannel.text, gpuStack.text, gpuSink.text, gpuTotal.text,
                    String(overTick), String(startedLate), late.isEmpty ? "0" : late, "\(auxSkipped) of \(auxPasses + auxSkipped)",
                    String(textLate), String(channelPasses), String(newVideoTicks)].joined(separator: "\t")
        }

        var depthLine: String {
            depths.keys.sorted().map { "\($0): \(depths[$0] ?? 0)" }.joined(separator: ", ")
        }

        var json: JSONValue {
            .object([
                "name": .string(name), "detail": .string(detail), "live": .bool(live), "ticks": .number(Double(ticks)),
                "overslept": overslept.json, "lateStart": lateStart.json, "sound": sound.json, "commands": commands.json, "tick": tick.json, "control": control.json,
                "encode": encode.json, "gpuChannel": gpuChannel.json, "gpuStack": gpuStack.json, "gpuSink": gpuSink.json, "gpuTotal": gpuTotal.json,
                "overTick": .number(Double(overTick)), "startedLate": .number(Double(startedLate)),
                "lateFrames": .object(Dictionary(uniqueKeysWithValues: lateFrames.map { (String($0.key), JSONValue.number(Double($0.value))) })),
                "queueDepths": .object(Dictionary(uniqueKeysWithValues: depths.map { (String($0.key), JSONValue.number(Double($0.value))) })),
                "auxPasses": .number(Double(auxPasses)), "auxSkipped": .number(Double(auxSkipped)),
                "ticksSkippingAux": .number(Double(ticksSkippingAux)), "textLate": .number(Double(textLate)),
                "planReused": .number(Double(planReused)), "gpuFailed": .number(Double(gpuFailed)),
                "channelPasses": .number(Double(channelPasses)), "newVideoTicks": .number(Double(newVideoTicks)),
            ])
        }
    }

    /// The table, to the log, and to `O_BENCH_OUT` as JSON under `engine` when it is set, beside what other suites wrote.
    static func report(_ results: [SceneResult], media: BenchMedia) {
        print("bench-engine: video A: \(media.a.name)")
        print("bench-engine: video B: \(media.b.name)")
        print("bench-engine: " + SceneResult.header)
        for result in results {
            print("bench-engine: " + result.line)
            print("bench-engine:   queue depths (depth: ticks): " + result.depthLine)
            print(String(format: "bench-engine:   sound pulled %@ ms; commands %@ ms; started late %@ ms; the sleep before woke late %@ ms",
                         result.sound.text, result.commands.text, result.lateStart.text, result.overslept.text))
        }
        guard isFull, let path = environment["O_BENCH_OUT"], !path.isEmpty else { return }
        let url = URL(fileURLWithPath: path)
        var all = (try? JSONValue.parse(Data(contentsOf: url)).objectValue) ?? [:]
        #if DEBUG
        let build = "debug"
        #else
        let build = "release"
        #endif
        all["build"] = .string(build)
        all["engine"] = .object(["videoA": .string(media.a.name), "videoB": .string(media.b.name), "seconds": .number(measuredSeconds),
                                 "scenes": .array(results.map(\.json))])
        try? Data((JSONCanonical.string(.object(all)) + "\n").utf8).write(to: url)
    }
}
