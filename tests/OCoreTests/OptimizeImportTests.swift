import Foundation
import XCTest
@testable import OCore

/// Spec 13 §5 — importing a file that needs converting, as far as rules
/// decide it: what a file's id leads to, whether it is converted, and how the
/// new file joins the index. Spec 13 §12, The import: "the same original
/// again, during and after ... the original again after the converted item was
/// deleted, or its file removed; ... a name taken; a read-only machine ...
/// After each, the library's files and entries are exactly those meant."
final class OptimizeImportTests: XCTestCase {
    typealias W = MediaWalkTests
    typealias F = FixtureLibrary

    /// The original a person dropped, the file it was converted to, and the one a second conversion makes.
    let o = W.id("0"), n = W.id("9"), n2 = W.id("8"), other = W.id("7")

    static func made(_ from: String) -> MediaOptimized { MediaOptimized(from: from, reasons: ["hdr"]) }

    static func converted(_ id: String, from: String, _ path: String = "imports/Baptism.mov", defaults: MediaDefaults = MediaDefaults(),
                          deletedAt: String? = nil) -> MediaEntry {
        var entry = W.entry(id, path, defaults: defaults, deletedAt: deletedAt)
        entry.optimized = made(from)
        return entry
    }

    /// A library that holds the converted item, its original's id mapped to it.
    func library(deleted: Bool = false, defaults: MediaDefaults = MediaDefaults()) -> MediaIndex {
        MediaIndex(entries: [Self.converted(n, from: o, deleted ? "" : "imports/Baptism.mov", defaults: defaults,
                                            deletedAt: deleted ? "2026-12-23T12:00:00Z" : nil)], replaced: [o: n])
    }

    func decide(_ id: String, _ library: MediaIndex, _ machine: MediaLocalIndex = MediaLocalIndex(), original: Bool = false, writable: Bool = true,
                missing: Set<String> = []) -> MediaImport.Decision {
        MediaImport.decide(id: id, original: original, libraryWritable: writable, library: library, machine: machine,
                           state: W.files(library, machine, missing: missing))
    }

    // MARK: - What the file's id leads to (step 1)

    /// "When the file's id leads to an item that is present, through a `replaced` map or not, the import is `known` and
    /// nothing is converted. So dropping the same original again finds the converted item."
    func test_theSameOriginalAgainFindsTheConvertedItem() {
        XCTAssertEqual(decide(o, library()), .known(n))
        XCTAssertEqual(decide(n, library()), .known(n), "and so does the converted file itself")
        XCTAssertEqual(decide(o, library(), writable: false), .known(n))
    }

    /// "The id leads to a converted item that is deleted or missing. The file comes in again, and the item it makes takes
    /// the old one's place".
    func test_aConvertedItemThatWentIsMadeAgain() {
        XCTAssertEqual(decide(o, library(deleted: true)), .copy(into: .mediaRoot, tier: .library, bringsBack: nil, takesPlaceOf: n))
        XCTAssertEqual(decide(o, library(), missing: [n]), .copy(into: .mediaRoot, tier: .library, bringsBack: nil, takesPlaceOf: n))
        // Into the index that holds the old one, wherever this machine's own imports go.
        let local = MediaLocalIndex(entries: [Self.converted(n, from: o, "", deletedAt: "2026-12-23T12:00:00Z")], replaced: [o: n])
        XCTAssertEqual(decide(o, MediaIndex(), local), .copy(into: .machineMedia, tier: .machine, bringsBack: nil, takesPlaceOf: n))
        // A library item on a machine that doesn't write the library stays central's, as any missing or deleted one does (Spec 8 §3).
        XCTAssertEqual(decide(o, library(deleted: true), writable: false), .refused(.readOnlyLibrary))
        // An ordinary replacement that went is found as it is today.
        XCTAssertEqual(decide(o, MediaIndex(entries: [W.entry(n, "", deletedAt: "2026-12-23T12:00:00Z")], replaced: [o: n])), .known(n))
    }

    /// "The id is itself that of a deleted or missing item. The item comes back as it was, not converted, as today."
    func test_aDeletedItemsOwnFileBringsItBackAsItWas() {
        let deleted = MediaIndex(entries: [W.entry(o, "", deletedAt: "2026-12-23T12:00:00Z")])
        XCTAssertEqual(decide(o, deleted), .copy(into: .mediaRoot, tier: .library, bringsBack: o))
        XCTAssertEqual(decide(n, library(deleted: true)), .copy(into: .mediaRoot, tier: .library, bringsBack: n), "the converted file's own bytes")
    }

    /// Optimize kept the old file; its converted item was then deleted, and the old file is dropped again: the item that is
    /// still there has its cues back, and nothing is copied or converted.
    func test_anOldFileStillInTheLibraryTakesItsPlaceBack() {
        var index = library(deleted: true)
        index.add(W.entry(o, "backgrounds/Baptism.mp4"))
        XCTAssertEqual(decide(o, index), .takesPlace(id: o, of: n))
        XCTAssertEqual(decide(o, index, missing: [o]), .copy(into: .mediaRoot, tier: .library, bringsBack: o, takesPlaceOf: n), "gone too, it comes back")
        XCTAssertEqual(decide(o, index, writable: false), .refused(.readOnlyLibrary))
    }

    /// Optimize's old file was thrown away in the Finder while its converted item plays on; then the original is asked for
    /// (Replace with…, choosing it). Its own file is what counts, not the converted one its id leads to.
    func test_anOriginalWhoseOwnFileWentComesInThoughItsConvertedItemIsThere() {
        var index = library()
        index.add(W.entry(o, "backgrounds/Baptism.mp4"))
        XCTAssertEqual(decide(o, index, original: true, missing: [o]), .copy(into: .mediaRoot, tier: .library, bringsBack: o))
        XCTAssertEqual(decide(o, index, missing: [o]), .known(n), "dropped on the pool it is the converted item, as ever")
        var local = MediaLocalIndex()
        let back = MediaImport.Copied(location: W.loc("imports/Baptism.mp4"), file: MediaFoundFile(id: o, size: 10, modified: "m"), metadata: nil,
                                      tier: .library, bringsBack: o)
        let (outcome, _) = MediaImport.apply(back, library: &index, machine: &local, libraryWritable: true, state: W.files(index, local, missing: [o]), now: W.now)
        XCTAssertEqual(outcome, .imported(o))
        XCTAssertEqual(index.entry(o)?.path, "imports/Baptism.mp4")
        XCTAssertEqual(index.replaced, [o: n], "the replace the app sends next takes it out")
        // What the engine says of the id itself is the converted item's presence, which is why the rules never ask it.
        var world = F.load().library
        world.mediaIndex = library()
        world.mediaIndex.add(W.entry(o, "backgrounds/Baptism.mp4"))
        let files: (MediaLocation) -> MediaFileState = { $0.path == "backgrounds/Baptism.mp4" ? .absent : .unhashed }
        XCTAssertFalse(MediaResolver.missingIds(library: world, machine: Machine(), state: files).contains(o))
        XCTAssertEqual(MediaResolver.ownPresence(of: o, library: world.mediaIndex, machine: nil, state: files), .missing)
    }

    /// The same original imported from where it lies in the media root, as a file dropped from there is.
    func test_anOldFileImportedWhereItLiesTakesItsPlaceBack() throws {
        var index = library(deleted: true), local = MediaLocalIndex()
        index.add(W.entry(o, "backgrounds/Baptism.mp4"))
        let found = W.file(o, read: nil)
        let place = try XCTUnwrap(MediaImport.inPlaceTakes(found, library: index, machine: local, state: { _ in .unhashed }))
        XCTAssertEqual(place.id, o)
        XCTAssertEqual(place.of, n)
        XCTAssertEqual(MediaImport.takePlace(id: place.id, of: place.of, library: &index, machine: &local, libraryWritable: true, state: { _ in .unhashed }).0, .known(o))
        XCTAssertEqual(index.replaced, [n: o])
        // With the converted item there it is that item, and any other file is as it was.
        XCTAssertNil(MediaImport.inPlaceTakes(found, library: library(), machine: local, state: { _ in .unhashed }))
        XCTAssertNil(MediaImport.inPlaceTakes(W.file(other), library: index, machine: local, state: { _ in .unhashed }))
        XCTAssertNil(MediaImport.inPlaceTakes(.pending, library: index, machine: local, state: { _ in .unhashed }))
        XCTAssertNil(MediaImport.inPlaceTakes(nil, library: index, machine: local, state: { _ in .unhashed }))
    }

    /// A campus converted a file for itself, and the library lists the original since: the converted item is the machine's,
    /// so the machine's own map says who takes its place, and nothing of the library's changes.
    func test_anOriginalInTheLibraryTakesThePlaceOfTheMachinesOwnConversion() {
        let gone = MediaLocalIndex(entries: [Self.converted(n, from: o, "", defaults: MediaDefaults(gain: -3), deletedAt: "2026-12-23T12:00:00Z")], replaced: [o: n])
        let central = MediaIndex(entries: [W.entry(o, "backgrounds/Baptism.mp4")])
        XCTAssertEqual(decide(o, central, gone, writable: false), .takesPlace(id: o, of: n))
        var index = central, local = gone
        XCTAssertEqual(MediaImport.takePlace(id: o, of: n, library: &index, machine: &local, libraryWritable: false, state: { _ in .unhashed }).0, .known(o))
        XCTAssertEqual(local.replaced, [n: o])
        XCTAssertEqual(index, central)
        // Its file missing too: a library item, which a read-only campus leaves to central; a writable machine brings it back where it was.
        XCTAssertEqual(decide(o, central, gone, writable: false, missing: [o]), .refused(.readOnlyLibrary))
        XCTAssertEqual(decide(o, central, gone, missing: [o]), .copy(into: .mediaRoot, tier: .library, bringsBack: o, takesPlaceOf: n))
        index = central
        local = gone
        let (outcome, _) = apply(copied(o, "imports/Baptism.mp4", inPlaceOf: n, back: o), &index, &local, missing: [o])
        XCTAssertEqual(outcome, .imported(o))
        XCTAssertEqual(MediaResolver.resolve(n, library: index, machine: local)?.id, o)
        XCTAssertNil(MediaResolver.chain(from: o, library: index, machine: local).loop)
    }

    /// "`media import "PATH" original`, which brings the file in as it is even when a `replaced` map names its id".
    func test_askedForAsItIsAFileComesInWhateverTheMapSays() {
        XCTAssertEqual(decide(o, library(), original: true), .copy(into: .mediaRoot, tier: .library, bringsBack: nil))
        XCTAssertEqual(decide(o, library(), original: true, writable: false), .copy(into: .machineMedia, tier: .machine, bringsBack: nil))
        XCTAssertEqual(decide(o, library(deleted: true), original: true), .copy(into: .mediaRoot, tier: .library, bringsBack: nil, takesPlaceOf: n))
        var both = library()
        both.add(W.entry(o, "imports/Baptism.mp4"))
        XCTAssertEqual(decide(o, both, original: true), .known(o), "already here as it is: that item, not what it maps to")
        XCTAssertEqual(decide(other, library(), original: true), .copy(into: .mediaRoot, tier: .library, bringsBack: nil))
    }

    // MARK: - Whether it is converted (step 2)

    static let hdr: MediaMetadata = {
        var video = W.video
        video.facts = MediaFacts(primaries: .bt2020, transfer: .hlg, turn: 90)
        return video
    }()

    func test_onlyAFileWithAReasonIsConverted() {
        func treat(_ read: MediaRead?, back: Bool = false, original: Bool = false, optimize: Bool = true) -> MediaImport.Treatment {
            MediaImport.treatment(of: read, size: 5000, bringsBack: back, original: original, optimize: optimize)
        }
        var plain = W.video
        plain.facts = MediaFacts(primaries: .bt709)
        XCTAssertEqual(treat(.media(plain)), .copy, "a file that plays right is never converted unless someone asks")
        XCTAssertEqual(treat(.media(W.video)), .copy)
        XCTAssertEqual(treat(.media(Self.hdr)), .convert([.hdr, .rotated]))
        XCTAssertEqual(treat(.media(Self.hdr), original: true), .copy)
        XCTAssertEqual(treat(.media(Self.hdr), optimize: false), .copy, "while the switch is off nothing is converted on import")
        XCTAssertEqual(treat(.media(Self.hdr), back: true), .copy, "an item brought back comes back as it was")
        XCTAssertEqual(treat(nil, back: true), .copy, "and isn't opened for it")
        // One Spec 8 refuses that this Mac can read.
        let av1 = MediaRead.convertible(W.video, format: "AV1 video")
        XCTAssertEqual(treat(av1), .convert([.codec]))
        XCTAssertEqual(treat(av1, original: true), .refuse("AV1 video"), "the engine can't play it as it is")
        XCTAssertEqual(treat(av1, optimize: false), .refuse("AV1 video"), "refused as today")
        XCTAssertEqual(treat(.unsupported("a text file")), .refuse("a text file"))
        XCTAssertEqual(treat(nil), .refuse(nil))
        // Sound and stills never are.
        var still = Self.hdr
        still.kind = .image
        XCTAssertEqual(treat(.media(still)), .copy)
    }

    /// "The new file is ... under the original's name: `Baptism.mp4` becomes `Baptism.mov`, numbered as any import is when
    /// the name is taken" (Spec 13 §4).
    func test_theNewFilesName() {
        XCTAssertEqual(MediaImport.convertedName(of: "Baptism.mp4"), "Baptism.mov")
        XCTAssertEqual(MediaImport.convertedName(of: "Baptism.MOV"), "Baptism.mov")
        XCTAssertEqual(MediaImport.convertedName(of: "Day 1.final.avi"), "Day 1.final.mov")
        XCTAssertEqual(MediaImport.convertedName(of: "Baptism"), "Baptism.mov")
        let taken = MediaImport.destination(name: MediaImport.convertedName(of: "Baptism.mp4"), importFolder: "imports", folder: .mediaRoot,
                                            taken: ["imports/Baptism.mov"])
        XCTAssertEqual(taken?.path, "imports/Baptism 2.mov")
    }

    /// Spec 13 §2 — "A file already in the media root ... [is] indexed as [it is]", so one only a conversion could bring in is refused there.
    func test_aFileAlreadyInAMediaFolderIsntConverted() {
        let at = W.loc("AV1.mp4")
        let found = W.file(o, read: .convertible(W.video, format: "AV1 video"))
        let walk = MediaWalk.plan(.init(library: MediaIndex(), machine: MediaLocalIndex(), libraryWritable: true, found: [at: found], now: W.now))
        XCTAssertEqual(MediaImport.inPlaceOutcome(at: at, found: found, before: (MediaIndex(), MediaLocalIndex()), presentBefore: { _ in false }, walk: walk,
                                                  libraryWritable: true), .refused(.unsupported, "AV1 video"))
    }

    // MARK: - Joining the index (step 5)

    func copied(_ id: String, _ path: String = "imports/Baptism 2.mov", from: String? = nil, inPlaceOf: String? = nil, back: String? = nil,
                tier: MediaTier = .library) -> MediaImport.Copied {
        MediaImport.Copied(location: W.loc(path, tier == .library ? .mediaRoot : .machineMedia), file: MediaFoundFile(id: id, size: 10, modified: "m"),
                           metadata: W.video, tier: tier, bringsBack: back, poster: MediaPosters.posterPath(id: id, inMs: 0),
                           optimized: from.map(Self.made), takesPlaceOf: inPlaceOf)
    }

    func apply(_ copied: MediaImport.Copied, _ library: inout MediaIndex, _ machine: inout MediaLocalIndex, missing: Set<String> = [],
               writable: Bool = true) -> (MediaImportOutcome, [MediaIndexChange]) {
        MediaImport.apply(copied, library: &library, machine: &machine, libraryWritable: writable, state: W.files(library, machine, missing: missing),
                          now: W.now)
    }

    /// "The original's id goes into the `replaced` map of the index that takes the entry, pointing at the new one."
    func test_aConvertedFileIsIndexedAndItsOriginalLeadsToIt() throws {
        var index = MediaIndex(), local = MediaLocalIndex()
        let (outcome, changes) = apply(copied(n, "imports/Baptism.mov", from: o), &index, &local)
        XCTAssertEqual(outcome, .imported(n))
        let entry = try XCTUnwrap(index.entry(n))
        XCTAssertEqual(entry.optimized, Self.made(o))
        XCTAssertEqual(entry.defaults, MediaDefaults())
        XCTAssertNotNil(entry.poster)
        XCTAssertEqual(index.replaced, [o: n])
        XCTAssertNil(index.entry(o), "the library keeps the converted file only")
        XCTAssertEqual(changes, [.added(id: n, tier: .library, location: W.loc("imports/Baptism.mov")), .converted(from: o, to: n, tier: .library)])
        XCTAssertEqual(decide(o, index), .known(n))
        XCTAssertTrue(changes.flatMap(\.libraryChanges).contains(LibraryChange(object: "media", address: ["media": .string(o)], paths: ["replaced"])), "the library event names both")
        XCTAssertEqual(changes.last?.record["op"], .string("converted"))
    }

    /// "A machine whose masters are read-only converts its own imports into `machine/media/`, with its machine index's
    /// `replaced` map, and writes nothing in the library".
    func test_onAReadOnlyMachine() {
        var index = MediaIndex(entries: [W.entry(other, "a.mov")]), local = MediaLocalIndex()
        let before = index
        XCTAssertEqual(apply(copied(n, "imports/Baptism.mov", from: o, tier: .machine), &index, &local, writable: false).0, .imported(n))
        XCTAssertEqual(local.replaced, [o: n])
        XCTAssertNotNil(local.entry(n)?.optimized)
        XCTAssertEqual(index, before)
        XCTAssertEqual(apply(copied(n2, from: o), &index, &local, writable: false).0, .refused(.readOnlyLibrary, nil))
        XCTAssertEqual(index, before)
    }

    /// "it takes the old one's place as a re-export's landing does (Spec 8 §4): the old id is mapped to the new one, the new
    /// one takes its defaults, and the undo steps that name the old one go".
    func test_madeAgainItTakesThePlaceOfTheOneThatWent() throws {
        let defaults = MediaDefaults(trimInMs: 1500, loop: true, gain: -3)
        var index = library(deleted: true, defaults: defaults), local = MediaLocalIndex()
        let (outcome, changes) = apply(copied(n2, from: o, inPlaceOf: n), &index, &local)
        XCTAssertEqual(outcome, .imported(n2))
        XCTAssertEqual(index.replaced, [o: n2, n: n2], "a cue that named the old one plays the new one")
        XCTAssertEqual(MediaResolver.resolve(n, library: index, machine: local)?.id, n2)
        XCTAssertEqual(index.entry(n2)?.defaults, defaults)
        XCTAssertEqual(index.entry(n2)?.poster, MediaPosters.posterPath(id: n2, inMs: 1500), "the frame at the in-point it took")
        XCTAssertTrue(index.entry(n)?.isDeleted == true, "the old entry stays")
        XCTAssertEqual(changes.compactMap(\.remapped), [n])
    }

    /// The same, but it came in as it is: "converted this time or not".
    func test_theOriginalAsItIsTakesThatPlaceToo() throws {
        let defaults = MediaDefaults(loop: true)
        var index = library(deleted: true, defaults: defaults), local = MediaLocalIndex()
        let (outcome, changes) = apply(copied(o, "imports/Baptism.mp4", inPlaceOf: n), &index, &local)
        XCTAssertEqual(outcome, .imported(o))
        XCTAssertEqual(index.replaced, [n: o], "and then the mapping from its own id goes")
        XCTAssertEqual(MediaResolver.resolve(n, library: index, machine: local)?.id, o)
        XCTAssertNil(MediaResolver.chain(from: o, library: index, machine: local).loop)
        XCTAssertNil(index.entry(o)?.optimized)
        XCTAssertEqual(index.entry(o)?.defaults, defaults)
        XCTAssertTrue(changes.contains(.unmapped(id: o, tier: .library, was: n)))
        XCTAssertEqual(changes.compactMap(\.remapped), [n])
        // The old item back meanwhile (a Put Back from the Trash): each is its own, and nothing is remapped.
        var back = library(), localBack = MediaLocalIndex()
        XCTAssertEqual(apply(copied(o, "imports/Baptism.mp4", inPlaceOf: n), &back, &localBack).0, .imported(o))
        XCTAssertEqual(back.replaced, [o: n])
    }

    func test_anItemStillThereTakesItsPlaceBack() {
        var index = library(deleted: true, defaults: MediaDefaults(gain: -3)), local = MediaLocalIndex()
        index.add(W.entry(o, "backgrounds/Baptism.mp4"))
        let (outcome, changes) = MediaImport.takePlace(id: o, of: n, library: &index, machine: &local, libraryWritable: true,
                                                       state: { _ in .unhashed })
        XCTAssertEqual(outcome, .known(o))
        XCTAssertEqual(index.replaced, [n: o])
        XCTAssertEqual(index.entry(o)?.defaults.gain, -3)
        XCTAssertEqual(changes.compactMap(\.remapped), [n])
        // One someone has set up keeps its own.
        var own = library(deleted: true, defaults: MediaDefaults(gain: -3))
        own.add(W.entry(o, "backgrounds/Baptism.mp4", defaults: MediaDefaults(loop: true)))
        _ = MediaImport.takePlace(id: o, of: n, library: &own, machine: &local, libraryWritable: true, state: { _ in .unhashed })
        XCTAssertEqual(own.entry(o)?.defaults, MediaDefaults(loop: true))
    }

    /// The plan's reading — while a file converted, a second import brought the same original in as it is: "The conversion
    /// then ends `known` on that item and keeps nothing."
    func test_anOriginalThatCameInMeanwhileWins() {
        var index = MediaIndex(entries: [W.entry(o, "imports/Baptism.mp4")]), local = MediaLocalIndex()
        let before = index
        let (outcome, changes) = apply(copied(n, "imports/Baptism.mov", from: o), &index, &local)
        XCTAssertEqual(outcome, .known(o))
        XCTAssertEqual(changes, [])
        XCTAssertEqual(index, before)
        // Another conversion of it that finished first wins the same way.
        var done = library(), localDone = MediaLocalIndex()
        XCTAssertEqual(apply(copied(n2, from: o), &done, &localDone).0, .known(n))
        XCTAssertNil(done.entry(n2))
        // An entry of the original's that is itself gone doesn't.
        var gone = MediaIndex(entries: [W.entry(o, "", deletedAt: "2026-12-23T12:00:00Z")]), localGone = MediaLocalIndex()
        XCTAssertEqual(apply(copied(n, "imports/Baptism.mov", from: o), &gone, &localGone).0, .imported(n))
    }

    /// Spec 13 §5, The original later — the import `original` leaves the map alone, and the `media replace` the app sends next
    /// "takes out the mapping that led the other way and whose Undo puts it back".
    func test_theOriginalLater() throws {
        var (roots, machine) = AudioSetSample.roots()
        roots.mediaIndex.add(Self.converted(n, from: o, defaults: MediaDefaults(gain: -3)))
        roots.mediaIndex.replaced[o] = n
        let cue = GuardedCommand(.channelWrite(ChannelWrite(channel: .number(1), content: .media(MediaContent(ref: n)))))
        roots.lists[0].cues[0].commands.append(cue)
        var local = machine.mediaLocal
        XCTAssertEqual(apply(copied(o, "imports/Baptism.mp4"), &roots.mediaIndex, &local).0, .imported(o), "the item asked for, not what it maps to")
        machine.mediaLocal = local
        XCTAssertEqual(roots.mediaIndex.replaced[o], n)
        let before = roots
        let outcome = try MediaEdits.replace(old: n, new: o, library: roots, machine: machine).get()
        XCTAssertNil(outcome.library.mediaIndex.replaced[o])
        XCTAssertEqual(outcome.library.mediaIndex.replaced[n], o)
        XCTAssertEqual(outcome.library.lists[0].cues[0].commands.last?.command.mediaRef, o)
        XCTAssertEqual(outcome.library.mediaIndex.entry(o)?.defaults.gain, -3)
        guard case .unreplace(let old, let new, let record)? = outcome.inverse else { return XCTFail("its inverse") }
        XCTAssertEqual(try MediaEdits.unreplace(old: old, new: new, record: record, library: outcome.library, machine: outcome.machine).get().library, before)
    }

    func test_theRefusalsWords() {
        XCTAssertEqual(MediaImportRefusal(rawValue: "convertFailed"), .convertFailed)
        XCTAssertEqual(MediaImportRefusal(rawValue: "canceled"), .canceled)
    }
}
