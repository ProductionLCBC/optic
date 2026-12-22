import XCTest
import OCore
import OFormats
@testable import OEngine

/// Spec 4 §13, the soak scenario, as corrected 2026-12-21 on Adam's answers at
/// Area 21's third stop: "Since 2026-12-21 the three-hour soak runs a heavier
/// show ...: on the main stack five layers, a background clip at a real
/// service's sizes (1920 by 1080 ProRes and HEVC, and a 3840 by 2160 HEVC)
/// dissolving between songs and blurred for every other song, an overlay clip
/// at half opacity over it on a second decoder, the lyrics, a lower third of
/// text on a bar on some cues, and a logo in a corner; on the confidence stack
/// the lyrics, the clock and the cue's notes; with the stack switch and the
/// blackout as before." Spec 4 §16, Area 21's fixes: "The heavier show's
/// scenario resolves against its library and machine (added 2026-12-21)."
final class HeavyShowTests: XCTestCase {
    static var root: URL { EngineFixtures.repoRoot.appendingPathComponent("tests/fixtures/heavy") }
    static var scenarioURL: URL { EngineFixtures.repoRoot.appendingPathComponent("tests/soak/heavy.json") }

    static func roots() throws -> LoadedRoots {
        try LoadedRoots.load(libraryRoot: root.appendingPathComponent("library"), machineRoot: root.appendingPathComponent("machine"))
    }

    static let hdProRes = "sha256:" + String(repeating: "4d4d1080", count: 8)
    static let hdHEVC = "sha256:" + String(repeating: "4e4e1080", count: 8)
    static let uhdHEVC = "sha256:" + String(repeating: "4f4f2160", count: 8)
    static let glow = "sha256:" + String(repeating: "6e6e1080", count: 8)
    static let logo = "sha256:" + String(repeating: "1a1a0512", count: 8)
    static let lowerThird = "sha256:" + String(repeating: "13131080", count: 8)

    func test_theHeavyRootsLoadCleanWithFiveLayersOnTheMainStackAndThreeOnTheConfidence() throws {
        let roots = try Self.roots()
        XCTAssertFalse(roots.hasErrors, roots.issueLines.joined(separator: "\n"))
        XCTAssertEqual(roots.library.channels.map(\.label), ["Background", "Foreground", "Clock", "Overlay", "Lower third", "Logo", "Notes"])
        XCTAssertEqual(roots.machine.stacks.map { $0.slots.map(\.channel) }, [[1, 4, 2, 5, 6], [2, 3, 7]],
                       "main, bottom to top: background, overlay, lyrics, lower third, logo; confidence: lyrics, clock, notes")
        XCTAssertEqual(roots.machine.outputs.map(\.kind), [.display, .display], "the spike's two outputs, which the soak gives this Mac's screens")
        XCTAssertEqual(roots.library.presets.map(\.label), ["Default", "Clock", "Lower third", "Credits", "Logo", "Notes"])
        // The logo: one pixel box in the top right corner.
        let logo = try XCTUnwrap(roots.library.presets.first { $0.label == "Logo" }?.layouts[.any]?.boxes)
        XCTAssertEqual(logo.count, 1)
        XCTAssertEqual(logo.first?.binding, .pixels)
        let corner = try XCTUnwrap(logo.first?.frame)
        XCTAssertGreaterThan(corner.x, 0.8)
        XCTAssertLessThan(corner.y, 0.1)
        XCTAssertLessThanOrEqual(corner.x + corner.w, 1)
        // The notes: the live cue's note, as text, whatever the channel holds (Spec 6 §3, static boxes; §5, [Cue Note]).
        let notes = try XCTUnwrap(roots.library.presets.first { $0.label == "Notes" }?.layouts[.any]?.boxes)
        XCTAssertEqual(notes.map(\.binding), [.static(text: "[Cue Note]")])
        XCTAssertEqual(roots.library.channels.first { $0.label == "Notes" }?.defaultPreset, 6)
        XCTAssertEqual(roots.library.channels.first { $0.label == "Logo" }?.defaultPreset, 5)
        // The grades: a blur for every other song, half opacity for the overlay.
        XCTAssertGreaterThan(try XCTUnwrap(roots.library.grades.first { $0.label == "Soft blur" }).blur, 0)
        XCTAssertEqual(try XCTUnwrap(roots.library.grades.first { $0.label == "Half" }).opacity, 0.5)
        // Every list's media ref is in the index: no missing media in the fixture (Spec 1 §7).
        let ids = roots.mediaIDs
        let list = try XCTUnwrap(roots.library.lists.first)
        for cue in list.cues {
            for command in cue.commands {
                if case .channelWrite(let write) = command.command, case .media(let m) = write.content {
                    XCTAssertTrue(ids.contains(m.ref), "\(cue.label): \(m.ref)")
                }
            }
            XCTAssertFalse(cue.note.isEmpty, "\(cue.label): every cue has a note for the confidence screen")
        }
        XCTAssertEqual(list.cues.count, 27, "the spike's hymns cue for cue, and a postlude")
        XCTAssertEqual(list.copyright, "Public domain", "public-domain hymns only (CLAUDE.md)")
    }

    /// The media the soak writes is what the index says, at the sizes the spec names.
    func test_theHeavyMediaIsWhatItsIndexSays() throws {
        let roots = try Self.roots()
        let entries = Dictionary(uniqueKeysWithValues: roots.library.mediaIndex.entries.map { ($0.path, $0) })
        let items = HeavyFixtures.items()
        XCTAssertEqual(Set(items.map(\.path)), Set(entries.keys), "the generator writes every item the index names, and only those")
        for item in items {
            let entry = try XCTUnwrap(entries[item.path], item.path)
            if let clip = item.clip {
                XCTAssertEqual(entry.kind, .video, item.path)
                XCTAssertEqual(entry.width, clip.width, item.path)
                XCTAssertEqual(entry.height, clip.height, item.path)
                XCTAssertEqual(entry.codec, clip.codec.fourCC, item.path)
                XCTAssertEqual(entry.durationMs, clip.durationMs, item.path)
                XCTAssertEqual(entry.fps, FrameRate(num: clip.fps), item.path)
                XCTAssertEqual(entry.hasAudio, clip.audio != nil, item.path)
                XCTAssertFalse(entry.hasAlpha, item.path)
            } else {
                let still = try XCTUnwrap(item.still, item.path)
                XCTAssertEqual(entry.kind, .image, item.path)
                XCTAssertEqual(entry.width, still.width, item.path)
                XCTAssertEqual(entry.height, still.height, item.path)
                XCTAssertEqual(entry.codec, "png", item.path)
                XCTAssertTrue(entry.hasAlpha, "\(item.path): a still with alpha over the picture")
            }
        }
        let backgrounds = items.filter { $0.path.hasPrefix("backgrounds/") }.compactMap(\.clip)
        XCTAssertEqual(Set(backgrounds.map { "\($0.width)x\($0.height) \($0.codec.fourCC)" }), ["1920x1080 apcn", "1920x1080 hvc1", "3840x2160 hvc1"],
                       "1920 by 1080 ProRes and HEVC, and a 3840 by 2160 HEVC")
        XCTAssertEqual(entries["backgrounds/hd-prores.mov"]?.id, Self.hdProRes)
        XCTAssertEqual(entries["overlays/glow-hevc.mov"]?.id, Self.glow)
        // Grain, so the encoders spend a real service's bits and the decoders work as on air.
        XCTAssertTrue(items.compactMap(\.clip).allSatisfy(\.grain))
        XCTAssertEqual(items.first { $0.path == "backgrounds/hd-hevc.mov" }?.clip?.bitRate, 10_000_000)
        XCTAssertEqual(items.first { $0.path == "backgrounds/uhd-hevc.mov" }?.clip?.bitRate, 40_000_000)
    }

    /// The grain changes every frame below the bars, within 4% either way, and
    /// leaves the bars that carry the frame's number clean.
    func test_theGrainMovesBelowTheBarsAndLeavesThemClean() {
        let (width, height) = (1920, 1080)
        func plain(_ frame: Int, _ x: Int, _ y: Int) -> Double {
            FixtureMedia.luma(frameIndex: frame, x: x, y: y, width: width, height: height, flash: false)
        }
        func grained(_ frame: Int, _ x: Int, _ y: Int) -> Double {
            FixtureMedia.luma(frameIndex: frame, x: x, y: y, width: width, height: height, flash: false, grain: true)
        }
        var moved = 0
        for x in stride(from: 0, to: width, by: 37) {
            XCTAssertEqual(grained(5, x, 10), plain(5, x, 10), "the bars, at row 10")
            XCTAssertEqual(grained(5, x, 600), plain(5, x, 600), accuracy: 0.04 + 1e-9, "below the bars, at row 600")
            if grained(5, x, 600) - plain(5, x, 600) != grained(6, x, 600) - plain(6, x, 600) { moved += 1 }
        }
        XCTAssertGreaterThan(moved, 40, "the grain changes from one frame to the next")
    }

    func test_theHeavyScenarioParsesAgainstItsLibrary() throws {
        let roots = try Self.roots()
        let scenario = try SoakScenario.load(Self.scenarioURL)
        XCTAssertEqual(scenario.loopMs, 600_000, "a stack switch and a blackout every ten minutes, as before")
        XCTAssertTrue(scenario.loop)
        let (commands, rejections) = scenario.parsed(options: ParseOptions(mediaIDs: roots.mediaIDs))
        XCTAssertTrue(rejections.isEmpty, rejections.map { "\($0.step): \($0.rejection.message)" }.joined(separator: "\n"))
        XCTAssertEqual(commands.count, scenario.steps.count)
        XCTAssertEqual(scenario.steps, scenario.steps.sorted { $0.atMs < $1.atMs }, "steps in time order")
        XCTAssertTrue(commands.contains(.outputStack(output: 1, stack: 2)))
        XCTAssertTrue(commands.contains(.outputStack(output: 1, stack: 1)))
        XCTAssertTrue(commands.contains(.stackBlackout(stack: .number(1), state: .on)))
        XCTAssertTrue(commands.contains(.stackBlackout(stack: .number(1), state: .off)))
        XCTAssertEqual(commands.filter { if case .listCue(1, 1, false) = $0 { return true } else { return false } }.count, 5,
                       "the list restarts five times a loop")
        XCTAssertEqual(scenario.steps.map(\.atMs), try SoakScenario.load(ProcessTests.scenarioURL).steps.map(\.atMs),
                       "the spike's timing, so the two runs compare")
    }

    /// One pass of the list through the headless engine: no command refused,
    /// the main stack draws its five channels in order, the background blurs
    /// for every other song, the overlay runs at half opacity, the lower third
    /// comes and goes, and the confidence stack's notes are the live cue's.
    func test_theHeavyShowPlaysThroughTheHeadlessEngine() throws {
        let roots = try Self.roots()
        let list = try XCTUnwrap(roots.library.lists.first)
        let blur = try XCTUnwrap(roots.library.grades.first { $0.label == "Soft blur" }).number
        let half = try XCTUnwrap(roots.library.grades.first { $0.label == "Half" }).number
        // The media is generated on the bench, not committed: an empty file at each indexed path stands in, present
        // because nothing has hashed it yet (Spec 8 §2), and the fake decoders never read it.
        let media = FileManager.default.temporaryDirectory.appendingPathComponent("heavy-media-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: media) }
        for item in HeavyFixtures.items() {
            let url = media.appendingPathComponent(item.path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: Data()))
        }
        let engine = try HeadlessEngine(library: roots.library, machine: roots.machine,
                                        media: MediaFolders(mediaRoot: media, machineMedia: roots.media.machineMedia))
        let scenario = try SoakScenario.load(Self.scenarioURL)
        let ticksPerMs = 60.0 / 1000
        var ticksDone = 0
        var live = -1
        var blurredSongs: [String] = []
        var lowerThirdCues: [Int] = []
        var notesChecked = 0
        for step in scenario.steps where step.atMs < 135_000 {
            let due = Int(Double(step.atMs) * ticksPerMs)
            engine.tick(count: due - ticksDone)
            ticksDone = due
            XCTAssertNil(engine.send(step.cmd), step.cmd)
            engine.tick()
            ticksDone += 1
            XCTAssertTrue(engine.rejections.isEmpty, "\(step.cmd): \(engine.rejections.map(\.message))")
            live = step.cmd == "list 1 cue 1" ? 0 : live + 1
            let cue = list.cues[live]
            let channels = engine.state.channels
            if live == 0 {
                XCTAssertEqual(channels[4]?.content.media?.ref, Self.glow, "the overlay")
                XCTAssertEqual(channels[4]?.attributes.grade.value, half, "at half opacity")
                XCTAssertEqual(channels[6]?.content.media?.ref, Self.logo, "the logo")
                let plan = try XCTUnwrap(engine.lastPlan)
                let main = try XCTUnwrap(plan.stackPasses.first { $0.stack == 1 })
                var order: [Int] = []
                for box in main.boxes where order.last != box.channel { order.append(box.channel) }
                XCTAssertEqual(order, [1, 4, 2, 5, 6], "five layers on the main stack, bottom to top")
            }
            if channels[1]?.attributes.grade.value == blur, !blurredSongs.contains(cue.section ?? "") { blurredSongs.append(cue.section ?? "") }
            if channels[5]?.content.media?.ref == Self.lowerThird { lowerThirdCues.append(live + 1) }
            // The confidence stack's notes box draws the live cue's note.
            if let confidence = engine.lastPlan?.stackPasses.first(where: { $0.stack == 2 }),
               let note = confidence.boxes.first(where: { $0.channel == 7 }) {
                XCTAssertEqual(note.text, cue.note, "cue \(live + 1)")
                notesChecked += 1
            }
        }
        XCTAssertEqual(live, 26, "the pass reached the postlude")
        XCTAssertEqual(blurredSongs, ["Holy, Holy, Holy", "It Is Well with My Soul"], "blurred for every other song")
        XCTAssertEqual(lowerThirdCues, [1, 2, 13, 14, 22, 23], "a lower third on some cues: up on a song's first, down on its third")
        XCTAssertGreaterThan(notesChecked, 20, "the notes were checked across the pass")
        XCTAssertEqual(engine.state.channels[1]?.content.media?.ref, Self.hdHEVC, "the pass ends on the walk-out loop")
        XCTAssertEqual(engine.recording?.encoded.count, ticksDone, "every tick encoded")
    }
}
