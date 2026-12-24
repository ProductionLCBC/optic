import Foundation
import OCore
import OFormats
import XCTest
@testable import OEngine

/// Spec 13 §12, The import — "The same original again, during and after; each
/// command on each state; a failure with an original the engine plays and one
/// it doesn't; a full disk; the original gone; the engine ending, the helper
/// paused among them; a launch with a part-written file; the original again
/// after the converted item was deleted, or its file removed; a second import
/// whose first is canceled; the original changed while it converts; two in
/// line with a plain file passing them; a name taken; a read-only machine; a
/// locked station. After each, the library's files and entries are exactly
/// those meant." On a temporary copy of the fixture, the helper a fake.
final class ConvertImportEngineTests: XCTestCase {
    typealias E = EngineFixtures
    typealias Run = FakeConverter.Run

    /// What was in the fixture's folders before anything came in.
    private var before: Set<String> = []

    private func fixture(writable: Bool = true, launching: Bool = false, configure: (inout Machine) -> Void = { _ in }) throws -> MediaFixture {
        let media = try MediaFixture(writable: writable, launching: launching, configure: configure)
        before = files(media)
        return media
    }

    private func files(_ media: MediaFixture) -> Set<String> {
        var out: Set<String> = []
        for (root, name) in [(media.mediaRoot, "library"), (media.machineMedia, "machine"), (media.staging, "staging")] {
            for case let path as String in FileManager.default.enumerator(atPath: root.path) ?? .init() where !path.contains(".posters") {
                var isFolder: ObjCBool = false
                FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path, isDirectory: &isFolder)
                if !isFolder.boolValue { out.insert(name + "/" + path) }
            }
        }
        return out
    }

    /// The files that came, and that nothing went.
    private func came(_ media: MediaFixture, _ expected: Set<String>, line: UInt = #line) {
        let now = files(media)
        XCTAssertEqual(now.subtracting(before), expected, line: line)
        XCTAssertEqual(before.subtracting(now), [], line: line)
    }

    private func outcome(_ media: MediaFixture, _ file: String) -> [String: JSONValue]? { media.outcomes.last { $0["file"] == .string(file) } }

    private func states(_ media: MediaFixture, _ job: String) -> [String] {
        media.events(ofJob: job).compactMap { $0["state"]?.stringValue }.reduce(into: []) { if $0.last != $1 { $0.append($1) } }
    }

    /// The entry a file made, its id the hash of what the fake makes of `text`.
    private func converted(_ media: MediaFixture, _ text: String, line: UInt = #line) throws -> MediaEntry {
        try XCTUnwrap(media.control.library.mediaIndex.entry(MediaFixture.id(Run.made(of: text))), line: line)
    }

    // MARK: - One file, start to finish

    /// Spec 13 §5, steps 1 to 5, and §8's events.
    func test_aFileThatNeedsItIsConvertedAndOnlyThatIsKept() throws {
        let media = try fixture()
        let staged = try media.stage("Baptism.mp4", "HDR phone clip")
        XCTAssertNil(media.importPath(staged))
        let entry = try converted(media, "HDR phone clip"), original = MediaFixture.id("HDR phone clip")
        XCTAssertEqual(entry.path, "imports/Baptism.mov")
        XCTAssertEqual(entry.optimized, MediaOptimized(from: original, reasons: ["hdr", "rotated"]))
        XCTAssertEqual(entry.poster, MediaPosters.posterPath(id: entry.id, inMs: 0))
        XCTAssertEqual(media.control.library.mediaIndex.replaced[original], entry.id, "the original's id leads to it")
        XCTAssertNil(media.control.library.mediaIndex.entry(original))
        came(media, ["library/imports/Baptism.mov"])
        XCTAssertEqual(try String(contentsOf: media.url(.mediaRoot, "imports/Baptism.mov"), encoding: .utf8), Run.made(of: "HDR phone clip"))
        let job = try XCTUnwrap(media.jobs.last)
        XCTAssertEqual(states(media, job), ["hashing", "waiting", "converting", "reading", "poster", "copying", "done"])
        let waiting = try XCTUnwrap(media.events(ofJob: job).first { $0["state"] == .string("waiting") })
        XCTAssertEqual(waiting["for"], .array([.string("hdr"), .string("rotated")]), "said before its turn comes (G-279)")
        XCTAssertNil(waiting["format"], "the engine plays the original")
        let converting = try XCTUnwrap(media.events(ofJob: job).first { $0["state"] == .string("converting") })
        XCTAssertEqual(converting["for"], .array([.string("hdr"), .string("rotated")]))
        XCTAssertNil(converting["format"])
        XCTAssertEqual(converting["progress"], .number(0))
        XCTAssertEqual(converting["paused"], .bool(false))
        let done = try XCTUnwrap(outcome(media, "Baptism.mp4"))
        XCTAssertEqual(done["outcome"], .string("imported"))
        XCTAssertEqual(done["id"], .string(entry.id))
        XCTAssertEqual(done["for"], .array([.string("hdr"), .string("rotated")]))
        XCTAssertNil(done["note"])
        XCTAssertEqual(media.writtenIndex()?.entry(entry.id)?.optimized, entry.optimized)
        XCTAssertTrue(media.converter.runs[0].destination.path.hasPrefix(media.staging.path), "written in the staging folder")
        // Again, and by a second name: the item is there.
        for name in ["Baptism.mp4", "Copy of Baptism.mp4"] {
            XCTAssertNil(media.importPath(try media.stage(name, "HDR phone clip")))
            XCTAssertEqual(outcome(media, name)?["outcome"], .string("known"))
            XCTAssertEqual(outcome(media, name)?["id"], .string(entry.id))
        }
        XCTAssertEqual(media.converter.runs.count, 1)
        came(media, ["library/imports/Baptism.mov"])
    }

    func test_silenceAndAFileFromElsewhere() throws {
        let media = try fixture()
        media.converter.behavior = .hold
        let elsewhere = media.folder.appendingPathComponent("Card/Clip.MP4")
        try FileManager.default.createDirectory(at: elsewhere.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("HDR card clip".utf8).write(to: elsewhere)
        XCTAssertNil(media.importPath(elsewhere))
        media.converter.runs[0].finish(silenceMs: 800)
        media.settle()
        XCTAssertEqual(try converted(media, "HDR card clip").optimized?.silenceMs, 800)
        XCTAssertTrue(FileManager.default.fileExists(atPath: elsewhere.path), "his own file stays where it was")
        came(media, ["library/imports/Clip.mov"])
    }

    /// Spec 13 §2 — `optimizeOnImport` off, and §8's `original`: a file Spec 8 takes comes in as it is, and one it doesn't is refused.
    func test_theSettingOffAndOriginalConvertNothing() throws {
        let off = try fixture { $0.settings.optimizeOnImport = false }
        let on = try fixture()
        for (media, word) in [(off, ""), (on, " original")] {
            XCTAssertNil(media.run("media import \"\(try media.stage("Baptism.mp4", "HDR phone clip").path)\"\(word)"))
            XCTAssertNil(media.run("media import \"\(try media.stage("Old.mpg", "MPEG2 tape").path)\"\(word)"))
            XCTAssertEqual(outcome(media, "Baptism.mp4")?["outcome"], .string("imported"))
            let entry = try XCTUnwrap(media.control.library.mediaIndex.entry(MediaFixture.id("HDR phone clip")))
            XCTAssertNil(entry.optimized)
            XCTAssertEqual(entry.path, "imports/Baptism.mp4")
            XCTAssertEqual(outcome(media, "Old.mpg")?["reason"], .string("unsupported"))
            XCTAssertEqual(outcome(media, "Old.mpg")?["format"], .string("mp2v video"))
            XCTAssertEqual(media.converter.runs.count, 0)
            XCTAssertTrue(media.exists(.mediaRoot, "imports/Baptism.mp4"))
        }
    }

    // MARK: - The line

    /// "Files that need converting wait in line, in the order they came. Files that don't are copied past them."
    func test_twoInLineAndAPlainFilePassingThem() throws {
        let media = try fixture()
        media.converter.behavior = .hold
        media.importPath(try media.stage("One.mov", "HDR one"))
        media.importPath(try media.stage("Two.mov", "MPEG2 two"))
        media.importPath(try media.stage("Three.mov", "HDR three"))
        media.importPath(try media.stage("Plain.mov", "plain"))
        XCTAssertEqual(outcome(media, "Plain.mov")?["outcome"], .string("imported"))
        XCTAssertNil(outcome(media, "One.mov"))
        XCTAssertEqual(media.converter.sources, ["One.mov"], "one at a time")
        XCTAssertEqual(media.jobs.map { states(media, $0).last }, ["converting", "waiting", "waiting", "done"])
        media.converter.runs[0].finish()
        media.settle()
        XCTAssertEqual(media.converter.sources, ["One.mov", "Two.mov"])
        XCTAssertEqual(outcome(media, "One.mov")?["outcome"], .string("imported"))
        media.converter.runs[1].finish()
        media.settle()
        media.converter.runs[2].finish()
        media.settle()
        came(media, ["library/imports/One.mov", "library/imports/Two.mov", "library/imports/Three.mov", "library/imports/Plain.mov"])
        XCTAssertEqual(try converted(media, "MPEG2 two").optimized?.reasons, ["codec"])
    }

    /// "The new file ... under the original's name ... numbered as any import is when the name is taken", and a dropped folder's subfolders.
    func test_namesAndFolders() throws {
        let media = try fixture()
        try media.stage("Trip/Day 1/Clip.mp4", "HDR day one")
        try media.stage("Trip/Day 1/Clip.mov", "plain clip")
        try media.stage("Trip/Day 2/Clip.mp4", "HDR day two")
        XCTAssertNil(media.importPath(media.staging.appendingPathComponent("Trip")))
        came(media, ["library/imports/Trip/Day 1/Clip.mov", "library/imports/Trip/Day 1/Clip 2.mov", "library/imports/Trip/Day 2/Clip.mov"])
        XCTAssertEqual(try converted(media, "HDR day one").folder, "imports/Trip/Day 1")
        XCTAssertFalse(FileManager.default.fileExists(atPath: media.staging.appendingPathComponent("Trip").path), "nothing of the drop is left")
        XCTAssertTrue(FileManager.default.fileExists(atPath: media.staging.path))
    }

    /// "A second import of a file that is being converted waits for the first and resolves to its item."
    func test_theSameOriginalWhileItConverts() throws {
        let media = try fixture()
        media.converter.behavior = .hold
        media.importPath(try media.stage("Clip.mov", "HDR clip"))
        media.importPath(try media.stage("Other.mov", "HDR other"))
        media.importPath(try media.stage("Clip again.mov", "HDR clip"))
        XCTAssertNil(outcome(media, "Clip again.mov"))
        media.converter.runs[0].finish()
        media.settle()
        XCTAssertEqual(outcome(media, "Clip again.mov")?["outcome"], .string("known"), "it doesn't wait for the others in line")
        XCTAssertEqual(outcome(media, "Clip again.mov")?["id"], outcome(media, "Clip.mov")?["id"])
        XCTAssertEqual(media.converter.sources, ["Clip.mov", "Other.mov"])
        media.converter.runs[1].finish()
        media.settle()
        came(media, ["library/imports/Clip.mov", "library/imports/Other.mov"])
    }

    /// "If the first comes to nothing, the second takes its own turn"; and one asked for as it is doesn't wait at all.
    func test_aSecondImportWhoseFirstIsCanceledAndOneAskedForAsItIs() throws {
        let media = try fixture()
        media.converter.behavior = .hold
        media.importPath(try media.stage("Clip.mov", "HDR clip"))
        media.importPath(try media.stage("Second.mov", "HDR clip"))
        XCTAssertNil(media.run("media cancel \(media.jobs[0])"))
        XCTAssertEqual(outcome(media, "Clip.mov")?["reason"], .string("canceled"))
        XCTAssertEqual(media.converter.sources, ["Clip.mov", "Second.mov"])
        XCTAssertNil(media.run("media import \"\(try media.stage("As it is.mov", "HDR clip").path)\" original"))
        XCTAssertEqual(outcome(media, "As it is.mov")?["outcome"], .string("imported"))
        // The conversion that was under way finds the original there, and its file is taken away again.
        media.converter.runs[1].finish()
        media.settle()
        XCTAssertEqual(outcome(media, "Second.mov")?["outcome"], .string("known"))
        XCTAssertEqual(outcome(media, "Second.mov")?["id"], .string(MediaFixture.id("HDR clip")))
        came(media, ["library/imports/As it is.mov"])
        XCTAssertEqual(media.control.library.mediaIndex.replaced[MediaFixture.id("HDR clip")], nil)
    }

    // MARK: - Use the original, and cancel (§5, §8)

    func test_useTheOriginal() throws {
        let media = try fixture()
        media.converter.behavior = .hold
        media.importPath(try media.stage("One.mov", "HDR one"))
        media.importPath(try media.stage("Two.mov", "HDR two"))
        media.importPath(try media.stage("Tape.mpg", "MPEG2 tape"))
        let jobs = media.jobs
        XCTAssertNil(media.run("media original \(jobs[1])"), "one that waits")
        XCTAssertEqual(outcome(media, "Two.mov")?["outcome"], .string("imported"))
        XCTAssertNil(outcome(media, "Two.mov")?["for"])
        XCTAssertNil(outcome(media, "Two.mov")?["note"])
        XCTAssertNil(media.run("media original \(jobs[0].uppercased())"), "one that converts")
        XCTAssertEqual(outcome(media, "One.mov")?["id"], .string(MediaFixture.id("HDR one")))
        XCTAssertEqual(media.converter.runs[0].calls, ["end"])
        XCTAssertEqual(media.run("media original \(jobs[2])")?.reason, .badValue, "one the engine can't play")
        XCTAssertEqual(media.run("media original \(jobs[0])")?.reason, .unknownObject, "one that is done")
        XCTAssertEqual(media.run("media original j-00000000")?.reason, .unknownObject)
        XCTAssertEqual(media.converter.sources, ["One.mov", "Tape.mpg"])
        media.converter.runs[1].finish()
        media.settle()
        came(media, ["library/imports/One.mov", "library/imports/Two.mov", "library/imports/Tape.mov"])
    }

    /// `media original` on a folder's job: the files the engine can play come in, and the rest go on converting.
    func test_useTheOriginalsOfAFolder() throws {
        let media = try fixture()
        media.converter.behavior = .hold
        try media.stage("Drop/a.mov", "HDR a")
        try media.stage("Drop/b.mpg", "MPEG2 b")
        try media.stage("Drop/c.mov", "HDR c")
        media.importPath(media.staging.appendingPathComponent("Drop"))
        let job = media.jobs[0]
        XCTAssertEqual(media.run("media original \(job) \"Drop/b.mpg\"")?.reason, .badValue)
        XCTAssertNil(media.run("media original \(job)"))
        came(media, ["library/imports/Drop/a.mov", "library/imports/Drop/c.mov", "staging/Drop/b.mpg"])
        XCTAssertEqual(media.converter.sources.last, "b.mpg")
        media.converter.runs.last?.finish()
        media.settle()
        came(media, ["library/imports/Drop/a.mov", "library/imports/Drop/c.mov", "library/imports/Drop/b.mov"])
    }

    /// "`media cancel` ... Nothing comes in."
    func test_cancel() throws {
        let media = try fixture()
        media.converter.behavior = .hold
        try media.stage("Drop/a.mov", "HDR a")
        try media.stage("Drop/b.mov", "HDR b")
        try media.stage("Drop/c.mov", "HDR c")
        media.importPath(media.staging.appendingPathComponent("Drop"))
        let job = media.jobs[0]
        XCTAssertNil(media.run("media cancel \(job) \"Drop/b.mov\""))
        XCTAssertEqual(outcome(media, "Drop/b.mov")?["outcome"], .string("refused"))
        XCTAssertEqual(outcome(media, "Drop/b.mov")?["reason"], .string("canceled"))
        XCTAssertEqual(media.run("media cancel \(job) \"Drop/b.mov\"")?.reason, .unknownObject)
        XCTAssertNil(media.run("media cancel \(job)"))
        XCTAssertEqual(outcome(media, "Drop/a.mov")?["reason"], .string("canceled"))
        XCTAssertEqual(outcome(media, "Drop/c.mov")?["reason"], .string("canceled"))
        XCTAssertEqual(media.converter.runs.map(\.calls), [["end"]])
        XCTAssertEqual(media.run("media cancel \(job)")?.reason, .unknownObject)
        came(media, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: media.staging.appendingPathComponent("Drop").path))
        XCTAssertEqual(media.control.publishedMedia.jobs, [])
    }

    /// Canceled just as its turn came: its `done` is the last that is said of it, so no app is left with a job that never ends.
    func test_aCancelAsItsTurnComesIsTheLastWord() throws {
        let media = try fixture()
        let job = "j-12345678"
        let staged = try media.stage("phone.mov", "HDR phone")
        media.free.asked = { [worker = media.worker!] in
            // The first look at the disk is the import's own; the one as its turn comes finds it in hand.
            if worker.line.isConverting { worker.cancel(job: job, file: nil) }
        }
        media.worker.importPath(job: job, path: staged.path)
        media.settle()
        let states = media.events(ofJob: job).compactMap { $0["state"]?.stringValue }
        XCTAssertEqual(states.last, "done", "\(states)")
        XCTAssertFalse(states.contains("converting"), "\(states)")
        XCTAssertEqual(outcome(media, "phone.mov")?["reason"], .string("canceled"))
        XCTAssertEqual(media.control.publishedMedia.jobs, [])
    }

    /// A folder with no file in it ends its job.
    func test_anEmptyFolderIsRefused() throws {
        let media = try fixture()
        let folder = media.staging.appendingPathComponent("Nothing")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Inside"), withIntermediateDirectories: true)
        media.importPath(folder)
        XCTAssertEqual(outcome(media, "Nothing")?["outcome"], .string("refused"))
        came(media, [])
    }

    /// "It is for the Sunday morning when a file is wanted now": it waits for the file in hand, and not for the rest of a folder.
    func test_useTheOriginalPassesTheRestOfAFolder() throws {
        let asked = Asked()
        let media = try MediaFixture(beforeCopy: { url in
            if url.lastPathComponent == "2 plain.mov" { asked.now() }
        })
        before = files(media)
        media.converter.behavior = .hold
        try media.stage("Drop/1 phone.mov", "HDR phone")
        for n in 2...6 { try media.stage("Drop/\(n) plain.mov", "plain \(n)") }
        asked.work = { [worker = media.worker!] in
            // As a command on the control thread does, while the folder is copied.
            let job = worker.line.items(job: asked.job, file: nil)
            XCTAssertEqual(job.count, 1)
            worker.useOriginal(job: asked.job, file: nil)
        }
        asked.job = "j-12345678"
        media.worker.importPath(job: asked.job, path: media.staging.appendingPathComponent("Drop").path)
        media.settle()
        let order = media.outcomes.compactMap { $0["file"]?.stringValue }
        XCTAssertEqual(order, ["Drop/2 plain.mov", "Drop/1 phone.mov", "Drop/3 plain.mov", "Drop/4 plain.mov", "Drop/5 plain.mov", "Drop/6 plain.mov"])
        XCTAssertEqual(outcome(media, "Drop/1 phone.mov")?["id"], .string(MediaFixture.id("HDR phone")))
        // And a walk: what came in while it read is there when it is done.
        XCTAssertFalse(media.control.missing.contains(MediaFixture.id("HDR phone")))
    }

    private final class Asked: @unchecked Sendable {
        var job = ""
        var work: () -> Void = {}
        func now() { work() }
    }

    // MARK: - When it fails (§5)

    func test_aFailureBringsInWhatTheEngineCanPlay() throws {
        for behavior in [FakeConverter.Behavior.fail, .refuse] {
            let media = try fixture()
            media.converter.behavior = behavior
            media.importPath(try media.stage("Baptism.mp4", "HDR phone clip"))
            media.importPath(try media.stage("Tape.mpg", "MPEG2 tape"))
            let done = try XCTUnwrap(outcome(media, "Baptism.mp4"))
            XCTAssertEqual(done["outcome"], .string("imported"))
            XCTAssertEqual(done["note"], .string("notConverted"))
            XCTAssertEqual(done["id"], .string(MediaFixture.id("HDR phone clip")))
            let refused = try XCTUnwrap(outcome(media, "Tape.mpg"))
            XCTAssertEqual(refused["reason"], .string("convertFailed"))
            XCTAssertEqual(refused["format"], .string("mp2v video"))
            came(media, ["library/imports/Baptism.mp4"])
            XCTAssertEqual(media.control.library.mediaIndex.replaced, try MediaFixture().control.library.mediaIndex.replaced)
        }
    }

    /// "makes no progress for thirty seconds while it isn't paused".
    func test_aHelperThatIsStuckIsEnded() throws {
        let media = try fixture()
        media.converter.behavior = .hold
        media.importPath(try media.stage("Clip.mov", "HDR clip"))
        let run = media.converter.runs[0]
        media.engine.tick(count: 60 * 20)
        run.progress(0.1)
        media.engine.tick(count: 60 * 29)
        XCTAssertEqual(run.calls, [], "it said something in that time")
        // Paused for a minute, which doesn't count.
        media.control.strain = { ShowStrain(heat: .serious) }
        media.engine.tick(count: 60 * 60)
        XCTAssertEqual(run.calls, ["pause"])
        media.control.strain = nil
        media.engine.tick(count: 60 * 5 + 60 * 29)
        XCTAssertEqual(run.calls, ["pause", "resume"])
        media.engine.tick(count: 60 * 2)
        XCTAssertEqual(run.calls, ["pause", "resume", "end"])
        media.settle()
        XCTAssertEqual(outcome(media, "Clip.mov")?["note"], .string("notConverted"))
        came(media, ["library/imports/Clip.mov"])
    }

    /// "A disk that would be left with under 1 GB stops it with `diskFull`, and brings in nothing."
    func test_aFullDisk() throws {
        let media = try fixture()
        media.converter.behavior = .hold
        media.importPath(try media.stage("Clip.mov", "HDR clip"))
        media.free.bytes = 900_000_000
        media.converter.runs[0].progress(0.5)
        media.settle()
        XCTAssertEqual(media.converter.runs[0].calls, ["end"])
        XCTAssertEqual(outcome(media, "Clip.mov")?["reason"], .string("diskFull"))
        media.importPath(try media.stage("Next.mov", "HDR next"))
        XCTAssertEqual(outcome(media, "Next.mov")?["reason"], .string("diskFull"))
        XCTAssertEqual(media.converter.runs.count, 1, "nothing is started")
        came(media, [])
    }

    /// "The original must still have the size and date it had when it was hashed, or the import is refused with `changed`."
    func test_theOriginalChangedOrGoneWhileItConverts() throws {
        let media = try fixture()
        media.converter.behavior = .hold
        let elsewhere = media.folder.appendingPathComponent("Elsewhere.mov"), waiting = media.folder.appendingPathComponent("Waiting.mov")
        try Data("HDR clip".utf8).write(to: elsewhere)
        try Data("HDR waits".utf8).write(to: waiting)
        media.importPath(elsewhere)
        media.importPath(waiting)
        try Data("HDR clip, saved again".utf8).write(to: elsewhere)
        try FileManager.default.removeItem(at: waiting)
        media.converter.runs[0].finish()
        media.settle()
        XCTAssertEqual(outcome(media, "Elsewhere.mov")?["reason"], .string("changed"))
        XCTAssertEqual(outcome(media, "Waiting.mov")?["reason"], .string("changed"))
        XCTAssertEqual(media.converter.runs.count, 1)
        came(media, [])
    }

    /// "If the engine ends ... The import is lost, as an import is today, and the next launch empties the staging folder."
    func test_theEngineEndingAndTheNextLaunch() throws {
        let media = try fixture()
        media.converter.behavior = .hold
        media.importPath(try media.stage("Clip.mov", "HDR clip"))
        media.importPath(try media.stage("Waits.mov", "HDR waits"))
        media.control.strain = { ShowStrain(memory: .warning) }
        media.engine.tick(count: 2)
        XCTAssertEqual(media.converter.runs[0].calls, ["pause"])
        media.worker.stopConverting()
        XCTAssertEqual(media.converter.runs[0].calls, ["pause", "end"])
        try Data("PART".utf8).write(to: media.converter.runs[0].destination)
        try media.launch()
        came(media, [])
        XCTAssertEqual(media.converter.runs.count, 1, "nothing is taken up again")
    }

    /// "Refused with `changed`", whatever the helper made of a file that went from under it (§10).
    func test_theOriginalGoneAndTheHelperFailing() throws {
        let media = try fixture()
        media.converter.behavior = .hold
        let tape = media.folder.appendingPathComponent("Tape.mpg")
        try Data("MPEG2 tape".utf8).write(to: tape)
        media.importPath(tape)
        try FileManager.default.removeItem(at: tape)
        media.converter.runs[0].fail("reading it: nothing there")
        media.settle()
        XCTAssertEqual(outcome(media, "Tape.mpg")?["reason"], .string("changed"))
        came(media, [])
    }

    /// The engine told to stop as a converted file is about to go in: nothing goes in, and nothing is left beside it.
    func test_stoppingAsAConvertedFileGoesIn() throws {
        let asked = Asked()
        let media = try MediaFixture(beforeCopy: { _ in asked.now() })
        before = files(media)
        asked.work = { [line = media.worker.line] in line.close() }
        media.importPath(try media.stage("Clip.mov", "HDR clip"))
        came(media, [])
        let id = MediaFixture.id(Run.made(of: "HDR clip"))
        XCTAssertNil(media.control.library.mediaIndex.entry(id))
        XCTAssertFalse(media.exists(.mediaRoot, try XCTUnwrap(MediaPosters.posterPath(id: id, inMs: 0))))
        // One that went in just before is in the index when the engine has stopped.
        let other = try fixture()
        other.converter.behavior = .hold
        other.importPath(try other.stage("Clip.mov", "HDR clip"))
        other.converter.runs[0].finish()
        other.worker.waitUntilIdle()
        other.worker.stopConverting()
        other.engine.engine.stop()
        XCTAssertEqual(other.writtenIndex()?.entry(id)?.optimized?.from, MediaFixture.id("HDR clip"))
        came(other, ["library/imports/Clip.mov"])
    }

    // MARK: - The item that went (§5, step 1)

    /// What an import reported is remembered only until the library has it: an item deleted at once leaves neither its id nor
    /// its name behind, so its file dropped again comes in, under its own name.
    func test_anItemDeletedAtOnceLeavesNothingBehind() throws {
        let media = try fixture()
        for (file, bytes) in [("Clip.mov", "HDR clip"), ("Plain.mov", "plain clip"), ("Plain 2.mov", "another")] {
            media.importPath(try media.stage(file, bytes))
            let reported = media.worker.current().reported
            XCTAssertEqual(reported.ids, [])
            XCTAssertEqual(reported.claimed, [])
            XCTAssertEqual(reported.converted, [:])
            let id = try XCTUnwrap(outcome(media, file)?["id"]?.stringValue)
            XCTAssertNil(media.run("media delete \(id)"))
            came(media, [])
            // The fake's conversion gives the same bytes twice, as no real one does.
            if bytes.hasPrefix("HDR") { continue }
            media.importPath(try media.stage(file, bytes))
            XCTAssertNotEqual(outcome(media, file)?["outcome"], .string("refused"))
            came(media, ["library/imports/" + file])
            XCTAssertNil(media.run("media delete \(id)"))
        }
    }

    /// The id leads to a converted item that is deleted or missing: "the item it makes takes the old one's place".
    func test_theOriginalAgainAfterItsConvertedItemWent() throws {
        for removed in [false, true] {
            let media = try fixture()
            media.importPath(try media.stage("Clip.mov", "HDR clip"))
            let first = try converted(media, "HDR clip")
            XCTAssertNil(media.run("edit media \(first.id) defaults.gain -6"))
            if removed {
                try media.remove(.mediaRoot, first.path)
                media.walk()
            } else {
                XCTAssertNil(media.run("media delete \(first.id)"))
            }
            // The same bytes would be the same item: a real conversion never gives them twice.
            media.converter.behavior = .hold
            media.importPath(try media.stage("Clip.mov", "HDR clip"))
            let run = try XCTUnwrap(media.converter.runs.last)
            XCTAssertEqual(media.converter.runs.count, 2, "removed: \(removed)")
            try Data("CONVERTED another way".utf8).write(to: run.destination)
            media.converter.behavior = .finish
            run.finished()
            media.settle()
            let second = MediaFixture.id("CONVERTED another way"), index = media.control.library.mediaIndex
            XCTAssertEqual(outcome(media, "Clip.mov")?["id"], .string(second))
            XCTAssertEqual(index.replaced[first.id], second)
            XCTAssertEqual(index.replaced[MediaFixture.id("HDR clip")], second)
            XCTAssertEqual(index.entry(second)?.defaults.gain, -6, "it takes the old one's defaults")
            // Spec 8 §3 — a name a missing entry's path holds is taken.
            came(media, [removed ? "library/imports/Clip 2.mov" : "library/imports/Clip.mov"])
        }
    }

    /// Optimize kept the old file; its converted item was deleted; the old file dropped again takes its place, nothing copied.
    func test_anOriginalThatIsStillThereTakesThePlaceBack() throws {
        let media = try fixture()
        media.importPath(try media.stage("Clip.mov", "plain clip"))
        let old = MediaFixture.id("plain clip")
        XCTAssertNil(media.run("media optimize \(old)"))
        let new = try converted(media, "plain clip")
        XCTAssertNil(media.run("media delete \(new.id)"))
        XCTAssertNil(media.importPath(try media.stage("Clip.mov", "plain clip")))
        XCTAssertEqual(outcome(media, "Clip.mov")?["outcome"], .string("known"))
        XCTAssertEqual(outcome(media, "Clip.mov")?["id"], .string(old))
        XCTAssertNil(media.control.library.mediaIndex.replaced[old])
        XCTAssertEqual(media.control.library.mediaIndex.replaced[new.id], old)
        came(media, ["library/imports/Clip.mov"])
        // The same from where it lies in the library, which the walk reads.
        XCTAssertNil(media.run("media optimize \(old)"))
        XCTAssertEqual(media.converter.runs.count, 2)
        XCTAssertNil(media.run("media delete \(new.id)"))
        XCTAssertNil(media.importPath(media.url(.mediaRoot, "imports/Clip.mov")))
        XCTAssertEqual(outcome(media, "Clip.mov")?["id"], .string(old))
        XCTAssertNil(media.control.library.mediaIndex.replaced[old])
    }

    // MARK: - Machines and locks

    /// "A machine whose masters are read-only converts its own imports into `machine/media/`, with its machine index's
    /// `replaced` map, and writes nothing in the library".
    func test_aReadOnlyMachine() throws {
        let media = try fixture(writable: false)
        let index = try Data(contentsOf: media.libraryRoot.appendingPathComponent("media-index.json"))
        media.importPath(try media.stage("Clip.mov", "HDR clip"))
        let id = MediaFixture.id(Run.made(of: "HDR clip"))
        XCTAssertEqual(media.control.machine.mediaLocal.entry(id)?.optimized?.from, MediaFixture.id("HDR clip"))
        XCTAssertEqual(media.control.machine.mediaLocal.replaced[MediaFixture.id("HDR clip")], id)
        came(media, ["machine/imports/Clip.mov"])
        XCTAssertEqual(try Data(contentsOf: media.libraryRoot.appendingPathComponent("media-index.json")), index)
    }

    /// "An import on its way doesn't stop when the station is locked".
    func test_aLockedStation() throws {
        let media = try fixture()
        media.converter.behavior = .hold
        media.importPath(try media.stage("Clip.mov", "HDR clip"))
        media.importPath(try media.stage("Waits.mov", "HDR waits"))
        media.control.machine.settings.operatorLock.enabled = true
        XCTAssertEqual(media.run("media cancel \(media.jobs[0])")?.reason, .operatorLock)
        XCTAssertEqual(media.run("media original \(media.jobs[0])")?.reason, .operatorLock)
        media.converter.runs[0].finish()
        media.settle()
        media.converter.runs[1].finish()
        media.settle()
        came(media, ["library/imports/Clip.mov", "library/imports/Waits.mov"])
    }

    // MARK: - What the app is told (§8)

    /// `secondsLeft` "once it is known", `paused`, and the query's `jobs`.
    func test_progressAndTheJobsUnderWay() throws {
        let media = try fixture()
        media.converter.behavior = .hold
        media.importPath(try media.stage("Clip.mov", "HDR clip"))
        media.importPath(try media.stage("Waits.mov", "HDR waits"))
        let run = media.converter.runs[0], job = media.jobs[0]
        func last() -> [String: JSONValue]? { media.events(ofJob: job).last { $0["state"] == .string("converting") } }
        run.progress(0.05)
        media.engine.tick()
        XCTAssertEqual(last()?["progress"], .number(0.05))
        XCTAssertNil(last()?["secondsLeft"], "too soon to say")
        media.engine.tick(count: 600)
        run.progress(0.25)
        media.engine.tick()
        XCTAssertEqual(try XCTUnwrap(last()?["secondsLeft"]?.doubleValue), 31, accuracy: 1, "ten seconds for a quarter")
        media.control.strain = { ShowStrain(gpuBehind: true) }
        media.engine.tick(count: 2)
        XCTAssertEqual(last()?["paused"], .bool(true))
        XCTAssertEqual(last()?["progress"], .number(0.25))
        let jobs = media.control.publishedMedia.jobs.compactMap(\.objectValue)
        XCTAssertEqual(jobs.map { $0["file"] }, [.string("Clip.mov"), .string("Waits.mov")])
        XCTAssertEqual(jobs.map { $0["state"] }, [.string("converting"), .string("waiting")])
        XCTAssertEqual(jobs[0]["paused"], .bool(true))
    }

    /// "The walk reads it, once, for the videos already there": each file once, whatever is walked after, and nothing written
    /// in a read-only library.
    func test_theWalkReadsEachVideosFactsOnce() throws {
        let media = try fixture(writable: false)
        let videos = media.control.library.mediaIndex.entries.filter { $0.kind == .video && !media.control.missing.contains($0.id) }
        XCTAssertGreaterThan(videos.count, 0)
        for video in videos {
            XCTAssertEqual(media.probe.asked.filter { $0 == (video.path as NSString).lastPathComponent }.count, 1, video.path)
            XCTAssertEqual(media.control.mediaCache.facts(of: video.id), FakeMediaProbe.plain)
        }
        // The walk's last word says how many it read, and a walk that read none says nothing of it (Spec 13 §8; G-287).
        func read() -> [JSONValue?] { media.mediaEvents.filter { $0["op"] == .string("walk") && $0["state"] == .string("done") }.map { $0["read"] } }
        XCTAssertEqual(read().last, .number(Double(videos.count)))
        let asked = media.probe.asked.count
        media.walk()
        XCTAssertEqual(media.probe.asked.count, asked)
        XCTAssertEqual(read().last, .some(nil))
        // Nor at the next launch: the cache has it.
        try media.launch(writable: false)
        XCTAssertEqual(media.probe.asked.count, asked)
        // But one whose hardware decoder macOS couldn't say is asked again then.
        try media.write(.machineMedia, "later.mov", "NOT SAID")
        media.walk()
        media.walk()
        XCTAssertEqual(media.probe.asked.filter { $0 == "later.mov" }.count, 1)
        try media.launch(writable: false)
        XCTAssertEqual(media.probe.asked.filter { $0 == "later.mov" }.count, 2)
    }
}
