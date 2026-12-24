import AVFoundation
import Foundation
import OCore
import XCTest
@testable import OEngine

/// Spec 13 §12, Giving way — "In the helper itself: it pauses, goes on, stops
/// when told, and ends when the engine does, paused or not." The real
/// `oengine convert`, built beside these tests, over its real pipes; it
/// converts for real, so the hosted runner skips it.
final class ConvertProcessTests: XCTestCase {
    private var folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("o-helper-\(UUID().uuidString)")

    override func setUpWithError() throws {
        try MetalHarness.skipOnHostedRunner("conversions")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    /// The program beside this test bundle.
    static var program: URL {
        Bundle(for: ConvertProcessTests.self).bundleURL.deletingLastPathComponent().appendingPathComponent("oengine")
    }

    /// What a run told, in order, and a wait for its end.
    private final class Told: @unchecked Sendable {
        private let condition = NSCondition()
        private var news: [ConversionNews] = []

        func hear(_ one: ConversionNews) {
            condition.lock()
            news.append(one)
            condition.broadcast()
            condition.unlock()
        }

        var all: [ConversionNews] {
            condition.lock()
            defer { condition.unlock() }
            return news
        }

        func wait(seconds: Double = 30, until enough: ([ConversionNews]) -> Bool) -> Bool {
            let end = Date().addingTimeInterval(seconds)
            condition.lock()
            defer { condition.unlock() }
            while !enough(news) { if !condition.wait(until: end) { return enough(news) } }
            return true
        }

        static func ended(_ news: [ConversionNews]) -> Bool {
            switch news.last {
            case .done?, .failed?: return true
            default: return false
            }
        }
    }

    private var destination: URL { folder.appendingPathComponent("copy.mov") }

    /// A clip that takes the helper a second or more, made once for all of these.
    private static let clip = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("o-helper-long-\(UUID().uuidString).mov")
    private static let made: Result<URL, Error> = Result {
        try ConvertClip(times: ConvertClip.steady(150, 60, 1)) { $0.color = .hlg; $0.width = 3840; $0.height = 2160; $0.sound = .init(seconds: 2.5); $0.bitRate = 40_000_000 }.write(to: clip)
        return clip
    }

    override class func tearDown() {
        try? FileManager.default.removeItem(at: clip)
    }

    private func long() throws -> URL { try Self.made.get() }

    private func start(_ source: URL, _ told: Told) throws -> ConvertProcess.Run {
        try XCTUnwrap(ConvertProcess(executable: Self.program).start(source, to: destination) { told.hear($0) } as? ConvertProcess.Run)
    }

    private func isThere(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 }

    func test_itConvertsPausesGoesOnAndFinishes() throws {
        let source = try long(), told = Told()
        let run = try start(source, told)
        XCTAssertTrue(told.wait { $0.contains { if case .progress(let share) = $0 { return share > 0 }; return false } }, "\(told.all)")
        var info = proc_taskinfo()
        proc_pidinfo(run.pid, PROC_PIDTASKINFO, 0, &info, Int32(MemoryLayout<proc_taskinfo>.size))
        XCTAssertEqual(info.pti_priority, 4, "at background priority, where an ordinary process is at 31")
        run.pause()
        Thread.sleep(forTimeInterval: 0.5)
        let paused = told.all
        XCTAssertFalse(Told.ended(paused), "it was still converting")
        Thread.sleep(forTimeInterval: 0.7)
        XCTAssertEqual(told.all, paused, "and says nothing while it waits")
        run.resume()
        XCTAssertTrue(told.wait(until: Told.ended))
        XCTAssertEqual(told.all.last, .done(ConversionResult(frames: 150, silenceMs: 0)))
        XCTAssertEqual(try ReadClip(destination).frames.map(\.number), Array(0..<150))
        let shares = told.all.compactMap { if case .progress(let share) = $0 { return share }; return nil }
        XCTAssertEqual(shares, shares.sorted())
        XCTAssertFalse(isThere(run.pid), "nothing of it is left running")
    }

    /// "the helper sees it go, paused or not, and ends too": its input closing is all it knows of the engine.
    func test_itEndsWhenItsInputCloses() throws {
        let source = try long()
        for paused in [false, true] {
            let told = Told(), run = try start(source, told)
            XCTAssertTrue(told.wait { !$0.isEmpty })
            if paused {
                run.pause()
                Thread.sleep(forTimeInterval: 0.3)
            }
            run.end()
            XCTAssertTrue(told.wait(seconds: 5, until: Told.ended), "paused: \(paused)")
            guard case .failed? = told.all.last else { return XCTFail("\(told.all)") }
            XCTAssertFalse(isThere(run.pid))
            XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path), "and leaves nothing")
        }
    }

    /// "A codec that crashes ends the helper and never the engine", and one that is stuck is made to end.
    func test_aHelperThatDiesOrHangsIsAFailure() throws {
        let source = try long()
        let died = Told(), first = try start(source, died)
        XCTAssertTrue(died.wait { !$0.isEmpty })
        kill(first.pid, SIGKILL)
        XCTAssertTrue(died.wait(seconds: 5, until: Told.ended))
        XCTAssertEqual(died.all.last, .failed("the helper ended by signal 9"))
        first.pause()
        first.end()

        let hung = Told(), second = try start(source, hung)
        XCTAssertTrue(hung.wait { !$0.isEmpty })
        kill(second.pid, SIGSTOP)
        second.end()
        XCTAssertTrue(hung.wait(seconds: 8, until: Told.ended))
        XCTAssertEqual(hung.all.last, .failed("the helper ended by signal 9"))
        XCTAssertFalse(isThere(second.pid))
    }

    func test_whatItCantConvertItSays() throws {
        let junk = folder.appendingPathComponent("junk.mov")
        try Data("not a movie".utf8).write(to: junk)
        let told = Told()
        _ = try start(junk, told)
        XCTAssertTrue(told.wait(until: Told.ended))
        guard case .failed(let why)? = told.all.last else { return XCTFail("\(told.all)") }
        XCTAssertFalse(why.isEmpty)
        XCTAssertNil(ConvertProcess(executable: folder.appendingPathComponent("nothing")).start(junk, to: destination) { _ in })
    }

    /// The whole of it, nothing a fake: a phone's clip dropped on the engine, converted by its helper while it runs, indexed, with
    /// its poster upright; and the same clip again, which is there.
    func test_anImportThroughTheRealHelper() throws {
        let media = try MediaFixture(program: Self.program)
        let staged = media.staging.appendingPathComponent("Baptism.mov")
        let clip = ConvertClip(times: ConvertClip.phone(45)) { $0.color = .hlg; $0.turn = 90; $0.sound = .init(seconds: 1, format: kAudioFormatMPEG4AAC) }
        let kept = folder.appendingPathComponent("kept.mov")
        try clip.write(to: kept)
        try FileManager.default.copyItem(at: kept, to: staged)
        XCTAssertNil(media.importPath(staged))
        let end = Date().addingTimeInterval(30)
        while media.outcomes.isEmpty, Date() < end {
            media.settle()
            Thread.sleep(forTimeInterval: 0.02)
        }
        let done = try XCTUnwrap(media.outcomes.last)
        XCTAssertEqual(done["outcome"], .string("imported"))
        XCTAssertNil(done["note"])
        XCTAssertEqual(done["for"], .array([.string("hdr"), .string("rotated")]))
        let entry = try XCTUnwrap(done["id"]?.stringValue.flatMap { media.control.library.mediaIndex.entry($0) })
        XCTAssertEqual([entry.width, entry.height], [540, 960])
        XCTAssertEqual(entry.codec, "hvc1")
        XCTAssertTrue(entry.hasAudio)
        XCTAssertGreaterThan(entry.optimized?.silenceMs ?? 0, 300)
        let file = media.url(.mediaRoot, entry.path)
        XCTAssertEqual(try ReadClip(file).frames.map(\.number), Array(0..<45))
        XCTAssertEqual(MediaHashing.identity(of: file), entry.id)
        let poster = try XCTUnwrap(entry.poster)
        let size = try XCTUnwrap(MediaFixture.size(of: media.url(.mediaRoot, poster)))
        XCTAssertEqual([size.width, size.height], [540, 960])
        let facts = try XCTUnwrap(media.control.mediaCache.facts(of: entry.id))
        XCTAssertEqual(facts.needs(of: entry), [])
        XCTAssertEqual(Double(facts.soundEndMs ?? 0), Double(facts.pictureEndMs ?? -1), accuracy: 2)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: media.staging.path), [])
        // The original again: it is there.
        try FileManager.default.copyItem(at: kept, to: staged)
        media.importPath(staged)
        XCTAssertEqual(media.outcomes.last?["outcome"], .string("known"))
        XCTAssertEqual(media.outcomes.last?["id"], .string(entry.id))
    }

    func test_itsLinesReadBack() throws {
        for line in [ConvertCommand.Line.progress(0.25), .done(ConversionResult(frames: 9, silenceMs: 40)), .failed("reading it: no")] {
            XCTAssertEqual(try JSONDecoder().decode(ConvertCommand.Line.self, from: JSONEncoder().encode(line)), line)
        }
    }
}
