import XCTest
@testable import OCore

/// Spec 13 §9, From a folder — the set a folder's songs make: which files count, which index it goes in, and the same folder
/// again.
final class MediaImportSetTests: XCTestCase {
    private func id(_ n: Int) -> String { "sha256:" + String(repeating: String(n, radix: 16), count: 64) }
    private func entry(_ n: Int, _ kind: MediaKind) -> MediaEntry { MediaEntry(id: id(n), path: "f\(n)", kind: kind, size: 1) }
    private let set = "set:5c1e0000-0000-4000-8000-000000000001"

    func test_itsSongsAreTheFilesThatAreSound() {
        var library = MediaIndex(entries: [entry(1, .audio), entry(2, .video), entry(3, .audio)]), machine = MediaLocalIndex()
        let (outcome, changes) = MediaImport.makeSet(name: " Walk-in ", folder: "imports/Walk-in", files: [id(3), nil, id(2), id(1), id(3)], library: &library,
                                                     machine: &machine, libraryWritable: true, id: set, now: "2026-12-24T10:00:00Z")
        XCTAssertEqual(outcome, .imported(set))
        XCTAssertEqual(changes, [.madeSet(id: set, tier: .library, songs: 3)])
        XCTAssertEqual(changes[0].id, set)
        XCTAssertEqual(changes[0].libraryChanges, [LibraryChange(object: "media", address: ["media": .string(set)])])
        XCTAssertNil(changes[0].remapped)
        XCTAssertEqual(changes[0].record, ["op": .string("madeSet"), "id": .string(set), "index": .string("library"), "songs": .number(3)])
        let made = library.entry(set)
        XCTAssertEqual(made?.name, "Walk-in")
        XCTAssertEqual(made?.tracks, [id(3), id(1), id(3)], "the same one twice, where it is there twice")
        // Again: the same set, unless it was deleted or renamed since.
        XCTAssertEqual(MediaImport.makeSet(name: "Walk-in", folder: "x", files: [id(3), id(1), id(3)], library: &library, machine: &machine,
                                           libraryWritable: true, id: "set:other", now: "").0, .known(set))
        library.entries[library.position(of: set) ?? 0].deletedAt = "2026-12-24T11:00:00Z"
        XCTAssertEqual(MediaImport.makeSet(name: "Walk-in", folder: "x", files: [id(3), id(1), id(3)], library: &library, machine: &machine,
                                           libraryWritable: true, id: "set:other", now: "").0, .imported("set:other"))
    }

    /// "A new set goes ... into the machine index when any of its songs is only on this machine."
    func test_aSongOnlyHereMakesItAMachinesSet() {
        var library = MediaIndex(entries: [entry(1, .audio)]), machine = MediaLocalIndex(entries: [entry(4, .audio)])
        XCTAssertEqual(MediaImport.makeSet(name: "Here", folder: "", files: [id(1), id(4)], library: &library, machine: &machine, libraryWritable: true, id: set,
                                           now: "").1, [.madeSet(id: set, tier: .machine, songs: 2)])
        XCTAssertNil(library.entry(set))
        XCTAssertNotNil(machine.entry(set))
    }

    func test_noSongsMakeNone() {
        var library = MediaIndex(entries: [entry(2, .video)]), machine = MediaLocalIndex()
        for files in [[], [nil], [id(2)], [id(9)]] as [[String?]] {
            let (outcome, changes) = MediaImport.makeSet(name: "x", folder: "", files: files, library: &library, machine: &machine, libraryWritable: true, id: set, now: "")
            XCTAssertEqual(outcome.word, "refused")
            XCTAssertEqual(changes, [])
        }
        XCTAssertEqual(library.entries.count, 1)
    }
}
