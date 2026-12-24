import XCTest
@testable import OCore

/// Spec 12 §5 and §6 — the switch, `timecode follow on | off | toggle`:
/// "Files that follow timecode follow it, or play by themselves (Spec 12 §5);
/// `noop` on a Mac with no timecode input"; lock passes, undo none.
final class TimecodeSwitchTests: XCTestCase {
    typealias F = FixtureLibrary

    private func context(input: TimecodeInput? = .ltc(device: "BlackHole2ch_UID", channel: 1)) -> ProjectionContext {
        let (library, loaded, _) = F.load()
        var machine = loaded
        machine.clocks.timecode.input = input
        return ProjectionContext(frame: 10, library: library, machine: machine, source: CommandSource(kind: .osc))
    }

    // MARK: - Its forms (Spec 2 §3, §4, §6)

    func test_textObjectAndOSC() throws {
        for state in [SwitchState.on, .off, .toggle] {
            let command = Command.timecodeFollow(state: state), text = "timecode follow \(state.rawValue)"
            XCTAssertEqual(try CommandText.parse(text).get().command, command)
            XCTAssertEqual(try CommandText.parse(text.uppercased()).get().command, command, "case is ignored for keywords")
            XCTAssertEqual(CommandText.print(command), text)
            let object = JSONValue.object(["cmd": .string("timecode.follow"), "state": .string(state.rawValue)])
            XCTAssertEqual(try JSONCoding.encode(command), object)
            XCTAssertEqual(try JSONCoding.decode(Command.self, from: object), command)
            let message = OSCMessage("/o/timecode/follow", [.string(state.rawValue)])
            XCTAssertEqual(OSCMapping.message(for: command), message)
            XCTAssertEqual(try OSCMapping.command(from: message).get(), command)
        }
        XCTAssertEqual(Command.timecodeFollow(state: .on).lockClass, .passes)
        XCTAssertEqual(Command.timecodeFollow(state: .on).undoClass, .none)
        XCTAssertTrue(Command.knownNames.contains("timecode.follow"))
    }

    func test_whatDoesntParse() {
        for (text, reason) in [("timecode", RejectionReason.missingArgument), ("timecode follow", .missingArgument), ("timecode follow 1", .badArgument),
                               ("timecode on", .unknownVerb), ("timecode follow on off", .unexpectedToken)] {
            guard case .failure(let rejection) = CommandText.parse(text) else { XCTFail("\(text) parsed"); continue }
            XCTAssertEqual(rejection.reason, reason, text)
        }
    }

    // MARK: - The projection (Spec 3 §9, row 50)

    /// Row 50 — "`timecode follow off` twice; `timecode follow toggle`": "`timecode.on` false, `applied`, then `noop`; `noop` with no input".
    func test_row50_theSwitch() {
        let context = context()
        let off = Command.timecodeFollow(state: .off), toggle = Command.timecodeFollow(state: .toggle)
        var state = ShowState.fresh(library: context.library, machine: context.machine)
        XCTAssertTrue(state.timecode.on, "timecode is on at launch")
        var effects: [Effect]
        (state, effects) = project(state, [off], context: context)
        XCTAssertFalse(state.timecode.on)
        XCTAssertEqual(effects, [.applied(off)])
        let before = state
        (state, effects) = project(state, [off], context: context)
        XCTAssertEqual(state, before)
        XCTAssertEqual(effects, [.noop(off)])
        (state, effects) = project(state, [toggle], context: context)
        XCTAssertTrue(state.timecode.on)
        XCTAssertEqual(effects, [.applied(toggle)])
        for input in [nil, TimecodeInput(kind: .other("artnet"), device: "")] {
            (state, effects) = project(state, [toggle], context: self.context(input: input))
            XCTAssertTrue(state.timecode.on)
            XCTAssertEqual(effects, [.noop(toggle)], "no timecode input")
        }
    }

    /// "so a key, OSC, a macro or a cue can send it": a cue's own, on a machine whose channels are locked.
    func test_aCueSendsIt() {
        let context = context()
        var fold = Fold(state: .fresh(library: context.library, machine: context.machine), context: context)
        for number in fold.state.channels.keys { fold.state.channels[number]?.lock = true }
        fold.apply(.timecodeFollow(state: .off), source: CommandSource(kind: .cue), nesting: .top)
        XCTAssertFalse(fold.state.timecode.on)
    }

    // MARK: - In the state (Spec 3 §2, Spec 9 §4)

    /// Spec 3 §2 — "an older state without it reads as on"; it is written only while it is off.
    func test_anOlderStateReadsAsOn() throws {
        var state = ShowState()
        let encoded = try JSONCoding.encode(state)
        XCTAssertNil(encoded["timecode"])
        XCTAssertTrue(try JSONCoding.decode(ShowState.self, from: encoded).timecode.on)
        state.timecode.on = false
        XCTAssertEqual(try JSONCoding.encode(state)["timecode"], .object(["on": .bool(false)]))
        XCTAssertEqual(try JSONCoding.decode(ShowState.self, from: JSONCoding.encode(state)), state)
    }

    /// Spec 12 §5, A relaunch — "The switch comes back as it was too", and whoever mirrors state hears of it (Spec 3 §8).
    func test_itComesBackAsItWas() {
        let context = context()
        let fresh = ShowState.fresh(library: context.library, machine: context.machine)
        var saved = fresh
        saved.timecode.on = false
        let restored = LastState(state: saved).restored(library: context.library, machine: context.machine, frame: 3, missing: [])
        XCTAssertFalse(restored.state.timecode.on)
        XCTAssertTrue(StateReplacement.effects(from: fresh, to: restored.state).contains(.applied(.timecodeFollow(state: .off))))
        XCTAssertTrue(StateReplacement.effects(from: restored.state, to: fresh).contains(.applied(.timecodeFollow(state: .on))))
        XCTAssertFalse(StateReplacement.effects(from: fresh, to: fresh).contains { if case .applied = $0 { return true } else { return false } })
    }

    func test_anEditOfTheRootsLeavesItAsItIs() {
        let context = context()
        var state = ShowState.fresh(library: context.library, machine: context.machine)
        state.timecode.on = false
        XCTAssertFalse(state.reconciled(library: context.library, machine: context.machine).timecode.on)
    }
}
