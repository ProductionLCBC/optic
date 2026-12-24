import Foundation
import OCore
import OFormats
import XCTest
@testable import OEngine

/// Spec 13 §12, Optimize — "The cues, the defaults, the undo and redo; on air;
/// deleted or replaced meanwhile; locked meanwhile; again after an undo,
/// converting nothing; on a replaced item, refused." On a temporary copy of
/// the fixture, the helper a fake.
final class OptimizeEngineTests: XCTestCase {
    typealias E = EngineFixtures
    var media: MediaFixture!

    override func setUpWithError() throws {
        media = try MediaFixture()
        media.converter.behavior = .hold
    }

    override func tearDown() {
        media = nil
    }

    private var control: ControlLoop { media.control }
    private var index: MediaIndex { control.library.mediaIndex }

    /// The id of what the fake makes of the fixture's dawn: the file isn't text, so the fake writes nothing after its word.
    private var new: String { MediaFixture.id(FakeConverter.Run.made(of: "")) }

    private var done: [String: JSONValue]? { media.mediaEvents.last { $0["op"] == .string("optimize") && $0["state"] == .string("done") } }

    private func uses(_ id: String) -> Int { MediaUse.of(id, library: control.library, machine: control.machine).total }

    /// `media optimize`, its conversion finished.
    private func optimize(_ id: String, line: UInt = #line) {
        XCTAssertNil(media.run("media optimize \(id)"), line: line)
        media.converter.runs.last?.finish()
        media.settle()
    }

    /// Spec 13 §7 — in the old one's folder, in the index that holds it, and "every cue, preset and macro that named the old file
    /// names the new one"; the old one stays, behind the Replaced filter.
    func test_everyUseMovesAndTheOldFileStays() throws {
        let used = uses(E.dawn), old = try XCTUnwrap(index.entry(E.dawn)), lines = control.commandLog.entries.count
        XCTAssertGreaterThan(used, 0)
        XCTAssertNil(media.run("media optimize \(E.dawn)", source: .osc))
        let job = try XCTUnwrap(media.jobs.last)
        XCTAssertEqual(media.events(ofJob: job).compactMap { $0["state"]?.stringValue }, ["waiting", "converting"])
        XCTAssertEqual(media.events(ofJob: job).last?["op"], .string("optimize"))
        XCTAssertEqual(media.events(ofJob: job).last?["file"], .string("dawn.mp4"))
        XCTAssertEqual(media.events(ofJob: job).last?["for"], .array([]))
        XCTAssertEqual(uses(E.dawn), used, "nothing moves until it is made")
        media.converter.runs[0].finish(silenceMs: 40)
        media.settle()
        let entry = try XCTUnwrap(index.entry(new))
        XCTAssertEqual(entry.path, "backgrounds/dawn.mov")
        XCTAssertEqual(entry.defaults, old.defaults)
        XCTAssertEqual(entry.optimized, MediaOptimized(from: E.dawn, reasons: [], silenceMs: 40))
        XCTAssertEqual(uses(E.dawn), 0)
        XCTAssertEqual(uses(new), used)
        XCTAssertEqual(index.replaced[E.dawn], new)
        XCTAssertNotNil(index.entry(E.dawn))
        XCTAssertTrue(media.exists(.mediaRoot, "backgrounds/dawn.mp4"))
        XCTAssertTrue(media.exists(.mediaRoot, "backgrounds/dawn.mov"))
        XCTAssertFalse(control.missing.contains(new))
        XCTAssertEqual(done?["outcome"], .string("imported"))
        XCTAssertEqual(done?["id"], .string(new))
        XCTAssertEqual(done?["for"], .array([]))
        // Two lines: what was asked, and the step it ended in, from the source that asked.
        let logged = control.commandLog.entries.dropFirst(lines).map { ($0.command, $0.source.kind) }
        XCTAssertEqual(logged.count, 2)
        XCTAssertEqual(logged.first?.0, .media(.optimize(id: E.dawn)))
        guard case .media(.replace(E.dawn, new, _))? = logged.last?.0 else { return XCTFail("\(logged)") }
        XCTAssertEqual(logged.last?.1, .osc)
        XCTAssertEqual(media.writtenIndex()?.replaced[E.dawn], new)
        // Asked again, both ways.
        XCTAssertEqual(media.run("media optimize \(E.dawn)")?.reason, .badValue, "it was replaced")
        XCTAssertEqual(media.run("media optimize \(new)")?.reason, .badValue, "it was converted")
        XCTAssertEqual(media.run("media optimize \(E.cross)")?.reason, .badValue, "a still")
    }

    /// "⌘Z just after undoes it and not the edit before, and nothing undone before it can be redone. The new item stays in the
    /// pool; Optimize on the old one again finds it and only replaces."
    func test_undoRedoAndAgain() throws {
        let used = uses(E.dawn)
        XCTAssertNil(media.run("edit media \(E.dawn) defaults.gain -9"))
        XCTAssertNil(media.run("edit media \(E.dawn) defaults.gain -3"))
        XCTAssertNil(media.run("undo"))
        XCTAssertNil(media.run("media optimize \(E.dawn)"))
        XCTAssertEqual(control.history.redo.count, 1, "asking is no edit")
        media.converter.runs[0].finish()
        media.settle()
        XCTAssertEqual(control.history.redo.count, 0)
        XCTAssertNil(media.run("undo"))
        XCTAssertEqual(uses(E.dawn), used)
        XCTAssertEqual(uses(new), 0)
        XCTAssertNil(index.replaced[E.dawn])
        XCTAssertEqual(index.entry(E.dawn)?.defaults.gain, -9, "the edit before it stands")
        XCTAssertNotNil(index.entry(new))
        XCTAssertNil(media.run("redo"))
        XCTAssertEqual(uses(new), used)
        XCTAssertNil(media.run("undo"))
        XCTAssertNil(media.run("media optimize \(E.dawn)"))
        XCTAssertEqual(media.converter.runs.count, 1, "nothing is converted again")
        XCTAssertEqual(uses(new), used)
        XCTAssertEqual(done?["outcome"], .string("known"))
        XCTAssertEqual(done?["id"], .string(new))
    }

    /// "A channel that plays the old file keeps the file it opened, and the next write opens the new one."
    func test_onAir() throws {
        XCTAssertNil(media.run("channel 1 write media \(E.dawn)"))
        media.engine.tick(count: 5)
        let playing = control.model.state.channels[1]?.content
        optimize(E.dawn)
        XCTAssertEqual(control.model.state.channels[1]?.content, playing)
        XCTAssertEqual(index.replaced[E.dawn], new)
        XCTAssertTrue(control.onAirIDs().contains(E.dawn))
    }

    /// "If the item is deleted or replaced meanwhile ... the job ends and keeps nothing".
    func test_deletedOrReplacedMeanwhile() throws {
        for text in ["media delete \(E.dawn)", "media replace \(E.dawn) \(E.mountains)"] {
            media = try MediaFixture()
            media.converter.behavior = .hold
            XCTAssertNil(media.run("media optimize \(E.dawn)"))
            XCTAssertNil(media.run(text), text)
            media.converter.runs[0].finish()
            media.settle()
            XCTAssertEqual(done?["outcome"], .string("refused"), text)
            XCTAssertEqual(done?["reason"], .string("changed"), text)
            XCTAssertNil(index.entry(new), text)
            XCTAssertFalse(media.exists(.mediaRoot, "backgrounds/dawn.mov"), text)
        }
        // While it waits in line.
        media = try MediaFixture()
        media.converter.behavior = .hold
        media.importPath(try media.stage("Clip.mov", "HDR clip"))
        XCTAssertNil(media.run("media optimize \(E.dawn)"))
        XCTAssertNil(media.run("media delete \(E.dawn)"))
        media.converter.runs[0].finish()
        media.settle()
        XCTAssertEqual(done?["reason"], .string("changed"))
        XCTAssertEqual(media.converter.runs.count, 1)
    }

    /// One at a time for an item: a second would only make the same file again.
    func test_askedTwice() throws {
        media.importPath(try media.stage("Clip.mov", "HDR clip"))
        XCTAssertNil(media.run("media optimize \(E.dawn)"))
        XCTAssertEqual(media.run("media optimize \(E.dawn)")?.reason, .badValue, "it waits")
        media.converter.runs[0].finish()
        media.settle()
        XCTAssertEqual(media.run("media optimize \(E.dawn)")?.reason, .badValue, "it converts")
        media.converter.runs[1].finish()
        media.settle()
        XCTAssertEqual(media.run("media optimize \(E.dawn)")?.reason, .badValue, "it was replaced")
        XCTAssertEqual(media.converter.runs.count, 2)
    }

    /// The walk follows an item's file that is moved, and so does its Optimize, waiting or under way.
    func test_movedMeanwhile() throws {
        media.importPath(try media.stage("Clip.mov", "HDR clip"))
        XCTAssertNil(media.run("media optimize \(E.dawn)"))
        try media.move(.mediaRoot, "backgrounds/dawn.mp4", to: "tidy/dawn.mp4")
        media.walk()
        media.converter.runs[0].finish()
        media.settle()
        let run = try XCTUnwrap(media.converter.runs.last)
        XCTAssertTrue(run.source.path.hasSuffix("tidy/dawn.mp4"), run.source.path)
        try media.move(.mediaRoot, "tidy/dawn.mp4", to: "tidier/dawn.mp4")
        media.walk()
        // The helper that finds nothing where it was: another turn, from where it is.
        run.fail("nothing there")
        media.settle()
        let again = try XCTUnwrap(media.converter.runs.last)
        XCTAssertEqual(media.converter.runs.count, 3)
        try media.move(.mediaRoot, "tidier/dawn.mp4", to: "backgrounds/dawn.mp4")
        media.walk()
        again.finished(text: "CONVERTED ")
        media.settle()
        XCTAssertEqual(index.replaced[E.dawn], new)
        XCTAssertEqual(index.entry(new)?.path, "backgrounds/dawn.mov")
    }

    func test_canceledFailedAndAskedForAsItIs() throws {
        XCTAssertNil(media.run("media optimize \(E.dawn)"))
        XCTAssertEqual(media.run("media original \(media.jobs[0])")?.reason, .badValue)
        XCTAssertNil(media.run("media cancel \(media.jobs[0])"))
        XCTAssertEqual(done?["reason"], .string("canceled"))
        media.converter.behavior = .fail
        XCTAssertNil(media.run("media optimize \(E.dawn)"))
        XCTAssertEqual(done?["reason"], .string("convertFailed"))
        XCTAssertEqual(index.entries.count, try MediaFixture().control.library.mediaIndex.entries.count)
        XCTAssertFalse(media.exists(.mediaRoot, "backgrounds/dawn.mov"))
        XCTAssertEqual(control.publishedMedia.jobs, [])
    }

    /// "A job accepted before the station was locked finishes, its replace with it".
    func test_lockedMeanwhile() throws {
        XCTAssertNil(media.run("media optimize \(E.dawn)"))
        control.machine.settings.operatorLock.enabled = true
        XCTAssertEqual(media.run("media optimize \(E.mountains)")?.reason, .operatorLock)
        media.converter.runs[0].finish()
        media.settle()
        XCTAssertEqual(index.replaced[E.dawn], new)
    }

    /// "A read-only library's item is refused with `readOnlyLibrary`".
    func test_aReadOnlyLibrarysItem() throws {
        media = try MediaFixture(writable: false)
        XCTAssertEqual(media.run("media optimize \(E.dawn)")?.reason, .readOnlyLibrary)
        XCTAssertEqual(media.converter.runs.count, 0)
    }
}
