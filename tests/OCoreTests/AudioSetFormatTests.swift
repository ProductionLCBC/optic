import Foundation
import XCTest
@testable import OCore

/// Spec 13 §9, What a set is — "An item of the media index with no file of
/// its own: a name, a list of songs in order, and one crossfade." Its id, its
/// entry and the example's round trip (Spec 13 §12, The format), its presence
/// (Spec 8 §2), and what the walk, the launch and the queries make of an entry
/// with no file.
final class AudioSetFormatTests: XCTestCase {
    typealias F = FixtureLibrary
    typealias S = AudioSetSample

    // MARK: - The id (Spec 1 §4)

    func test_aSetIsNamedByItsUuid() throws {
        let uuid = try XCTUnwrap(UUID(uuidString: "5C1E0000-0000-4000-8000-000000000001"))
        XCTAssertEqual(MediaID.set(uuid), "set:5c1e0000-0000-4000-8000-000000000001")
        XCTAssertTrue(MediaID.isValid(S.walkIn))
        XCTAssertTrue(MediaID.isSet(S.walkIn))
        XCTAssertFalse(MediaID.isSet(F.dawn))
        XCTAssertFalse(MediaID.isValid("set:5C1E0000-0000-4000-8000-000000000001"), "lowercase only")
        XCTAssertFalse(MediaID.isValid("set:walk-in"))
    }

    // MARK: - The entry (Spec 1 §7)

    static let example = """
    { "schema": 1, "app": "0.1.0", "kind": "mediaIndex", "replaced": {}, "entries": [
      { "id": "\(AudioSetSample.walkIn)", "kind": "audioSet", "name": "Walk-in", "folder": "imports/Walk-in",
        "tracks": ["\(AudioSetSample.songs[0])", "\(AudioSetSample.songs[1])", "\(AudioSetSample.songs[2])"], "crossfadeMs": 4000,
        "defaults": { "trimInMs": null, "trimOutMs": null, "loop": true, "gain": null, "grade": null, "syncOffsetMs": null, "defaultChannel": null },
        "path": "", "size": 0, "modified": null, "durationMs": null, "fps": null, "width": null, "height": null, "hasAudio": true,
        "hasAlpha": false, "codec": null, "poster": null, "addedAt": "2026-12-23T12:00:00Z" } ] }
    """

    func test_theSpecsExampleRoundTrips() throws {
        let data = Data(Self.example.utf8)
        let loaded = try Loader.document(path: "media-index.json", data: data)
        guard case .mediaIndex(let index) = loaded.body else { return XCTFail("the media index") }
        let set = try XCTUnwrap(index.entry(S.walkIn))
        XCTAssertEqual(set.name, "Walk-in")
        XCTAssertEqual(set.tracks, Array(S.songs.prefix(3)))
        XCTAssertEqual(set.crossfadeMs, 4000)
        XCTAssertTrue(set.defaults.loop)
        XCTAssertNil(set.durationMs, "null on disk")
        XCTAssertEqual(try JSONValue.parse(Writer.data(for: loaded)), try JSONValue.parse(data))
        for kind in [DocumentKind.mediaIndex, .mediaLocal] {
            let schema = try JSONValue.parse(try XCTUnwrap(FileManager.default.contents(atPath: F.schemasRoot.appendingPathComponent("\(kind.fileStem).schema.json").path)))
            var tree = try JSONValue.parse(data).setting("kind", to: .string(kind.rawValue))
            if kind == .mediaLocal { tree = tree.setting("overrides", to: .object([:])) }
            XCTAssertEqual(MiniSchema.validate(tree, against: schema), [], kind.rawValue)
        }
        XCTAssertNil(try JSONCoding.encode(MediaWalkTests.entry(F.dawn, "a.mov"))["name"], "written only on a set")
    }

    // MARK: - Present or missing (Spec 8 §2)

    /// "A set is present while any of its songs is."
    func test_aSetIsPresentWhileAnyOfItsSongsIs() throws {
        let (library, machine) = S.roots()
        func presence(_ gone: Set<Int>, _ library: Library? = nil) -> MediaPresence {
            let library = library ?? S.roots().library
            let paths = Set(gone.map { S.path($0) })
            return MediaResolver.presence(MediaResolver.resolve(S.walkIn, library: library, machine: machine), library: library, machine: machine,
                                          state: { paths.contains($0.path) ? .absent : .unhashed })
        }
        XCTAssertEqual(presence([]), .ok)
        XCTAssertEqual(presence([0, 1]), .ok, "one song is enough")
        XCTAssertEqual(presence([0, 1, 2]), .missing)
        // A deleted song doesn't play; a song a replace turned into something that isn't sound doesn't either.
        var changed = library
        changed.mediaIndex.entries[changed.mediaIndex.position(of: S.songs[2])!].deletedAt = "2026-12-23T12:00:00Z"
        XCTAssertEqual(presence([0, 1], changed), .missing)
        changed = library
        changed.mediaIndex.replaced[S.songs[2]] = F.dawn
        XCTAssertEqual(presence([0, 1], changed), .missing, "dawn is a video")
        changed.mediaIndex.replaced[S.songs[2]] = S.songs[3]
        XCTAssertEqual(presence([0, 1], changed), .ok, "through the map, to a song that is there")
        // The set itself deleted.
        changed = library
        changed.mediaIndex.entries[changed.mediaIndex.position(of: S.walkIn)!].deletedAt = "2026-12-23T12:00:00Z"
        XCTAssertEqual(presence([], changed), .deleted)
        // The set the projection and the queries read.
        XCTAssertFalse(MediaResolver.missingIds(library: library, machine: machine, state: { _ in .unhashed }).contains(S.walkIn))
        XCTAssertTrue(MediaResolver.missingIds(library: library, machine: machine, state: { _ in .absent }).contains(S.walkIn))
    }

    /// A list that names itself, or a set, by a hand edit: no song, and no endless chain.
    func test_aSetThatNamesASetHasNoSongThere() {
        var (library, machine) = S.roots()
        library.mediaIndex.entries[library.mediaIndex.position(of: S.walkIn)!].tracks = [S.walkIn]
        machine.settings.libraryMode = .writable
        XCTAssertTrue(MediaResolver.missingIds(library: library, machine: machine, state: { _ in .unhashed }).contains(S.walkIn))
    }

    // MARK: - The walk and the launch

    /// Spec 8 §4 — "The walk never prunes a set", and finds no file for it.
    func test_theWalkAndTheLaunchLeaveASetAlone() {
        let (library, machine) = S.roots()
        var world = MediaWalkTests.World(library: library.mediaIndex, machine: machine.mediaLocal)
        let result = world.walk([:])
        XCTAssertEqual(result.changes, [])
        XCTAssertEqual(world.library.entry(S.walkIn), library.mediaIndex.entry(S.walkIn))
        XCTAssertFalse(MediaLaunch.locations(library: library.mediaIndex, machine: machine.mediaLocal).values.contains { $0.contains { $0.id == S.walkIn } })
        // Even one a hand edit put in a map.
        var index = library.mediaIndex
        index.replaced[S.walkIn] = S.songs[0]
        let pruned = MediaLaunch.prune(library: index, machine: machine.mediaLocal, libraryWritable: true, state: { _ in .absent }, named: [])
        XCTAssertNotNil(pruned.library.entry(S.walkIn))
    }

    /// Spec 8 §4 — only what "nothing on this machine names" is pruned: a set names its songs.
    func test_aSetsSongsAreNamed() {
        let (library, machine) = S.roots()
        let named = MediaReferences.named(library: library, machine: machine)
        XCTAssertTrue(Set(S.songs.prefix(3)).isSubset(of: named))
        XCTAssertFalse(named.contains(S.songs[3]))
        var local = machine
        local.mediaLocal.add(S.set(S.evening, "Evening", [S.songs[3]]))
        XCTAssertTrue(MediaReferences.named(library: library, machine: local).contains(S.songs[3]), "a set of the machine's own too")
    }

    /// Spec 1 §8 — a reference that is broken is flagged and nothing stops loading.
    func test_theReportNamesASongNoIndexHolds() throws {
        var (library, machine) = S.roots()
        let ghost = "sha256:" + String(repeating: "cd", count: 32)
        library.mediaIndex.entries[library.mediaIndex.position(of: S.walkIn)!].tracks?.append(ghost)
        library.mediaIndex.entries[library.mediaIndex.position(of: S.songs[0])!].deletedAt = "2026-12-23T12:00:00Z"
        let issues = Validator.validate(library: library, machine: machine).issues
        XCTAssertTrue(issues.contains { $0.code == .unknownMedia && $0.subject.contains("Walk-in") && $0.message.contains(ghost) }, "\(issues)")
        XCTAssertTrue(issues.contains { $0.code == .deletedMedia && $0.subject == S.songs[0] })
    }
}

/// Four songs and a set of three of them, in the fixture's library, on a
/// writable machine: what the tests of sets work on. The songs' lengths are
/// 200, 120, 90 and 60 seconds.
enum AudioSetSample {
    typealias F = FixtureLibrary

    static let walkIn = "set:5c1e0000-0000-4000-8000-000000000001"
    static let evening = "set:5c1e0000-0000-4000-8000-000000000002"
    static let songs = ["1b7e", "44d0", "c902", "e5e5"].map { "sha256:" + String(repeating: $0, count: 16) }
    static let names = ["Morning", "Tide", "Ocean", "Harbor"]
    static let lengths = [200_000, 120_000, 90_000, 60_000]

    static func path(_ n: Int) -> String { "imports/Walk-in/\(names[n]).m4a" }

    static func song(_ n: Int, defaults: MediaDefaults = MediaDefaults()) -> MediaEntry {
        MediaEntry(id: songs[n], path: path(n), kind: .audio, size: 1000, durationMs: lengths[n], hasAudio: true, codec: "aac ", defaults: defaults,
                   addedAt: "2026-12-20T09:00:00Z")
    }

    static func set(_ id: String, _ name: String, _ tracks: [String], crossfadeMs: Int = 4000,
                    defaults: MediaDefaults = MediaDefaults(loop: true)) -> MediaEntry {
        MediaEntry(id: id, path: "", kind: .audioSet, size: 0, hasAudio: true, defaults: defaults, addedAt: "2026-12-20T09:00:00Z",
                   folder: "imports/Walk-in", name: name, tracks: tracks, crossfadeMs: crossfadeMs)
    }

    static func roots(writable: Bool = true) -> (library: Library, machine: Machine) {
        var (library, machine, _) = F.load()
        machine.settings.libraryMode = writable ? .writable : .readOnlyMasters
        for n in songs.indices { library.mediaIndex.add(song(n)) }
        library.mediaIndex.add(set(walkIn, "Walk-in", Array(songs.prefix(3))))
        return (library, machine)
    }

    /// The fixture as the edit tests run it, with the songs and the set in it.
    static func edits(writable: Bool = true) -> Edits {
        var edits = Edits(writable: writable)
        let (library, machine) = roots(writable: writable)
        edits.library = library
        edits.machine = machine
        edits.context.timestamp = "2026-12-23T15:00:00Z"
        return edits
    }
}
