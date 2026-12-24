import XCTest
@testable import OCore

/// Spec 12 §4 and §6 — `clocks.json`'s `timecode`, this Mac's input, its
/// offset and the first slot's hour, and the edits that set them: "`edit
/// clocks timecode.input {…}`, `edit clocks timecode.offsetMs 50` and `edit
/// clocks timecode.firstHour 2`. `null` clears each but the last two."
final class EditClocksTests: XCTestCase {
    typealias F = FixtureLibrary

    private let ltc = "{\"channel\": 1, \"device\": \"BlackHole2ch_UID\", \"kind\": \"ltc\"}"
    private let mtc = "{\"device\": \"-1234567890\", \"kind\": \"mtc\"}"

    // MARK: - The edits

    func test_eachSettingRoundTrips() {
        assertRoundTrip(["edit clocks timecode.input \(ltc)"])
        assertRoundTrip(["edit clocks timecode.input \(mtc)"])
        assertRoundTrip(["edit clocks timecode.input \(ltc)", "edit clocks timecode.input null"])
        assertRoundTrip(["edit clocks timecode.offsetMs 50"])
        assertRoundTrip(["edit clocks timecode.offsetMs -1000"])
        assertRoundTrip(["edit clocks timecode.firstHour 0"])
        assertRoundTrip(["edit clocks timecode.input \(ltc)", "edit clocks timecode.offsetMs 120", "edit clocks timecode.firstHour 23"])
        assertRoundTrip(["edit clocks timecode.input \(ltc)", "edit clocks timecode.input.channel 2"])
        assertRoundTrip(["edit clocks timecode {\"firstHour\": 2, \"input\": \(mtc), \"offsetMs\": 5}"])
    }

    func test_anEditNamesWhatChanged() throws {
        var edits = Edits()
        XCTAssertNil(edits.machine.timecodeInput)
        let outcome = try XCTUnwrap(edits.apply("edit clocks timecode.input \(ltc)").first)
        XCTAssertEqual(outcome.changes, [LibraryChange(object: "clocks", address: [:], paths: ["timecode.input"])])
        XCTAssertEqual(outcome.inverse, EditCommand(.clocks, .set(path: "timecode.input", value: .null)))
        XCTAssertEqual(edits.machine.timecodeInput, .ltc(device: "BlackHole2ch_UID", channel: 1))
        XCTAssertEqual(edits.apply("edit clocks timecode.input \(ltc)").first?.isNoop, true)
        XCTAssertEqual(edits.apply("edit clocks timecode.offsetMs 0").first?.isNoop, true)
        edits.apply("edit clocks timecode.input null")
        XCTAssertNil(edits.machine.timecodeInput)
        XCTAssertEqual(edits.machine.clocks, Clocks(), "nothing set is nothing written")
    }

    /// Spec 5 §7 — "Machine-level edits pass" on a `readOnlyMasters` machine, and the lock refuses them all.
    func test_itIsMachineLevel() {
        var edits = Edits(writable: false)
        edits.apply("edit clocks timecode.input \(ltc)")
        XCTAssertNotNil(edits.machine.timecodeInput)
        edits.machine.settings.operatorLock.enabled = true
        XCTAssertEqual(edits.refuse("edit clocks timecode.offsetMs 10")?.reason, .operatorLock)
    }

    func test_whatIsRefused() {
        var edits = Edits()
        let rows: [(String, RejectionReason)] = [
            ("edit clocks timecode.input {\"device\": \"BlackHole2ch_UID\", \"kind\": \"ltc\"}", .badValue),
            ("edit clocks timecode.input {\"channel\": 0, \"device\": \"BlackHole2ch_UID\", \"kind\": \"ltc\"}", .badValue),
            ("edit clocks timecode.input {\"channel\": 1, \"device\": \"\", \"kind\": \"ltc\"}", .badValue),
            ("edit clocks timecode.input {\"device\": \"\", \"kind\": \"mtc\"}", .badValue),
            ("edit clocks timecode.input {\"kind\": \"mtc\"}", .badValue),
            ("edit clocks timecode.input {\"kind\": \"artnet\"}", .badValue),
            ("edit clocks timecode.input \"BlackHole2ch_UID\"", .badValue),
            ("edit clocks timecode.offsetMs 1001", .badValue),
            ("edit clocks timecode.offsetMs -1001", .badValue),
            ("edit clocks timecode.offsetMs null", .badValue),
            ("edit clocks timecode.firstHour 24", .badValue),
            ("edit clocks timecode.firstHour null", .badValue),
            ("edit clocks unset timecode.input", .badValue),
            ("edit clocks clocks []", .readOnlyField),
            ("edit clocks kind \"x\"", .readOnlyField),
            ("edit clocks timecode.rate 25", .unknownPath),
            ("edit clocks timecodes.input null", .unknownPath),
        ]
        for (text, reason) in rows {
            XCTAssertEqual(edits.refuse(text)?.reason, reason, text)
        }
    }

    /// Spec 5 §4 — the text form and the object form.
    func test_itsTextAndObjectForms() throws {
        let text = "edit clocks timecode.offsetMs 50"
        let entry = try CommandText.parse(text).get()
        XCTAssertEqual(entry.command, .edit(EditCommand(.clocks, .set(path: "timecode.offsetMs", value: .number(50)))))
        XCTAssertEqual(CommandText.print(entry), text)
        XCTAssertEqual(try JSONCoding.encode(entry.command), .object([
            "cmd": .string("edit.set"), "object": .string("clocks"), "path": .string("timecode.offsetMs"), "value": .number(50),
        ]))
        XCTAssertEqual(try JSONCoding.decode(Command.self, from: JSONCoding.encode(entry.command)), entry.command)
    }

    // MARK: - The document

    private func read(_ json: String) throws -> Clocks {
        guard case .clocks(let clocks) = try Loader.document(path: "clocks.json", data: Data(json.utf8)).body else { throw XCTSkip("not clocks.json") }
        return clocks
    }

    /// Spec 12 §4's example, as it is written there.
    func test_theSpecsExampleReadsAndIsWrittenBackAsItIs() throws {
        let json = """
        { "app": "\(OCore.appVersion)", "clocks": [], "kind": "clocks", "schema": 1,
          "timecode": { "input": { "kind": "ltc", "device": "BlackHole2ch_UID", "channel": 1 }, "offsetMs": 0, "firstHour": 1 } }
        """
        let clocks = try read(json)
        XCTAssertEqual(clocks.timecode, TimecodeSettings(input: .ltc(device: "BlackHole2ch_UID", channel: 1)))
        XCTAssertEqual(Writer.tree(for: .clocks(clocks)), try JSONValue.parse(json))
    }

    func test_nothingIsWrittenUntilItIsSet() throws {
        let bare = "{ \"app\": \"\(OCore.appVersion)\", \"clocks\": [], \"kind\": \"clocks\", \"schema\": 1 }"
        XCTAssertEqual(try read(bare), Clocks())
        XCTAssertEqual(Writer.tree(for: .clocks(Clocks())), try JSONValue.parse(bare))
        let hour = Writer.tree(for: .clocks(Clocks(timecode: TimecodeSettings(firstHour: 2))))
        XCTAssertEqual(hour["timecode"], .object(["input": .null, "offsetMs": .number(0), "firstHour": .number(2)]), "then all three are")
    }

    /// Spec 1 §8 — "Unknown keys survive a round trip", and a kind of input a later version reads is kept and counts as none.
    func test_whatALaterVersionWroteIsKept() throws {
        let json = """
        { "app": "\(OCore.appVersion)", "clocks": [{ "future": true }], "kind": "clocks", "schema": 1, "other": 3,
          "timecode": { "input": { "kind": "artnet", "universe": 7 }, "offsetMs": 5, "firstHour": 1, "out": { "ltc": true } } }
        """
        let clocks = try read(json)
        XCTAssertEqual(Writer.tree(for: .clocks(clocks)), try JSONValue.parse(json))
        var machine = Machine()
        machine.clocks = clocks
        XCTAssertNil(machine.timecodeInput)
    }

    /// Spec 1 §8 — a document of the wrong shape leaves the previous good one in place and is named.
    func test_aBrokenOneKeepsThePreviousOne() throws {
        var (_, machine, _) = F.load()
        machine.clocks.timecode.input = .mtc(device: "7")
        var snapshot = Writer.snapshot(of: machine)
        snapshot.files["clocks.json"] = Data("{ \"app\": \"0\", \"clocks\": [], \"kind\": \"clocks\", \"schema\": 1, \"timecode\": { \"input\": \"LTC\" } }".utf8)
        let (loaded, report) = Loader.machine(from: snapshot, previous: machine)
        XCTAssertEqual(loaded.timecodeInput, .mtc(device: "7"))
        XCTAssertTrue(report.issues.contains { $0.file == "clocks.json" && $0.severity == .error })
    }

    func test_theDocumentsMeetTheirSchema() throws {
        let data = try XCTUnwrap(FileManager.default.contents(atPath: F.schemasRoot.appendingPathComponent("clocks.schema.json").path))
        let schema = try JSONValue.parse(data)
        for input in [nil, TimecodeInput.ltc(device: "UID", channel: 8), .mtc(device: "42")] {
            let tree = Writer.tree(for: .clocks(Clocks(timecode: TimecodeSettings(input: input, offsetMs: -20, firstHour: 0))))
            XCTAssertEqual(MiniSchema.validate(tree, against: schema), [])
        }
        let wrong = Writer.tree(for: .clocks(Clocks(timecode: TimecodeSettings(offsetMs: 2000, firstHour: 24))))
        XCTAssertEqual(MiniSchema.validate(wrong, against: schema).count, 2)
    }

    /// Spec 5 §2 — "The engine writes a changed document": the edit names `clocks.json`, and nothing else.
    func test_theChangedDocumentIsClocks() {
        var edits = Edits()
        let before = (library: edits.library, machine: edits.machine)
        edits.apply("edit clocks timecode.firstHour 9")
        XCTAssertEqual(DocumentChanges.between(before, (library: edits.library, machine: edits.machine)), [.clocks])
        XCTAssertFalse(DocumentRef.clocks.inLibrary)
        XCTAssertTrue(DocumentChanges.exists(.clocks, library: edits.library, machine: edits.machine))
    }
}
