import Foundation
import XCTest
@testable import OCore

/// Spec 13 §7 — Optimize, by hand, as far as rules decide it: what it takes,
/// and the one step it ends in. Spec 13 §12, Optimize: "The cues, the
/// defaults, the undo and redo; on air; deleted or replaced meanwhile; locked
/// meanwhile; again after an undo, converting nothing; on a replaced item,
/// refused."
final class OptimizeByHandTests: XCTestCase {
    typealias F = FixtureLibrary
    typealias W = MediaWalkTests
    typealias S = AudioSetSample

    var library = Library(), machine = Machine()
    var state = ShowState()
    var history = UndoHistory()
    var missing: Set<String> = []
    var asked: [MediaCommand] = []
    var groups = 0
    let new = W.id("9")

    override func setUp() {
        (library, machine) = S.roots()
        library.mediaIndex.entries[library.mediaIndex.position(of: F.dawn)!].defaults = MediaDefaults(trimInMs: 500, gain: -3)
        state = ShowState.fresh(library: library, machine: machine)
        history = UndoHistory()
        missing = []
        asked = []
    }

    func context(_ source: SourceKind = .ui) -> ProjectionContext {
        ProjectionContext(frame: 100, library: library, machine: machine, missing: missing, source: CommandSource(kind: source))
    }

    @discardableResult
    func send(_ texts: [String], source: SourceKind = .ui) -> Result<RunOutcome, Rejection> {
        groups += 1
        let group = CommandGroup(id: GroupID(String(format: "g-%08x", groups)), source: CommandSource(kind: source),
                                 commands: texts.compactMap { try? CommandText.parse($0).get() })
        let result = CommandRunner.run(group, state: state, context: context(source), editing: EditContext(state: state),
                                       media: { command, _ in
            self.asked.append(command)
            return .success("j-3c1d9a20")
        }, history: history)
        if case .success(let outcome) = result { keep(outcome) }
        return result
    }

    func keep(_ outcome: RunOutcome) { (library, machine, state, history) = (outcome.library, outcome.machine, outcome.state, outcome.history) }

    func reason<T>(_ result: Result<T, Rejection>) -> RejectionReason? {
        if case .failure(let rejection) = result { return rejection.reason }
        return nil
    }

    /// The file a conversion of dawn made, moved into dawn's folder.
    var made: MediaImport.Copied {
        MediaImport.Copied(location: W.loc("backgrounds/dawn.mov"), file: MediaFoundFile(id: new, size: 900, modified: "m"), metadata: W.video, tier: .library,
                           bringsBack: nil, poster: MediaPosters.posterPath(id: new, inMs: 0), optimized: MediaOptimized(from: F.dawn, reasons: []))
    }

    @discardableResult
    func finish(_ made: MediaOptimizing.Made, old: String = F.dawn, source: SourceKind = .ui) -> Result<RunOutcome, MediaOptimizing.Ended> {
        groups += 1
        let result = CommandRunner.finishOptimize(old: old, made: made, group: GroupID(String(format: "g-%08x", groups)), source: CommandSource(kind: source),
                                                  state: state, context: context(source), history: history, now: W.now)
        if case .success(let outcome) = result { keep(outcome) }
        return result
    }

    // MARK: - What it takes

    /// "It is answered `ok` with a `job` once the item is a present video that was neither converted nor replaced already,
    /// `badValue` otherwise."
    func test_itTakesAPresentVideo() throws {
        let outcome = try send(["media optimize \(F.dawn)"]).get()
        XCTAssertEqual(outcome.executed.first?.result, .ok)
        XCTAssertEqual(outcome.executed.first?.job, "j-3c1d9a20")
        XCTAssertNil(outcome.executed.first?.inverse)
        XCTAssertEqual(asked, [.optimize(id: F.dawn)])
        XCTAssertNil(history.undoTop, "it is no edit until it is done")

        XCTAssertEqual(reason(send(["media optimize \(F.cross)"])), .badValue, "a still")
        XCTAssertEqual(reason(send(["media optimize \(S.songs[0])"])), .badValue, "a song")
        XCTAssertEqual(reason(send(["media optimize \(S.walkIn)"])), .badValue)
        missing = [F.dawn]
        XCTAssertEqual(reason(send(["media optimize \(F.dawn)"])), .badValue, "its file isn't there")
        missing = []
        library.mediaIndex.replaced[F.dawn] = F.mountains
        XCTAssertEqual(reason(send(["media optimize \(F.dawn)"])), .badValue, "a cue that names it plays another")
        library.mediaIndex.replaced = [:]
        library.mediaIndex.entries[library.mediaIndex.position(of: F.dawn)!].optimized = MediaOptimized(from: new, reasons: [])
        XCTAssertEqual(reason(send(["media optimize \(F.dawn)"])), .badValue, "already converted")
        XCTAssertEqual(asked.count, 1, "none of them reached the engine")
    }

    /// "A read-only library's item is refused with `readOnlyLibrary`."
    func test_aReadOnlyLibrarysItem() {
        machine.settings.libraryMode = .readOnlyMasters
        XCTAssertEqual(reason(send(["media optimize \(F.dawn)"])), .readOnlyLibrary)
        // Inside a cue the refusal is blocked, and the rest of the group runs (Spec 8 §2).
        let held = try? send(["media optimize \(F.dawn)", "channel 1 clear"], source: .cue).get()
        XCTAssertEqual(held?.executed.first?.result, .blocked)
        XCTAssertEqual(held?.executed.first?.refusal?.reason, .readOnlyLibrary)
        XCTAssertEqual(held?.executed.count, 2)
    }

    // MARK: - The step it ends in

    /// "the engine ... indexes it and runs `media replace OLD NEW` with the source that asked, in one step. So every cue,
    /// preset and macro that named the old file names the new one, and the new one takes the old one's defaults."
    func test_itEndsInOneStepThatUndoPutsBack() throws {
        let before = library
        _ = try send(["channel 1 gain -6"]).get()
        let outcome = try finish(.file(made), source: .api).get()
        let entry = try XCTUnwrap(library.mediaIndex.entry(new))
        XCTAssertEqual(entry.path, "backgrounds/dawn.mov")
        XCTAssertEqual(entry.optimized?.from, F.dawn)
        XCTAssertEqual(entry.defaults, MediaDefaults(trimInMs: 500, gain: -3))
        XCTAssertEqual(entry.poster, MediaPosters.posterPath(id: new, inMs: 500))
        XCTAssertEqual(library.mediaIndex.replaced, [F.dawn: new])
        XCTAssertEqual(library.list(number: 42)?.cues[0].commands[0].command.mediaRef, new)
        XCTAssertNotNil(library.mediaIndex.entry(F.dawn), "the old file stays, until someone deletes it (choice OP-7)")
        XCTAssertEqual(outcome.executed.count, 1)
        let line = try XCTUnwrap(outcome.executed.first)
        guard case .media(.replace(F.dawn, new, _?)) = line.command else { return XCTFail("\(line.command)") }
        XCTAssertEqual(line.result, .ok)
        XCTAssertEqual(line.source.kind, .api)
        XCTAssertTrue(line.changes.contains(LibraryChange(object: "media", address: ["media": .string(new)])), "the new item is in the library event")

        // "⌘Z just after undoes it", and "The new item stays in the pool".
        _ = try send(["undo"]).get()
        XCTAssertEqual(library.lists, before.lists)
        XCTAssertEqual(library.mediaIndex.replaced, [:])
        XCTAssertEqual(library.mediaIndex.entry(new)?.defaults, MediaDefaults())
        XCTAssertNotNil(library.mediaIndex.entry(new))
        _ = try send(["redo"]).get()
        XCTAssertEqual(library.mediaIndex.replaced, [F.dawn: new])
        XCTAssertEqual(library.mediaIndex.entry(new)?.defaults.gain, -3)
    }

    /// "made when the conversion ends, so ⌘Z just after undoes it and not the edit before, and nothing undone before it can
    /// be redone."
    func test_theStepIsMadeWhenItEnds() throws {
        _ = try send(["media optimize \(F.dawn)"]).get()
        _ = try send(["edit list 42 title \"While it converts\""]).get()
        _ = try send(["undo"]).get()
        XCTAssertNotNil(history.redoTop)
        _ = try finish(.file(made)).get()
        XCTAssertNil(history.redoTop)
        guard case .media(.replace)? = history.undoTop?.commands.first else { return XCTFail("the replace is the step on top") }
    }

    /// "Optimize on the old one again finds it and only replaces."
    func test_againAfterAnUndoItConvertsNothing() throws {
        _ = try finish(.file(made)).get()
        _ = try send(["undo"]).get()
        let present: (String) -> Bool = { !self.missing.contains($0) }
        XCTAssertEqual(try MediaOptimizing.check(F.dawn, library: library, machine: machine, isPresent: present).get(), .replace(with: new))
        _ = try finish(.item(new)).get()
        XCTAssertEqual(library.mediaIndex.replaced, [F.dawn: new])
        XCTAssertEqual(library.mediaIndex.entries.filter { $0.optimized != nil }.count, 1)
        // With that file gone it is converted again.
        _ = try send(["undo"]).get()
        missing = [new]
        XCTAssertEqual(try MediaOptimizing.check(F.dawn, library: library, machine: machine, isPresent: present).get(), .convert)
        // The newest conversion is the one found.
        missing = []
        var later = try XCTUnwrap(library.mediaIndex.entry(new))
        later.id = W.id("8")
        later.optimized?.by = 2
        library.mediaIndex.add(later)
        XCTAssertEqual(try MediaOptimizing.check(F.dawn, library: library, machine: machine, isPresent: present).get(), .replace(with: later.id))
    }

    /// "A job accepted before the station was locked finishes, its replace with it: someone allowed to ask had asked."
    func test_lockedMeanwhileItStillFinishes() throws {
        _ = try send(["media optimize \(F.dawn)"]).get()
        machine.settings.operatorLock.enabled = true
        XCTAssertEqual(reason(send(["media optimize \(F.mountains)"])), .operatorLock, "though none is taken now")
        XCTAssertEqual(try finish(.file(made)).get().executed.first?.result, .ok)
        XCTAssertEqual(library.mediaIndex.replaced, [F.dawn: new])
        XCTAssertEqual(reason(send(["undo"])), .operatorLock)
    }

    /// "On air it is allowed."
    func test_onAirItIsAllowed() throws {
        _ = try send(["channel 1 write media \(F.dawn)"]).get()
        _ = try finish(.file(made)).get()
        XCTAssertEqual(state.channels[1]?.content.media?.ref, F.dawn, "what plays is what was written")
        XCTAssertEqual(MediaResolver.resolve(F.dawn, library: library, machine: machine)?.id, new)
    }

    /// "If the item is deleted or replaced meanwhile, or the replace is refused for any other reason, the job ends and keeps
    /// nothing, and its row says why." The plan's reading: `changed`.
    func test_deletedOrReplacedMeanwhileItKeepsNothing() {
        let start = library
        func ended() -> MediaImportRefusal? {
            let before = (library, history)
            guard case .failure(let ended) = finish(.file(made)) else { return nil }
            XCTAssertEqual(library, before.0)
            XCTAssertEqual(history, before.1)
            XCTAssertFalse(ended.message.isEmpty)
            return ended.reason
        }
        library.mediaIndex.entries[library.mediaIndex.position(of: F.dawn)!].deletedAt = W.now
        XCTAssertEqual(ended(), .changed)
        library = start
        library.mediaIndex.replaced[F.dawn] = F.mountains
        XCTAssertEqual(ended(), .changed)
        library = start
        library.mediaIndex.entries.removeAll { $0.id == F.dawn }
        XCTAssertEqual(ended(), .changed)
        library = start
        machine.settings.libraryMode = .readOnlyMasters
        XCTAssertEqual(ended(), .readOnlyLibrary)
    }

    /// Spec 13 §7 as corrected 2026-12-23 — it goes "in the index that holds the old one": the machine's own item stays the
    /// machine's.
    func test_theMachinesOwnItemStaysTheMachines() throws {
        let local = W.id("5")
        machine.mediaLocal.add(MediaEntry(id: local, path: "Welcome.mp4", kind: .video, size: 10, durationMs: 5000, width: 64, height: 36, codec: "avc1"))
        var file = made
        file.location = W.loc("Welcome.mov", .machineMedia)
        file.tier = .machine
        file.optimized = MediaOptimized(from: local, reasons: [])
        machine.settings.libraryMode = .readOnlyMasters
        XCTAssertEqual(try MediaOptimizing.check(local, library: library, machine: machine, isPresent: { _ in true }).get(), .convert)
        _ = try finish(.file(file), old: local).get()
        XCTAssertNotNil(machine.mediaLocal.entry(new))
        XCTAssertEqual(machine.mediaLocal.replaced, [local: new])
        XCTAssertNil(library.mediaIndex.entry(new))
    }
}
