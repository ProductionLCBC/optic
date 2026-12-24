import AppKit
import XCTest
import OCore
@testable import OApp
@testable import OAppUI

/// Spec 13 §8 — the pool, a cue's cell and a strip's cell while files are converted, as the window shows them: "Every row,
/// tag and detail, in the long pseudolanguage too" (§12). `O_RENDER_DIR=<folder>` keeps their pictures.
@MainActor
final class ConversionViewTests: XCTestCase {
    typealias Rig = DropsViewTests.Rig

    override func setUp() async throws {
        try await MainActor.run { try ViewStrings.install() }
    }

    private let fresh = "sha256:" + String(repeating: "ab", count: 32)

    func say(_ rig: Rig, _ job: String, _ file: String, _ state: String, op: String = "import", _ more: [String: JSONValue] = [:]) {
        var event: [String: JSONValue] = ["topic": .string("media"), "op": .string(op), "job": .string(job), "file": .string(file), "state": .string(state)]
        event.merge(more) { $1 }
        rig.store.apply(event: "media", event, now: rig.clock.now)
    }

    func converting(_ progress: Double, left: Int? = nil, paused: Bool = false, _ reasons: [String] = ["hdr", "rotated"]) -> [String: JSONValue] {
        var more: [String: JSONValue] = ["for": .array(reasons.map(JSONValue.string)), "progress": .number(progress), "paused": .bool(paused)]
        if let left { more["secondsLeft"] = .number(Double(left)) }
        return more
    }

    private func laidOut(_ rig: Rig) { rig.view.layoutSubtreeIfNeeded() }

    /// The labels and buttons whose words don't fit their frames, but for the operator's own words, which may be cut short.
    private func clipped(_ views: [NSView]) -> [String] {
        views.filter { !$0.isHidden }.compactMap { view in
            if let button = view as? FlatButton, !button.title.isEmpty, button.bounds.width + 0.5 < button.fitting.width { return button.title }
            if let label = view as? NSTextField, label.bounds.width + 0.5 < Kit.width(of: label) { return label.stringValue }
            return nil
        }
    }

    /// The view a press would find at a point of `view`, as the window asks for it.
    private func hit(_ view: NSView, _ point: NSPoint) -> NSView? { view.hitTest(view.superview?.convert(point, from: view) ?? point) }

    private func center(_ button: NSView, in view: NSView) -> NSPoint { view.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), from: button) }

    // MARK: - The pool's rows

    func test_aConversionsRowHasItsBarItsWordsAndItsTwoButtonsAndStaysWhileItMoves() throws {
        let rig = try Rig()
        let pool = rig.view.pool
        XCTAssertTrue(pool.accept(.files(["/x/Baptism.mov"])))
        rig.accept(job: "j-0a1b2c3d")
        say(rig, "j-0a1b2c3d", "Baptism.mov", "converting", converting(0.42, left: 14))
        laidOut(rig)
        let row = try XCTUnwrap(pool.jobs.first)
        XCTAssertEqual(row.label.stringValue, "Baptism.mov: converting… 42%, about 14 s left")
        XCTAssertEqual(row.why.stringValue, "· HDR, rotated")
        XCTAssertEqual(row.bar.fraction, 0.42)
        XCTAssertEqual([row.original.title, row.button.title], ["Use the Original", "Cancel"])
        XCTAssertEqual(clipped([row.label, row.why, row.original, row.button]), [])
        XCTAssertEqual(Audit.unlabeled(in: pool), [])
        // Its progress moves it in place: the tiles and the rail aren't touched, and neither is the row's view.
        let tiles = pool.tiles
        say(rig, "j-0a1b2c3d", "Baptism.mov", "converting", converting(0.5, left: 12, paused: true))
        XCTAssertTrue(pool.jobs.first === row)
        XCTAssertEqual(row.label.stringValue, "Baptism.mov: converting… 50%, paused")
        XCTAssertTrue(zip(tiles, pool.tiles).allSatisfy { $0 === $1 })
        // Another in line: its words start where the first one's do.
        say(rig, "j-2", "Opener master.mov", "waiting", ["for": .array([.string("heavy")])])
        laidOut(rig)
        XCTAssertEqual(pool.jobs.map(\.label.stringValue).last, "Opener master.mov: waiting to convert")
        XCTAssertEqual(pool.jobs[0].label.frame.minX, pool.jobs[1].label.frame.minX)
        row.original.press()
        XCTAssertEqual(rig.commands.last, ["media original j-0a1b2c3d \"Baptism.mov\""])
        row.button.press()
        XCTAssertEqual(rig.commands.last, ["media cancel j-0a1b2c3d \"Baptism.mov\""])
        say(rig, "j-0a1b2c3d", "Baptism.mov", "done", ["outcome": .string("refused"), "reason": .string("canceled")])
        XCTAssertTrue(row.original.isHidden)
        XCTAssertEqual(pool.jobs.map(\.row.name), ["Opener master.mov", "Baptism.mov"], "what is under way comes before what is over")
        rig.clock.advance(by: 5.1)
        XCTAssertEqual(pool.jobs.map(\.row.name), ["Opener master.mov"])
    }

    /// "Use the Original, disabled where the engine can't play it ("Project O can't play AV1")"; both, under the lock.
    func test_aRowsButtonsSayWhyTheyCannot() throws {
        let rig = try Rig()
        say(rig, "j-1", "Lobby.mp4", "waiting", ["for": .array([.string("codec")]), "format": .string("av01 video")])
        let row = try XCTUnwrap(rig.view.pool.jobs.first)
        XCTAssertEqual(row.why.stringValue, "· AV1")
        XCTAssertFalse(row.original.isEnabled)
        XCTAssertEqual(row.original.reason, "Project O can’t play AV1")
        XCTAssertTrue(row.button.isEnabled)
        try rig.lock()
        XCTAssertFalse(row.button.isEnabled)
        XCTAssertEqual(row.button.reason, UnavailableWording.sentence(for: .locked))
        try rig.lock(false)
        XCTAssertTrue(row.button.isEnabled)
    }

    /// Edit mode's Media tab lists the same jobs at its foot, a conversion on two lines where the panel is narrow.
    func test_editModesMediaTabListsThemToo() throws {
        let rig = try Rig()
        rig.model.editing.open()
        rig.model.editing.show(tab: .media)
        say(rig, "j-1", "Baptism.mov", "converting", converting(0.42, left: 14))
        laidOut(rig)
        let browser = rig.view.browser
        let row = try XCTUnwrap(browser.jobs.first)
        XCTAssertEqual(row.frame.height, 44)
        // A refusal's sentence has two lines of its own there, over its Dismiss.
        say(rig, "j-2", "notes.txt", "done", ["outcome": .string("refused"), "reason": .string("unsupported")])
        laidOut(rig)
        let refused = try XCTUnwrap(browser.jobs.first { $0.row.name == "notes.txt" })
        XCTAssertEqual(refused.frame.height, 60)
        XCTAssertEqual(refused.label.frame.width, refused.bounds.width)
        XCTAssertGreaterThan(row.original.frame.minY, row.label.frame.maxY)
        XCTAssertGreaterThanOrEqual(row.original.frame.minX, row.bar.frame.maxX)
        XCTAssertEqual(clipped([row.original, row.button]), [])
        say(rig, "j-1", "Baptism.mov", "converting", converting(0.6, left: 9))
        XCTAssertTrue(browser.jobs.contains { $0 === row })
        XCTAssertTrue(row.label.stringValue.hasPrefix("Baptism.mov: converting… 60%"))
        // 12 from the panel's foot; and more jobs than it lists are counted, with Dismiss All.
        XCTAssertEqual(browser.jobs.map(\.frame.maxY).max(), browser.bounds.height - Kit.inset)
        XCTAssertTrue(browser.moreJobs.isHidden)
        for number in 3...5 { say(rig, "j-\(number)", "\(number).mov", "waiting") }
        laidOut(rig)
        XCTAssertEqual(browser.jobs.map(\.row.name), ["Baptism.mov", "3.mov", "notes.txt"])
        XCTAssertEqual(browser.moreJobs.stringValue, "2 more")
        XCTAssertEqual(browser.dismissAll.frame.maxY, browser.bounds.height - Kit.inset)
        XCTAssertEqual(browser.dismissAll.frame.maxX - browser.dismissAll.wordsInset, browser.jobs[0].frame.maxX, "its words end where the rows do")
        XCTAssertFalse(browser.dismissAll.isHidden)
        XCTAssertGreaterThan(browser.dismissAll.frame.minY, try XCTUnwrap(browser.jobs.map(\.frame.maxY).max()))
        rig.model.editing.show(tab: .library)
        laidOut(rig)
        XCTAssertTrue(browser.moreJobs.isHidden && browser.dismissAll.isHidden)
    }

    /// A row that leaves moves the next one up: the press meant for the first isn't the second's.
    func test_aRowThatTakesAnothersPlaceIsntPressedAtOnce() throws {
        let rig = try Rig()
        let pool = rig.view.pool
        say(rig, "j-1", "One.mov", "converting", converting(0.9))
        say(rig, "j-2", "Two.mov", "waiting")
        laidOut(rig)
        rig.clock.advance(by: 1)
        let two = pool.jobs[1]
        let place = center(pool.jobs[0].button, in: pool)
        XCTAssertTrue(hit(pool, place) === pool.jobs[0].button)
        // It is done, so what is still under way goes over it.
        say(rig, "j-1", "One.mov", "done", ["outcome": .string("imported"), "id": .string(fresh)])
        laidOut(rig)
        XCTAssertTrue(pool.jobs[0] === two)
        XCTAssertTrue(hit(pool, place) is PressHold)
        rig.clock.advance(by: 0.6)
        XCTAssertTrue(hit(pool, place) === two.button)
        rig.clock.advance(by: 5)
        XCTAssertEqual(pool.jobs.count, 1)
        XCTAssertTrue(hit(pool, place) === two.button, "nothing moved as the one that was done left")
        // Its Cancel turned into Dismiss under the hand.
        say(rig, "j-2", "Two.mov", "done", ["outcome": .string("refused"), "reason": .string("convertFailed")])
        XCTAssertTrue(hit(pool, place) is PressHold)
        rig.clock.advance(by: 0.6)
        XCTAssertTrue(hit(pool, place) === two.button)
        // How far it is doesn't hold anything up.
        say(rig, "j-3", "Three.mov", "converting", converting(0.1))
        laidOut(rig)
        rig.clock.advance(by: 1)
        say(rig, "j-3", "Three.mov", "converting", converting(0.2))
        laidOut(rig)
        XCTAssertTrue(hit(pool, center(pool.jobs[0].button, in: pool)) === pool.jobs[0].button)
    }

    // MARK: - A cue's cell

    func test_aCuesCellSaysItWithBothButtonsAndAMissedPressFiresNothing() throws {
        let rig = try Rig()
        let verse = try rig.cell("Verse 1")
        XCTAssertTrue(verse.accept(.files(["/x/Baptism.mov"])))
        try XCTUnwrap(rig.view.picker).choose(1)
        rig.accept(job: "j-0a1b2c3d")
        XCTAssertEqual(verse.dropNote.words?.hasTwoLines, false, "a line at the picture's foot while it is imported")
        say(rig, "j-0a1b2c3d", "Baptism.mov", "converting", converting(0.42, left: 14))
        laidOut(rig)
        let note = verse.dropNote
        XCTAssertEqual(note.text, "Baptism.mov: converting… 42%")
        XCTAssertEqual(note.bar.fraction, 0.42)
        XCTAssertFalse(note.bar.isHidden)
        for button in [note.original, note.cancel] {
            XCTAssertFalse(button.isHidden)
            XCTAssertTrue(note.bounds.contains(button.frame), "\(button.title) \(button.frame)")
        }
        XCTAssertEqual(clipped([note.original, note.cancel]), [])
        XCTAssertFalse(note.original.frame.intersects(note.cancel.frame))
        XCTAssertEqual(Audit.unlabeled(in: verse), [])
        // Its own ground takes a press beside the buttons; the words let it through to the cue.
        let sent = rig.sent.count
        note.mouseDown(with: try press(note, at: NSPoint(x: 2, y: note.cancel.frame.midY)))
        XCTAssertEqual(rig.sent.count, sent)
        note.original.press()
        XCTAssertEqual(rig.commands.last, ["media original j-0a1b2c3d \"Baptism.mov\""])
        note.cancel.press()
        XCTAssertEqual(rig.sent.count, sent + 1, "Cancel on a cell lets go of the file: nothing is sent")
        XCTAssertEqual(verse.dropNote.text, "")
        XCTAssertEqual(rig.view.pool.jobs.count, 1, "it goes on into the pool")
    }

    /// A second click on Cancel doesn't fire the cue the note stood on; the rest of the cue fires all the while.
    func test_aSecondClickOnANotesButtonDoesntFireItsCue() throws {
        let rig = try Rig()
        let verse = try rig.cell("Verse 1")
        XCTAssertTrue(verse.accept(.files(["/x/Baptism.mov"])))
        try XCTUnwrap(rig.view.picker).choose(1)
        rig.accept(job: "j-1")
        say(rig, "j-1", "Baptism.mov", "converting", converting(0.42))
        laidOut(rig)
        let cancel = center(verse.dropNote.cancel, in: verse), words = center(verse.dropNote.label, in: verse)
        XCTAssertTrue(hit(verse, cancel) is PressHold, "the buttons have only just come")
        XCTAssertFalse(hit(verse, words) is PressHold)
        rig.clock.advance(by: 0.6)
        XCTAssertTrue(hit(verse, cancel) === verse.dropNote.cancel)
        verse.dropNote.cancel.press()
        XCTAssertTrue(hit(verse, cancel) is PressHold)
        XCTAssertTrue(hit(verse, words) === verse, "the words' place fires the cue again at once")
        let sent = rig.sent.count
        hit(verse, cancel)?.mouseDown(with: try press(verse, at: cancel))
        XCTAssertEqual(rig.sent.count, sent)
        rig.clock.advance(by: 0.6)
        XCTAssertTrue(hit(verse, cancel) === verse)
    }

    /// How far a file is shows whatever its name's length; and a cue with no picture has one line, with Cancel.
    func test_aLongNameIsCutInItsMiddleAndACompactCellHasOneLine() throws {
        let rig = try Rig()
        let verse = try rig.cell("Verse 1")
        let name = "Baptism of the whole family 2026-12-20 final master v3.mov"
        XCTAssertTrue(verse.accept(.files(["/x/" + name])))
        try XCTUnwrap(rig.view.picker).choose(1)
        rig.accept(job: "j-1")
        say(rig, "j-1", name, "converting", converting(0.42, left: 14))
        laidOut(rig)
        let words = verse.dropNote.label.stringValue
        XCTAssertTrue(words.hasPrefix("Baptism") && words.contains("….") == false && words.contains("…") && words.hasSuffix(": converting… 42%"), words)
        XCTAssertEqual(verse.dropNote.text, name + ": converting… 42%", "whole to VoiceOver and in the tooltip")
        XCTAssertEqual(verse.dropNote.label.toolTip, name + ": converting… 42%")
        rig.model.change { $0.showsThumbnails = false }
        laidOut(rig)
        let compact = try rig.cell("Verse 1")
        XCTAssertEqual(compact.dropNote.words?.hasTwoLines, false)
        XCTAssertEqual(compact.dropNote.text, "Converting… 42%")
        XCTAssertFalse(compact.dropNote.cancel.isHidden)
        XCTAssertTrue(compact.dropNote.original.isHidden, "the pool's row has it")
        say(rig, "j-1", name, "converting", converting(0.42, paused: true))
        XCTAssertEqual(compact.dropNote.text, "Converting… 42%, paused")
    }

    private func press(_ view: NSView, at point: NSPoint) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: view.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                                         windowNumber: view.window?.windowNumber ?? 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    }

    // MARK: - A strip cell

    func test_aStripCellOffersGoLiveOnceItsFileIsConverted() throws {
        let rig = try Rig()
        rig.view.strip.dragOver(.files(["/x/Baptism.mov"]), channel: 2)
        rig.clock.advance(by: 0.31)
        XCTAssertTrue(rig.view.strip.drop(.files(["/x/Baptism.mov"]), channel: 2))
        rig.accept(job: "j-1")
        say(rig, "j-1", "Baptism.mov", "converting", converting(0.42, left: 14))
        laidOut(rig)
        let cell = try rig.stripCell(2)
        XCTAssertEqual(cell.dropNote.text, "Baptism.mov: converting… 42%")
        XCTAssertEqual(cell.dropNote.label.accessibilityLabel(), "Baptism.mov: converting… 42%")
        XCTAssertFalse(cell.dropNote.cancel.isHidden)
        XCTAssertTrue(cell.dropNote.original.isHidden, "one line, for the minutes it takes")
        XCTAssertEqual(clipped([cell.dropNote.label, cell.dropNote.cancel]), [])
        XCTAssertEqual(cell.buttons.map(\.isHidden), [false], "what is live there keeps its Clear")
        rig.clock.advance(by: 1)
        XCTAssertTrue(hit(cell, center(cell.buttons[0], in: cell)) === cell.buttons[0])
        let original = try XCTUnwrap(cell.menuNow.items.first { $0.title == "Use the Original" }, "the cell's menu has it, as the pool's row does")
        XCTAssertTrue(original.isEnabled)
        for dot in cell.dots where dot.isEnabled { XCTAssertTrue(hit(cell, center(dot, in: cell))?.isDescendant(of: dot) == true) }
        say(rig, "j-1", "Baptism.mov", "done", ["outcome": .string("imported"), "id": .string(fresh)])
        laidOut(rig)
        XCTAssertEqual(cell.dropNote.text, "Baptism.mov is ready")
        XCTAssertEqual([cell.dropNote.goLive, cell.dropNote.dismiss].map(\.isHidden), [false, false])
        XCTAssertEqual([cell.dropNote.original, cell.dropNote.cancel].map(\.isHidden), [true, true])
        XCTAssertFalse(cell.menuNow.items.contains { $0.title == "Use the Original" })
        // Clear stands after its two buttons, and neither it nor a dot is under the note.
        let clear = cell.buttons[0], live = center(cell.dropNote.goLive, in: cell)
        XCTAssertFalse(clear.isHidden)
        XCTAssertGreaterThan(clear.frame.minX, cell.dropNote.frame.minX + cell.dropNote.dismiss.frame.maxX)
        // A click aimed at what stood there as the conversion ended puts nothing on air.
        XCTAssertTrue(hit(cell, live) is PressHold)
        rig.clock.advance(by: 0.6)
        XCTAssertTrue(hit(cell, live) === cell.dropNote.goLive)
        XCTAssertTrue(hit(cell, center(clear, in: cell)) === clear)
        for dot in cell.dots where dot.isEnabled && !dot.isHidden { XCTAssertTrue(hit(cell, center(dot, in: cell))?.isDescendant(of: dot) == true) }
        XCTAssertEqual(cell.outline, Palette.browsingEdge)
        XCTAssertEqual(rig.sent.count, 1)
        XCTAssertEqual(Audit.unlabeled(in: cell), [])
        // The channel's own events leave it standing, and its buttons out of sight.
        rig.view.strip.refresh()
        laidOut(rig)
        XCTAssertEqual(cell.dropNote.text, "Baptism.mov is ready")
        cell.dropNote.goLive.press()
        XCTAssertEqual(rig.commands.last, ["channel 2 write media \(fresh)"])
        laidOut(rig)
        XCTAssertEqual(cell.dropNote.text, "")
        XCTAssertTrue(cell.buttons.allSatisfy { !$0.isHidden })
        XCTAssertNil(cell.outline)
        // The second click of a double-click on Go Live lands on nothing: not on the Clear that has come back under it.
        XCTAssertTrue(hit(cell, live) is PressHold)
        rig.clock.advance(by: 0.6)
        XCTAssertFalse(hit(cell, live) is PressHold)
    }

    /// The transport's buttons and the stacks' dots never overlap, in the narrowest column, with a set's Next Song and as many
    /// as five stacks, while a file waits for Go Live too, and in a longer language.
    func test_aStripCellsButtonsAndDotsKeepOutOfEachOthersWay() throws {
        for transform in [nil, Pseudolanguage.longer] as [((String) -> String)?] {
            Strings.transform = transform
            defer { Strings.transform = nil }
            let rig = try Rig()
            for stacks in 1...5 {
                for buttons in [[StripCell.Button.clear], [.pause, .stop, .clear], [.pause, .nextSong, .stop, .clear]] {
                    for ready in [false, true] {
                        for width in [316.0, 356, 456] {
                            var made = try rig.stripCell(3).cell
                            let dot = try XCTUnwrap(made.dots.first)
                            made.buttons = buttons
                            made.hasMeter = true
                            made.dots = (1...stacks).map { number in
                                var one = dot
                                one.stack = number
                                return one
                            }
                            let cell = StripCellView(made, model: rig.model)
                            cell.frame = NSRect(x: 0, y: 0, width: width, height: 78)
                            cell.show(note: ready ? .ready(name: "Baptism.mov") : nil, hover: nil)
                            cell.needsLayout = true
                            cell.layoutSubtreeIfNeeded()
                            let what = "\(stacks) stacks, \(buttons.count) buttons, \(width) wide, ready \(ready), longer \(transform != nil)"
                            var taken = (cell.buttons + cell.dots).filter { !$0.isHidden }.map(\.frame)
                            if ready { taken += [cell.dropNote.goLive, cell.dropNote.dismiss].map { cell.convert($0.frame, from: cell.dropNote) } }
                            for (index, one) in taken.enumerated() {
                                XCTAssertTrue(cell.bounds.contains(one), what)
                                for other in taken.dropFirst(index + 1) { XCTAssertFalse(one.intersects(other), "\(what): \(one) \(other)") }
                            }
                            guard transform == nil else { continue }
                            // Nothing on air is ever without its Clear, nor, but while a file is offered, without its Stop.
                            func shown(_ button: StripCell.Button) -> Bool { buttons.firstIndex(of: button).map { !cell.buttons[$0].isHidden } ?? true }
                            XCTAssertTrue(shown(.clear), what)
                            XCTAssertTrue(ready || (shown(.stop) && shown(.pause)), what)
                            if !ready { XCTAssertFalse(cell.dots.contains(where: \.isHidden), "\(what): \((cell.buttons + cell.dots).map(\.frame))") }
                            if !ready, width > 316 || stacks < 4 { XCTAssertTrue(shown(.nextSong), what) }
                        }
                    }
                }
            }
        }
    }

    // MARK: - A tile's tag

    func pool(_ rig: Rig, _ change: (inout [JSONValue]) -> Void) throws {
        var answer = try ShowWindowTests.Rig.load("media")
        var items = try XCTUnwrap(answer["media"]?.arrayValue)
        change(&items)
        answer["media"] = .array(items)
        rig.store.apply(media: answer)
        rig.view.refreshAll()
        laidOut(rig)
    }

    static func item(_ name: String, _ more: [String: JSONValue], id: Int) -> JSONValue {
        var item: [String: JSONValue] = ["id": .string("sha256:" + String(format: "%064x", id)), "path": .string("imports/" + name), "kind": .string("video"),
                                         "size": .number(1), "index": .string("library"), "presence": .string("ok"), "uses": .number(0), "folder": .string("imports"),
                                         "durationMs": .number(31_000), "width": .number(1080), "height": .number(1920), "codec": .string("hvc1"), "hasAudio": .bool(true)]
        item.merge(more) { $1 }
        return .object(item)
    }

    /// "A tile's tag, amber, at the picture's top right ..., the first of them when there are several, all of them in its
    /// tooltip and to VoiceOver"; and "the set's tile says "1 missing"".
    func test_aTilesTagSaysWhyItWouldNotPlayRight() throws {
        let rig = try Rig()
        let song = "sha256:" + String(format: "%064x", 7)
        try pool(rig) { items in
            items.append(Self.item("Lobby phone.mov", ["needs": .array([.string("hdr"), .string("rotated")])], id: 1))
            items.append(Self.item("Ocean.m4a", ["kind": .string("audio"), "durationMs": .number(242_000)], id: 7))
            items.append(Self.item("", ["id": .string("set:5c1e0000-0000-4000-8000-000000000001"), "kind": .string("audioSet"), "name": .string("Walk-in"),
                                        "path": .string(""), "tracks": .array([.string(song), .string("sha256:" + String(repeating: "f", count: 64))]),
                                        "durationMs": .number(242_000)], id: 8))
        }
        let phone = try rig.tile("Lobby phone.mov")
        XCTAssertEqual(phone.mark?.text, "HDR")
        XCTAssertEqual(phone.toolTip, "Lobby phone.mov · HDR · Rotated")
        XCTAssertEqual(phone.accessibilityLabel(), "Lobby phone.mov, Video, 0:31, HDR, Rotated")
        let set = try rig.tile("Walk-in")
        XCTAssertEqual(set.kind.stringValue, "Audio set · 2 songs")
        XCTAssertEqual(set.mark?.text, "1 missing")
        XCTAssertEqual(set.accessibilityLabel(), "Walk-in, Audio set · 2 songs, 4:02, 1 missing")
        XCTAssertNil(try rig.tile("Ocean.m4a").mark)
        XCTAssertNil(try rig.tile("dawn.mp4").mark)
    }

    // MARK: - The long pseudolanguage

    func test_everyRowNoteAndTagHoldsALongerLanguage() throws {
        Strings.transform = Pseudolanguage.longer
        defer { Strings.transform = nil }
        let rig = try Rig()
        let verse = try rig.cell("Verse 1")
        XCTAssertTrue(verse.accept(.files(["/x/Baptism.mov"])))
        try XCTUnwrap(rig.view.picker).choose(1)
        rig.accept(job: "j-1")
        rig.model.imports.importFile("/x/Other.mov", liveOn: 2)
        rig.accept(job: "j-2")
        for (job, file) in [("j-1", "Baptism.mov"), ("j-2", "Other.mov")] { say(rig, job, file, "converting", converting(0.42, left: 14)) }
        laidOut(rig)
        for row in rig.view.pool.jobs { XCTAssertEqual(clipped([row.label, row.why, row.original, row.button]), []) }
        let cell = try rig.stripCell(2)
        XCTAssertEqual(clipped([cell.dropNote.label, cell.dropNote.cancel]), [])
        for button in [verse.dropNote.original, verse.dropNote.cancel] { XCTAssertTrue(verse.dropNote.bounds.contains(button.frame)) }
        say(rig, "j-2", "Other.mov", "done", ["outcome": .string("imported"), "id": .string(fresh)])
        laidOut(rig)
        XCTAssertEqual(clipped([cell.dropNote.goLive, cell.dropNote.dismiss]), [])
        // A cue drawn without its picture has room for how far it is and Cancel, and says that much whole.
        rig.model.change { $0.showsThumbnails = false }
        laidOut(rig)
        let compact = try rig.cell("Verse 1").dropNote
        XCTAssertEqual(clipped([compact.label, compact.cancel]), [])
        XCTAssertTrue(compact.label.stringValue.contains("42%"), compact.label.stringValue)
    }

    // MARK: - Pictures, for a look

    func test_theStatesDraw() throws {
        for (suffix, transform) in [("", nil), ("-longer", Pseudolanguage.longer)] as [(String, ((String) -> String)?)] {
            Strings.transform = transform
            defer { Strings.transform = nil }
            let rig = try Rig()
            try pool(rig) { items in
                for (index, tag) in [("Lobby phone.mov", "hdr"), ("Kids.mov", "rotated"), ("Old tape.mov", "fields"), ("Wall.mov", "size")].enumerated() {
                    items.append(Self.item(tag.0, ["needs": .array([.string(tag.1)])], id: 20 + index))
                }
                items.append(Self.item("Testimony.mov", ["durationMs": .number(134_000), "optimized": .object([
                    "by": .number(1), "for": .array([.string("hdr"), .string("rotated")]), "from": .string("sha256:0a41"), "silenceMs": .number(800)])], id: 30))
                let songs = (0..<12).map { "sha256:" + String(format: "%064x", 40 + $0) }
                for index in 0..<12 { items.append(Self.item("Song \(index + 1).m4a", ["kind": .string("audio"), "durationMs": .number(242_000)], id: 40 + index)) }
                for (index, set) in [("Walk-in", songs), ("Christmas", Array(songs.prefix(7)) + ["sha256:" + String(repeating: "f", count: 64)])].enumerated() {
                    items.append(Self.item("", ["id": .string("set:5c1e0000-0000-4000-8000-00000000000\(index + 1)"), "kind": .string("audioSet"), "name": .string(set.0),
                                                "path": .string(""), "tracks": .array(set.1.map(JSONValue.string)), "durationMs": .number(2_892_000)], id: 60 + index))
                }
            }
            rig.model.select(media: "sha256:" + String(format: "%064x", 30))
            let verse = try rig.cell("Verse 1")
            XCTAssertTrue(verse.accept(.files(["/x/Baptism.mov"])))
            try XCTUnwrap(rig.view.picker).choose(1)
            rig.accept(job: "j-1")
            say(rig, "j-1", "Baptism.mov", "converting", converting(0.42, left: 14))
            say(rig, "j-2", "Opener master.mov", "waiting", ["for": .array([.string("heavy")])])
            say(rig, "j-3", "Drone.mkv", "done", ["outcome": .string("refused"), "reason": .string("unsupported")])
            laidOut(rig)
            try Shots.keep(rig.view, rig.view.pool, "33-pool-converting" + suffix)
            try Shots.keep(rig.view, verse, "33-cue-converting" + suffix, pad: 6)
            rig.model.change { $0.showsThumbnails = false }
            laidOut(rig)
            try Shots.keep(rig.view, try rig.cell("Verse 1"), "33-cue-converting-compact" + suffix, pad: 6)
            rig.model.change { $0.showsThumbnails = true }
            rig.model.imports.importFile("/x/Clip.mov", liveOn: 2)
            rig.accept(job: "j-4")
            say(rig, "j-4", "Clip.mov", "converting", converting(0.42, left: 14))
            laidOut(rig)
            try Shots.keep(rig.view, try rig.stripCell(2), "33-strip-converting" + suffix)
            say(rig, "j-4", "Clip.mov", "done", ["outcome": .string("imported"), "id": .string(fresh)])
            laidOut(rig)
            try Shots.keep(rig.view, try rig.stripCell(2), "33-strip-ready" + suffix)
            rig.model.editing.open()
            rig.model.editing.show(tab: .media)
            laidOut(rig)
            try Shots.keep(rig.view, rig.view.browser, "33-edit-media-list" + suffix)
            rig.model.editing.show(mediaView: .grid)
            laidOut(rig)
            try Shots.keep(rig.view, rig.view.browser, "33-edit-media-grid" + suffix)
        }
    }
}

/// Pictures of parts of a window drawn offscreen, kept in `O_RENDER_DIR`.
@MainActor
enum Shots {
    static func keep(_ root: NSView, _ part: NSView, _ name: String, pad: CGFloat = 4, file: StaticString = #filePath, line: UInt = #line) throws {
        root.layoutSubtreeIfNeeded()
        let area = part.convert(part.bounds, to: root).insetBy(dx: -pad, dy: -pad).intersection(root.bounds).integral
        let picture = try XCTUnwrap(root.bitmapImageRepForCachingDisplay(in: area), name, file: file, line: line)
        root.cacheDisplay(in: area, to: picture)
        let data = try XCTUnwrap(picture.representation(using: .png, properties: [:]), name, file: file, line: line)
        XCTAssertGreaterThan(data.count, 300, name, file: file, line: line)
        if let folder = ProcessInfo.processInfo.environment["O_RENDER_DIR"] { try data.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png")) }
    }

    /// A view that stands on its own, a popover's panel or a sheet, in the window's dark appearance.
    static func alone(_ view: NSView, _ name: String, file: StaticString = #filePath, line: UInt = #line) throws {
        view.appearance = NSAppearance(named: .darkAqua)
        try keep(view, view, name, pad: 0, file: file, line: line)
    }
}
