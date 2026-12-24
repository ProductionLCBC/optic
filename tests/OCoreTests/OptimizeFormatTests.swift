import Foundation
import XCTest
@testable import OCore

/// Spec 13 §5 and §12, The format: "Every example here round-trips; the walk
/// reads each video's facts once, and nothing is written in a read-only
/// library." What was done to a converted file is on its entry (Spec 1 §7);
/// what the check read is in the machine's cache (Spec 8 §4); the switch is a
/// machine setting (Spec 1 §3).
final class OptimizeFormatTests: XCTestCase {
    typealias F = FixtureLibrary
    typealias W = MediaWalkTests

    static let converted = W.id("9"), original = W.id("0")
    static let facts = MediaFacts(primaries: .bt2020, transfer: .hlg, turn: 90, bitRate: 39_000_000, soundEndMs: 9_200, pictureEndMs: 10_000,
                                  hardwareDecoder: true)

    /// Spec 13 §5's example of an entry, whole.
    static let example = """
    { "schema": 1, "app": "0.1.0", "kind": "mediaIndex", "entries": [
      { "id": "\(converted)", "path": "imports/Baptism.mov", "kind": "video", "size": 5120, "modified": "2026-12-23T12:00:00Z",
        "durationMs": 10000, "fps": { "num": 30, "den": 1 }, "width": 1080, "height": 1920, "hasAudio": true, "hasAlpha": false,
        "codec": "hvc1", "poster": null, "addedAt": "2026-12-23T12:00:00Z", "folder": "imports",
        "defaults": { "trimInMs": null, "trimOutMs": null, "loop": false, "gain": null, "grade": null, "syncOffsetMs": null, "defaultChannel": null },
        "optimized": { "by": 1, "for": ["hdr", "rotated"], "from": "\(original)", "silenceMs": 800 } } ],
      "replaced": { "\(original)": "\(converted)" } }
    """

    func schema(_ kind: DocumentKind) throws -> JSONValue {
        try JSONValue.parse(try XCTUnwrap(FileManager.default.contents(atPath: F.schemasRoot.appendingPathComponent("\(kind.fileStem).schema.json").path)))
    }

    // MARK: - The entry

    func test_aConvertedEntrySaysWhatWasDoneAndRoundTrips() throws {
        let data = Data(Self.example.utf8)
        let loaded = try Loader.document(path: "media-index.json", data: data)
        guard case .mediaIndex(let index) = loaded.body else { return XCTFail("the media index") }
        let entry = try XCTUnwrap(index.entry(Self.converted))
        XCTAssertEqual(entry.optimized, MediaOptimized(from: Self.original, reasons: ["hdr", "rotated"], silenceMs: 800))
        XCTAssertEqual(entry.optimized?.by, MediaOptimized.currentConversion, "Area 33 writes 1")
        XCTAssertEqual(try JSONValue.parse(Writer.data(for: loaded)), try JSONValue.parse(data), "written back as it was")
        XCTAssertEqual(MiniSchema.validate(try JSONValue.parse(data), against: try schema(.mediaIndex)), [])
    }

    /// "`for` ... is empty when a file was converted by hand with none. `silenceMs` ... left out when none was."
    func test_noReasonAndNoSilence() throws {
        let plain = MediaOptimized(from: Self.original, reasons: [])
        XCTAssertEqual(JSONCanonical.line(try JSONCoding.encode(plain)), "{ \"by\": 1, \"for\": [], \"from\": \"\(Self.original)\" }")
        // What a later version adds is kept, a reason this one doesn't know among it.
        let later = try JSONCoding.decode(MediaOptimized.self, from: .object([
            "by": .number(2), "for": .array([.string("hdr"), .string("grain")]), "from": .string(Self.original), "encoder": .string("av1"),
        ]))
        XCTAssertEqual(later.reasons, ["hdr", "grain"])
        XCTAssertEqual(try JSONCoding.encode(later)["encoder"], .string("av1"))
        XCTAssertEqual(try JSONCoding.encode(later)["for"], .array([.string("hdr"), .string("grain")]))
    }

    /// "The key is written only on a converted file, so no schema number changes (Spec 1 §8)."
    func test_anEntryThatWasntConvertedHasNoSuchKey() throws {
        XCTAssertNil(try JSONCoding.encode(W.entry(Self.converted, "a.mov"))["optimized"])
        let (library, _, _) = F.load()
        XCTAssertTrue(library.mediaIndex.entries.allSatisfy { $0.optimized == nil })
    }

    // MARK: - The cache

    static func record(_ path: String, _ id: String, facts: MediaFacts? = nil, folder: MediaFolder = .mediaRoot) -> MediaCacheRecord {
        MediaCacheRecord(location: W.loc(path, folder), size: 100, modified: "2026-11-11T09:00:00.000000000Z", hash: id, facts: facts)
    }

    func test_theFactsAreInTheCachesRecordAndRoundTrip() throws {
        let cache = MediaCache(records: [Self.record("a.mov", Self.converted, facts: Self.facts), Self.record("b.png", Self.original)])
        let data = Writer.data(for: .mediaCache(cache))
        let loaded = try Loader.document(path: "media-cache.json", data: data)
        XCTAssertEqual(loaded.body, .mediaCache(cache))
        XCTAssertEqual(Writer.data(for: loaded), data)
        XCTAssertEqual(MiniSchema.validate(try JSONValue.parse(data), against: try schema(.mediaCache)), [])
        XCTAssertNil(try JSONCoding.encode(Self.record("b.png", Self.original))["facts"], "written only where the check read them")
        XCTAssertEqual(cache.facts(of: Self.converted), Self.facts, "by the file's id")
        XCTAssertNil(cache.facts(of: Self.original))
    }

    // MARK: - The walk

    /// "The walk reads it, once, for the videos already there": a record's facts are carried to the next walk's, through
    /// a move too, and go only when the file at the path is another.
    func test_theWalkKeepsWhatTheCheckReadOfAFile() {
        let id = Self.converted
        var world = W.World(library: MediaIndex(entries: [W.entry(id, "a.mov")]))
        func found(_ path: String, _ id: String, _ facts: MediaFacts? = nil) -> [MediaLocation: MediaFound] {
            [W.loc(path): .file(MediaFoundFile(id: id, size: 100, modified: "m", read: nil, facts: facts))]
        }
        world.walk(found("a.mov", id))
        XCTAssertNil(world.cache.record(at: W.loc("a.mov"))?.facts, "not read yet")
        world.walk(found("a.mov", id, Self.facts))
        XCTAssertEqual(world.cache.record(at: W.loc("a.mov"))?.facts, Self.facts, "read once")
        world.walk(found("a.mov", id))
        XCTAssertEqual(world.cache.record(at: W.loc("a.mov"))?.facts, Self.facts, "and kept by the next walk")
        world.walk(found("b/a.mov", id))
        XCTAssertEqual(world.cache.record(at: W.loc("b/a.mov"))?.facts, Self.facts, "a move keeps them: the bytes are the same")
        world.walk([W.loc("b/a.mov"): W.file(W.id("c"))])
        XCTAssertNil(world.cache.record(at: W.loc("b/a.mov"))?.facts, "another file's bytes need their own")
    }

    /// A file the walk opens for its metadata brings its facts with it.
    func test_aNewFilesFactsComeWithItsMetadata() {
        var world = W.World()
        var video = W.video
        video.facts = Self.facts
        world.walk([W.loc("a.mov"): W.file(Self.converted, read: .media(video))])
        XCTAssertEqual(world.cache.record(at: W.loc("a.mov"))?.facts, Self.facts)
        XCTAssertNotNil(world.library.entry(Self.converted))
    }

    /// Spec 13 §2 — "a file the walk finds ... [is] indexed as [it is] (Spec 8 §3, §4)": a video only a conversion could
    /// bring in is a kind v1 doesn't take, and is skipped and reported.
    func test_theWalkConvertsNothing() {
        var world = W.World()
        var av1 = W.video
        av1.codec = "av01"
        let result = world.walk([W.loc("a.mov"): W.file(Self.converted, read: .convertible(av1, format: "AV1 video"))])
        XCTAssertNil(world.library.entry(Self.converted))
        XCTAssertEqual(result.changes, [])
        XCTAssertEqual(result.notes, [.unsupported(location: W.loc("a.mov"), format: "AV1 video")])
    }

    /// Spec 13 §5 — "kept ... on every Mac, and never in the library".
    func test_onAReadOnlyMachineOnlyTheCacheHoldsThem() {
        var world = W.World(library: MediaIndex(entries: [W.entry(Self.converted, "a.mov")]), writable: false)
        let before = world.library
        world.walk([W.loc("a.mov"): .file(MediaFoundFile(id: Self.converted, size: 100, modified: "m", read: nil, facts: Self.facts))])
        XCTAssertEqual(world.library, before)
        XCTAssertEqual(world.cache.facts(of: Self.converted), Self.facts)
    }

    // MARK: - The media query (Spec 13 §8)

    /// "The `media` query gains, for each video, `needs` ... and `soundEndMs` and `pictureEndMs`."
    func test_theCatalogSaysWhatEachVideoNeedsHere() throws {
        let video = W.entry(Self.converted, "a.mov")
        var still = W.entry(Self.original, "b.png")
        still.kind = .image
        let unread = W.entry(W.id("c"), "c.mov")
        var library = F.load().library
        library.mediaIndex = MediaIndex(entries: [video, still, unread])
        let entries = MediaCatalog.entries(library: library, machine: Machine(), files: { _ in .unhashed }, tile: { _ in nil },
                                           facts: { $0.id == Self.converted ? Self.facts : nil }).compactMap(\.objectValue)
        func item(_ id: String) throws -> [String: JSONValue] { try XCTUnwrap(entries.first { $0["id"] == .string(id) }) }
        XCTAssertEqual(try item(Self.converted)["needs"], .array([.string("hdr"), .string("rotated")]))
        XCTAssertEqual(try item(Self.converted)["soundEndMs"], .number(9_200))
        XCTAssertEqual(try item(Self.converted)["pictureEndMs"], .number(10_000))
        XCTAssertEqual(try item(W.id("c"))["needs"], .null, "a video the walk hasn't read yet")
        XCTAssertEqual(try item(W.id("c"))["soundEndMs"], .null)
        for key in ["needs", "soundEndMs", "pictureEndMs"] { XCTAssertNil(try item(Self.original)[key], "a still has no \(key)") }
    }

    // MARK: - The switch (Spec 1 §3, Spec 13 §2)

    /// "`optimizeOnImport`, a machine setting, true at first."
    func test_theSwitchIsOnWhereAMachineDoesntSay() throws {
        let (_, machine, _) = F.load()
        XCTAssertNil(machine.settings.optimizeOnImport, "a machine root from before it")
        XCTAssertTrue(machine.settings.optimizesOnImport)
        XCTAssertNil(try JSONCoding.encode(machine.settings)["optimizeOnImport"], "and it is written back without it")
        var off = machine.settings
        off.optimizeOnImport = false
        XCTAssertFalse(off.optimizesOnImport)
        let tree = try JSONCoding.encode(off)
        XCTAssertEqual(tree["optimizeOnImport"], .bool(false))
        XCTAssertEqual(try JSONCoding.decode(MachineSettings.self, from: tree), off)
        var changed = machine
        changed.settings = off
        let data = Writer.data(for: .machine(changed.settings))
        XCTAssertEqual(MiniSchema.validate(try JSONValue.parse(data), against: try schema(.machine)), [])
    }

    /// Spec 13 §8 — "It sends `edit machine optimizeOnImport true` or `false`."
    func test_theSwitchIsAnEditOfTheMachine() throws {
        var edits = Edits(writable: false)
        let outcome = try XCTUnwrap(edits.apply("edit machine optimizeOnImport false").first)
        XCTAssertFalse(edits.machine.settings.optimizesOnImport)
        XCTAssertEqual(outcome.changes.first?.paths, ["optimizeOnImport"])
        edits.apply("edit machine optimizeOnImport true")
        XCTAssertTrue(edits.machine.settings.optimizesOnImport)
        XCTAssertEqual(edits.refuse("edit machine optimizeOnImport 1")?.reason, .badValue)
        assertRoundTrip(["edit machine optimizeOnImport false"])
    }
}
