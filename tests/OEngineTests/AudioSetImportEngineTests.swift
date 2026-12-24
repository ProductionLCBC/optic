import Foundation
import OCore
import OFormats
import XCTest
@testable import OEngine

/// Spec 13 §9, Making one, From a folder — "One Set sends `media import "PATH"
/// set`. The songs come in as any import does; then the set is made with the
/// folder's name and the songs in the order the Finder lists them, looping. A
/// file that is refused is left out. The set's own `done` event names its id.
/// Any other folder comes in as files. The command takes a mixed folder too".
/// On a temporary copy of the fixture.
final class AudioSetImportEngineTests: XCTestCase {
    private func stage(_ media: MediaFixture, _ files: [String: String], folder: String = "Walk-in") throws -> URL {
        for (name, bytes) in files { try media.stage(folder + "/" + name, bytes) }
        return media.staging.appendingPathComponent(folder)
    }

    private func sets(_ media: MediaFixture) -> [MediaEntry] {
        (media.control.library.mediaIndex.entries + media.control.machine.mediaLocal.entries).filter { $0.kind == .audioSet }
    }

    private func outcome(_ media: MediaFixture, _ file: String) -> [String: JSONValue]? { media.outcomes.last { $0["file"] == .string(file) } }

    @discardableResult
    private func importSet(_ media: MediaFixture, _ folder: URL) -> Rejection? { media.run("media import \"\(folder.path)\" set") }

    func test_aFolderOfSongsBecomesASetInTheFindersOrder() throws {
        let media = try MediaFixture()
        let folder = try stage(media, ["Song 10.mp3": "ten", "Song 2.mp3": "two", "song 1.wav": "one", "notes.txt": "not a song"])
        XCTAssertNil(importSet(media, folder))
        let set = try XCTUnwrap(sets(media).first)
        XCTAssertEqual(set.name, "Walk-in")
        XCTAssertEqual(set.tracks, ["one", "two", "ten"].map(MediaFixture.id))
        XCTAssertEqual(set.defaults, MediaDefaults(loop: true))
        XCTAssertEqual(set.crossfadeMs, 4000)
        XCTAssertEqual(set.folder, "imports/Walk-in")
        XCTAssertNotNil(set.addedAt)
        XCTAssertTrue(media.exists(.mediaRoot, "imports/Walk-in/Song 2.mp3"))
        XCTAssertEqual(outcome(media, "Walk-in/notes.txt")?["outcome"], .string("refused"))
        let done = try XCTUnwrap(outcome(media, "Walk-in"))
        XCTAssertEqual(done["outcome"], .string("imported"))
        XCTAssertEqual(done["id"], .string(set.id))
        XCTAssertEqual(done["job"], outcome(media, "Walk-in/Song 2.mp3")?["job"])
        XCTAssertEqual(media.outcomes.last?["file"], .string("Walk-in"), "after its songs")
        XCTAssertEqual(media.writtenIndex()?.entry(set.id)?.tracks, set.tracks)
        XCTAssertFalse(media.control.missing.contains(set.id))
        XCTAssertEqual(media.control.publishedMedia.jobs, [])
        // It isn't an edit: nothing to undo.
        XCTAssertEqual(media.control.history.undo.count, 0)
        // The same folder again finds it.
        XCTAssertNil(importSet(media, try stage(media, ["Song 10.mp3": "ten", "Song 2.mp3": "two", "song 1.wav": "one"])))
        XCTAssertEqual(outcome(media, "Walk-in")?["outcome"], .string("known"))
        XCTAssertEqual(outcome(media, "Walk-in")?["id"], .string(set.id))
        XCTAssertEqual(sets(media).count, 1)
    }

    /// "the set is made from its songs, and its other files come in as files": one that waits to be converted holds nothing up.
    func test_aMixedFolder() throws {
        let media = try MediaFixture()
        media.converter.behavior = .hold
        XCTAssertNil(importSet(media, try stage(media, ["a.mp3": "a", "clip.mov": "HDR clip", "still.png": "png", "z.wav": "z"])))
        XCTAssertEqual(sets(media).first?.tracks, ["a", "z"].map(MediaFixture.id))
        XCTAssertNil(outcome(media, "Walk-in/clip.mov"), "still converting")
        media.converter.runs[0].finish()
        media.settle()
        XCTAssertEqual(outcome(media, "Walk-in/clip.mov")?["outcome"], .string("imported"))
        XCTAssertEqual(sets(media).count, 1)
    }

    /// Songs the library has already, and a folder that lies in the library.
    func test_songsThatAreThere() throws {
        let media = try MediaFixture()
        media.importPath(try media.stage("Loose.mp3", "loose"))
        XCTAssertNil(importSet(media, try stage(media, ["b.mp3": "b", "a copy.mp3": "loose"])))
        XCTAssertEqual(sets(media).first?.tracks, ["loose", "b"].map(MediaFixture.id))
        try media.write(.mediaRoot, "songs/After/1.mp3", "after one")
        try media.write(.mediaRoot, "songs/After/2.mp3", "after two")
        XCTAssertNil(importSet(media, media.url(.mediaRoot, "songs/After")))
        let after = try XCTUnwrap(sets(media).first { $0.name == "After" })
        XCTAssertEqual(after.tracks, ["after one", "after two"].map(MediaFixture.id))
        XCTAssertEqual(after.folder, "songs/After")
    }

    /// A file in the library that doesn't open is left out in time: it may be one still being written, which the walk leaves.
    func test_aFileInTheLibraryThatNeverOpens() throws {
        let media = try MediaFixture()
        try media.write(.mediaRoot, "songs/Mixed/1.mp3", "one")
        try media.write(.mediaRoot, "songs/Mixed/2.mp3", "NOT YET")
        XCTAssertNil(importSet(media, media.url(.mediaRoot, "songs/Mixed")))
        XCTAssertEqual(sets(media).count, 0, "it waits a while for it")
        media.engine.tick(count: 60 * 11)
        media.settle()
        XCTAssertEqual(sets(media).first?.tracks, [MediaFixture.id("one")])
        XCTAssertEqual(outcome(media, "Mixed")?["outcome"], .string("imported"))
        XCTAssertEqual(media.control.setImports.count, 0)
    }

    /// "into the machine index when any of its songs is only on this machine", as every import of a read-only one's is.
    func test_onAReadOnlyMachine() throws {
        let media = try MediaFixture(writable: false)
        XCTAssertNil(importSet(media, try stage(media, ["a.mp3": "a", "b.mp3": "b"])))
        XCTAssertEqual(media.control.machine.mediaLocal.entries.filter { $0.kind == .audioSet }.count, 1)
        XCTAssertEqual(media.control.library.mediaIndex.entries.filter { $0.kind == .audioSet }.count, 0)
    }

    /// "`badValue` for a file", and nothing made of a folder with no songs.
    func test_whatMakesNoSet() throws {
        let media = try MediaFixture()
        XCTAssertEqual(media.run("media import \"\(try media.stage("a.mp3", "a").path)\" set")?.reason, .badValue)
        XCTAssertNil(importSet(media, try stage(media, ["still.png": "png"], folder: "Stills")))
        XCTAssertEqual(outcome(media, "Stills")?["reason"], .string("unsupported"))
        XCTAssertEqual(outcome(media, "Stills/still.png")?["outcome"], .string("imported"))
        try FileManager.default.createDirectory(at: media.staging.appendingPathComponent("Empty"), withIntermediateDirectories: true)
        XCTAssertNil(importSet(media, media.staging.appendingPathComponent("Empty")))
        XCTAssertEqual(outcome(media, "Empty")?["outcome"], .string("refused"))
        XCTAssertEqual(sets(media).count, 0)
    }
}
