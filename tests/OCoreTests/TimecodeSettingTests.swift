import XCTest
@testable import OCore

/// Spec 12 §4 and §6 — a file's `timecode`, on the item and on a write, a
/// list's and a playlist item's start: on disk, in text, over OSC, and the
/// edits. §11, "The format" — "§4's objects round-trip; none is written when
/// unset; ... text and object forms, `parse(print(x)) == x`; each bad value
/// refused with its code; `loop` with `follow` refused."
final class TimecodeSettingTests: XCTestCase {
    typealias F = FixtureLibrary
    static let ref = "sha256:" + String(repeating: "9f2c", count: 16)

    private func json(_ text: String) throws -> JSONValue { try JSONValue.parse(Data(text.utf8)) }
    private func label(_ text: String) -> TimecodeLabel { TimecodeLabel(text) ?? .zero }

    /// Each object of §4, as it is written there, with the value it reads as.
    private let objects: [(String, TimecodeSetting)] = [
        (#"{ "follow": "song", "offsetMs": 12000, "stop": "runOn", "runOnMs": 5000 }"#, TimecodeSetting(follow: .song(offsetMs: 12_000), stop: .runOn(ms: 5000))),
        (#"{ "follow": "at", "tc": "01:02:10:00", "stop": "freeze" }"#, TimecodeSetting(follow: .at(TimecodeStart(tc: "01:02:10:00")), stop: .freeze)),
        (#"{ "follow": "off" }"#, TimecodeSetting(follow: .off)),
        (#"{ "follow": "song" }"#, TimecodeSetting(follow: .song(offsetMs: 0))),
        (#"{ "stop": "play" }"#, TimecodeSetting(stop: .play)),
        (#"{ "follow": "at", "tc": "01:00:00:00", "rate": { "num": 30000, "den": 1001 }, "drop": true }"#,
         TimecodeSetting(follow: .at(TimecodeStart(tc: "01:00:00:00", rate: FrameRate(num: 30000, den: 1001), drop: true)))),
        (#"{ "follow": "song", "later": 1 }"#, TimecodeSetting(follow: .song(offsetMs: 0), extra: ["later": .number(1)])),
    ]

    // MARK: - On disk

    func test_theObjectsRoundTrip() throws {
        for (text, setting) in objects {
            let tree = try json(text)
            XCTAssertEqual(try JSONCoding.decode(TimecodeSetting.self, from: tree), setting, text)
            XCTAssertEqual(try JSONCoding.encode(setting), tree, text)
            XCTAssertNil(setting.problem, text)
        }
    }

    func test_whatIsNotOne() throws {
        for text in [#"{ "follow": "beat" }"#, #"{ "follow": "at" }"#, #"{ "follow": "song", "tc": "01:00:00:00" }"#, #"{ "follow": "off", "offsetMs": 5 }"#,
                     #"{ "offsetMs": 5 }"#, #"{ "stop": "runOn" }"#, #"{ "stop": "freeze", "runOnMs": 5000 }"#, #"{ "runOnMs": 5000 }"#, #"{ "stop": "wait" }"#,
                     #"{ "follow": "song", "drop": true }"#] {
            XCTAssertThrowsError(try JSONCoding.decode(TimecodeSetting.self, from: json(text)), text)
        }
        let bad: [TimecodeSetting] = [
            TimecodeSetting(), TimecodeSetting(follow: .song(offsetMs: -1)), TimecodeSetting(stop: .runOn(ms: 499)), TimecodeSetting(stop: .runOn(ms: 3_600_001)),
            TimecodeSetting(follow: .at(TimecodeStart(tc: "25:00:00:00"))),
            TimecodeSetting(follow: .at(TimecodeStart(tc: "01:00:00:00", rate: FrameRate(num: 60)))),
            TimecodeSetting(follow: .at(TimecodeStart(tc: "01:00:00:00", rate: FrameRate(num: 25), drop: true))),
            TimecodeSetting(follow: .at(TimecodeStart(tc: "01:00:00:00", drop: true))),
        ]
        for setting in bad { XCTAssertNotNil(setting.problem, "\(setting)") }
        for ms in [500, 3_600_000] { XCTAssertNil(TimecodeSetting(stop: .runOn(ms: ms)).problem) }
    }

    /// "none is written when unset": the fixture's documents, and what §4 puts in each kind of them and back.
    func test_itIsWrittenOnlyWhenSet() throws {
        XCTAssertNil(try JSONCoding.encode(MediaDefaults())["timecode"])
        XCTAssertNil(try JSONCoding.encode(MediaContent(ref: Self.ref))["timecode"])
        XCTAssertNil(try JSONCoding.encode(PlaylistItem.linked(list: 1, uuid: UUID()))["timecodeStart"])
        for (_, setting) in objects {
            let defaults = MediaDefaults(timecode: setting)
            XCTAssertEqual(try JSONCoding.decode(MediaDefaults.self, from: JSONCoding.encode(defaults)), defaults)
            let content = ContentExpression.media(MediaContent(ref: Self.ref, timecode: setting))
            XCTAssertEqual(try JSONCoding.decode(ContentExpression.self, from: JSONCoding.encode(content)), content)
        }
    }

    /// Spec 1 §2 — "`timeline` (null, or `{start}` ...; its other keys *reserved*)".
    func test_aListsStart() throws {
        var list = List(uuid: UUID(), number: 1, cues: [])
        XCTAssertNil(list.timecodeStart)
        list.timecodeStart = TimecodeStart(label("01:00:00:00"))
        XCTAssertEqual(list.timeline, try json(#"{ "start": { "tc": "01:00:00:00" } }"#))
        list.timecodeStart = nil
        XCTAssertEqual(list.timeline, .null)
        list.timeline = try json(#"{ "cues": [1], "start": { "tc": "02:00:00:00" } }"#)
        XCTAssertEqual(list.timecodeStart, TimecodeStart(tc: "02:00:00:00"))
        list.timecodeStart = nil
        XCTAssertEqual(list.timeline, try json(#"{ "cues": [1] }"#), "the reserved keys stay")
        list.timeline = try json(#"{ "start": 5 }"#)
        XCTAssertNil(list.timecodeStart, "what isn't a start is none")
    }

    /// Spec 1 §3 — an item's, kept through its uuid being given at load and back to the same bytes.
    func test_anItemsStart() throws {
        let text = #"{ "kind": "linked", "list": 42, "timecodeStart": { "tc": "03:00:00:00", "rate": { "num": 25, "den": 1 } } }"#
        let draft = try JSONCoding.decode(PlaylistItem.Draft.self, from: json(text))
        let item = try XCTUnwrap(PlaylistItem.assigningUuids(to: [draft], namespace: UUID()).items.first)
        XCTAssertEqual(item.timecodeStart, TimecodeStart(label("03:00:00:00"), typedAt: .fps25))
        XCTAssertEqual(try JSONCoding.encode(item)["timecodeStart"], try json(text)["timecodeStart"])
        XCTAssertEqual(try JSONCoding.decode(PlaylistItem.self, from: JSONCoding.encode(item)), item)
    }

    // MARK: - Text and OSC (Spec 2 §2, §4, §6)

    /// Spec 12 §6's own example, then each clause.
    func test_theWritesClauses() throws {
        let write = "channel 1 write media \(Self.ref)"
        let rows: [(String, TimecodeSetting?)] = [
            (write + " end hold timecode song offset 0:12 onstop runon 0:05", TimecodeSetting(follow: .song(offsetMs: 12_000), stop: .runOn(ms: 5000))),
            (write + " timecode song", TimecodeSetting(follow: .song(offsetMs: 0))),
            (write + " timecode song offset 1:02:03", TimecodeSetting(follow: .song(offsetMs: 3_723_000))),
            (write + " timecode at 01:02:10:00", TimecodeSetting(follow: .at(TimecodeStart(tc: "01:02:10:00")))),
            (write + " timecode at 01:02:10:00 rate 29.97df onstop freeze",
             TimecodeSetting(follow: .at(TimecodeStart(label("01:02:10:00"), typedAt: .fps2997Drop)), stop: .freeze)),
            (write + " timecode at 01:02:10:00 rate 25 onstop play", TimecodeSetting(follow: .at(TimecodeStart(label("01:02:10:00"), typedAt: .fps25)), stop: .play)),
            (write + " loop timecode off", TimecodeSetting(follow: .off)),
            (write + " onstop runon 0:00.5", TimecodeSetting(stop: .runOn(ms: 500))),
            (write + " in 0:02 timecode song gain -3 sync 40 transition 2 1.0 once", TimecodeSetting(follow: .song(offsetMs: 0))),
            (write + " end clear transition 2 5.0 offset 5.0 timecode song offset 0:01 onstop play", TimecodeSetting(follow: .song(offsetMs: 1000), stop: .play)),
        ]
        for (text, setting) in rows {
            let entry = try CommandText.parse(text).get()
            guard case .channelWrite(let parsed) = entry.command, case .media(let media) = parsed.content else { return XCTFail(text) }
            XCTAssertEqual(media.timecode, setting, text)
            XCTAssertEqual(CommandText.print(entry), text, "prints as it is written")
            XCTAssertEqual(try CommandText.parse(text.uppercased().replacingOccurrences(of: "SHA256", with: "sha256")).get(), entry, "any case")
            let message = try XCTUnwrap(OSCMapping.message(for: entry.command))
            XCTAssertEqual(message.address, "/o/channel/1/write")
            XCTAssertEqual(try OSCMapping.command(from: message).get(), entry.command, text)
            XCTAssertEqual(try JSONCoding.decode(Command.self, from: JSONCoding.encode(entry.command)), entry.command, text)
        }
        // Any order reads, and prints in the canonical one.
        let entry = try CommandText.parse(write + " onstop freeze gain -3 timecode song").get()
        XCTAssertEqual(CommandText.print(entry), write + " timecode song onstop freeze gain -3")
    }

    func test_whatDoesntParse() {
        let write = "channel 1 write media \(Self.ref) "
        for (tail, reason) in [("timecode", RejectionReason.missingArgument), ("timecode beat", .badArgument), ("timecode at", .missingArgument),
                               ("timecode at 01:02:10", .badArgument), ("timecode at 24:00:00:00", .badArgument), ("timecode at 01:00:00:00 rate 60", .badArgument),
                               ("timecode song offset", .missingArgument), ("timecode song offset x", .badArgument), ("timecode song timecode off", .duplicateOption),
                               ("onstop", .missingArgument), ("onstop wait", .badArgument), ("onstop runon", .missingArgument), ("onstop play onstop play", .duplicateOption),
                               ("timecode off offset 0:05", .unexpectedToken)] {
            guard case .failure(let rejection) = CommandText.parse(write + tail) else { XCTFail("\(tail) parsed"); continue }
            XCTAssertEqual(rejection.reason, reason, tail)
        }
    }

    // MARK: - Validation (Spec 2 §8)

    /// Row 47 — "`channel 1 write media A loop timecode song` | Rejected `badValue`; nothing changes", and the rest of §4's bad values.
    func test_row47_whatIsRefused() throws {
        let (library, machine, _) = F.load()
        let media = try XCTUnwrap(library.mediaIndex.entries.first { $0.kind == .video }).id
        let context = ValidationContext(library: library, machine: machine, state: nil, source: CommandSource(kind: .ui))
        func reason(_ content: MediaContent) -> RejectionReason? {
            CommandValidator.validate(.channelWrite(ChannelWrite(channel: .number(1), content: .media(content))), context: context)?.reason
        }
        let song = TimecodeFollow.song(offsetMs: 0)
        XCTAssertEqual(reason(MediaContent(ref: media, loop: true, timecode: TimecodeSetting(follow: song))), .badValue)
        XCTAssertEqual(reason(MediaContent(ref: media, loop: true, timecode: TimecodeSetting(follow: .at(TimecodeStart(tc: "01:00:00:00"))))), .badValue)
        XCTAssertNil(reason(MediaContent(ref: media, loop: true, timecode: TimecodeSetting(follow: .off))), "off follows nothing")
        XCTAssertNil(reason(MediaContent(ref: media, loop: true, timecode: TimecodeSetting(stop: .freeze))))
        XCTAssertEqual(reason(MediaContent(ref: media, timecode: TimecodeSetting(follow: .song(offsetMs: -1)))), .badValue)
        XCTAssertEqual(reason(MediaContent(ref: media, timecode: TimecodeSetting(stop: .runOn(ms: 100)))), .badValue)
        XCTAssertEqual(reason(MediaContent(ref: media, timecode: TimecodeSetting(follow: .at(TimecodeStart(tc: "01:00:00:99"))))), .badValue)
        XCTAssertEqual(reason(MediaContent(ref: media, timecode: TimecodeSetting())), .badValue, "it says something")
        XCTAssertNil(reason(MediaContent(ref: media, timecode: TimecodeSetting(follow: song, stop: .play))))
    }

    /// The rule Specs 12 and 13 share — "Stills, text, audio sets and missing files don't follow" (Spec 12 §5): a write of a
    /// set takes no timecode, `badValue` (Spec 13 §9), whatever part of it is said; its own sound follows by itself.
    func test_aWriteOfAnAudioSetTakesNoTimecode() {
        let (library, machine) = AudioSetSample.roots()
        let context = ValidationContext(library: library, machine: machine, state: nil, source: CommandSource(kind: .ui))
        func reason(_ ref: String, _ timecode: TimecodeSetting?) -> RejectionReason? {
            CommandValidator.validate(.channelWrite(ChannelWrite(channel: .number(1), content: .media(MediaContent(ref: ref, timecode: timecode)))), context: context)?.reason
        }
        for setting in [TimecodeSetting(follow: .song(offsetMs: 0)), TimecodeSetting(follow: .off), TimecodeSetting(stop: .freeze)] {
            XCTAssertEqual(reason(AudioSetSample.walkIn, setting), .badValue)
            XCTAssertNil(reason(AudioSetSample.songs[0], setting))
        }
        XCTAssertNil(reason(AudioSetSample.walkIn, nil))
    }

    // MARK: - Edits (Spec 12 §6)

    private func media(_ edits: Edits, _ kind: MediaKind = .video) throws -> String {
        try XCTUnwrap(edits.library.mediaIndex.entries.first { $0.kind == kind && !$0.isDeleted }).id
    }

    func test_theEditsRoundTrip() throws {
        let edits = Edits()
        let media = try media(edits), sunday = edits.sunday
        let item = try XCTUnwrap(sunday.items.first { if case .linked = $0.kind { return true } else { return false } }).uuid.uuidString.lowercased()
        let playlist = sunday.uuid.uuidString.lowercased()
        assertRoundTrip([#"edit media \#(media) defaults.timecode {"follow": "song", "offsetMs": 12000, "stop": "runOn", "runOnMs": 5000}"#])
        assertRoundTrip([#"edit media \#(media) defaults.timecode {"follow": "at", "tc": "01:02:10:00"}"#, "edit media \(media) unset defaults.timecode"])
        assertRoundTrip([#"edit list 42 timeline.start {"tc": "01:00:00:00"}"#])
        assertRoundTrip([#"edit list 42 timeline.start {"drop": true, "rate": {"den": 1001, "num": 30000}, "tc": "01:00:00:00"}"#, "edit list 42 timeline.start null"])
        assertRoundTrip([#"edit playlist \#(playlist) item \#(item) timecodeStart {"tc": "03:00:00:00"}"#])
        assertRoundTrip([#"edit playlist \#(playlist) item \#(item) timecodeStart {"tc": "03:00:00:00"}"#, "edit playlist \(playlist) item \(item) timecodeStart null"])
    }

    func test_whatTheEditsRefuse() throws {
        var edits = Edits()
        let media = try media(edits), sunday = edits.sunday, playlist = sunday.uuid.uuidString.lowercased()
        let header = try XCTUnwrap(sunday.items.first { if case .header = $0.kind { return true } else { return false } }).uuid.uuidString.lowercased()
        let linked = try XCTUnwrap(sunday.items.first { if case .linked = $0.kind { return true } else { return false } }).uuid.uuidString.lowercased()
        let rows: [(String, RejectionReason)] = [
            (#"edit media \#(media) defaults.timecode {}"#, .badValue),
            (#"edit media \#(media) defaults.timecode "song""#, .badValue),
            (#"edit media \#(media) defaults.timecode {"follow": "beat"}"#, .badValue),
            (#"edit media \#(media) defaults.timecode {"follow": "at", "tc": "24:00:00:00"}"#, .badValue),
            (#"edit media \#(media) defaults.timecode {"stop": "runOn", "runOnMs": 10}"#, .badValue),
            (#"edit list 42 timeline.start {"tc": "1:00"}"#, .badValue),
            (#"edit list 42 timeline.start "01:00:00:00""#, .badValue),
            (#"edit list 42 timeline {"start": null}"#, .notInV1),
            (#"edit list 42 timeline.cues []"#, .notInV1),
            (#"edit playlist \#(playlist) item \#(linked) timecodeStart {"tc": "01:00:00:00", "rate": {"num": 60, "den": 1}}"#, .badValue),
            (#"edit playlist \#(playlist) item \#(linked) unset timecodeStart"#, .badValue),
            (#"edit playlist \#(playlist) item \#(header) timecodeStart {"tc": "01:00:00:00"}"#, .unknownPath),
            (#"edit playlist \#(playlist) insert items 0 {"kind": "header", "label": "Hi", "timecodeStart": {"tc": "01:00:00:00"}}"#, .badValue),
            (#"edit playlist \#(playlist) insert items 0 {"kind": "linked", "list": 42, "timecodeStart": {"tc": "soon"}}"#, .badValue),
            (#"edit list create {"title": "New", "timeline": {"start": {"tc": "soon"}}}"#, .badValue),
        ]
        for (text, reason) in rows { XCTAssertEqual(edits.refuse(text)?.reason, reason, text) }
    }

    /// Spec 7 §3 — "`duplicate` and `archive` copy it, as they do every field of an item"; a delete's undo too.
    func test_copiesKeepAnItemsStart() throws {
        var edits = Edits()
        let sunday = edits.sunday, playlist = sunday.uuid.uuidString.lowercased()
        let index = try XCTUnwrap(sunday.items.firstIndex { if case .linked = $0.kind { return true } else { return false } })
        let start = TimecodeStart(tc: "03:00:00:00")
        edits.apply(#"edit playlist \#(playlist) item \#(sunday.items[index].uuid.uuidString.lowercased()) timecodeStart {"tc": "03:00:00:00"}"#)
        edits.apply(#"edit playlist \#(playlist) duplicate "Copy""#)
        XCTAssertEqual(edits.machine.playlist(titled: "Copy")?.items[index].timecodeStart, start)
        edits.apply(#"edit playlist \#(playlist) archive "Kept""#)
        XCTAssertEqual(edits.machine.playlist(titled: "Kept")?.items[index].timecodeStart, start)
        edits.undo(edits.apply("edit playlist \(playlist) delete"))
        XCTAssertEqual(edits.machine.playlist(titled: "Sunday")?.items[index].timecodeStart, start)
    }

    /// Spec 8 §5 — "on a still it is kept and does nothing; and an item that has one counts as set up when `media
    /// replace` decides whose defaults the new item keeps".
    func test_onAStillItIsKept() throws {
        var edits = Edits()
        let still = try media(edits, .image)
        edits.apply(#"edit media \#(still) defaults.timecode {"follow": "song"}"#)
        XCTAssertNotEqual(edits.library.mediaIndex.entries.first { $0.id == still }?.defaults, MediaDefaults())
    }

    // MARK: - The schemas

    func test_theDocumentsMeetTheirSchemas() throws {
        var edits = Edits()
        let media = try media(edits), sunday = edits.sunday, playlist = sunday.uuid.uuidString.lowercased()
        let linked = try XCTUnwrap(sunday.items.first { if case .linked = $0.kind { return true } else { return false } }).uuid.uuidString.lowercased()
        edits.apply(#"edit media \#(media) defaults.timecode {"follow": "at", "tc": "01:00:00:00", "rate": {"num": 25, "den": 1}, "stop": "runOn", "runOnMs": 5000}"#)
        edits.apply(#"edit list 42 timeline.start {"tc": "01:00:00:00"}"#)
        edits.apply(#"edit playlist \#(playlist) item \#(linked) timecodeStart {"tc": "01:00:00:00"}"#)
        func check(_ document: Document, breaking: (JSONValue) -> JSONValue) throws {
            let url = F.schemasRoot.appendingPathComponent(document.kind.fileStem + ".schema.json")
            let schema = try JSONValue.parse(try XCTUnwrap(FileManager.default.contents(atPath: url.path)))
            let tree = Writer.tree(for: document)
            XCTAssertEqual(MiniSchema.validate(tree, against: schema), [], "\(document.kind)")
            XCTAssertNotEqual(MiniSchema.validate(breaking(tree), against: schema), [], "\(document.kind), broken")
        }
        func broken(_ tree: JSONValue) -> JSONValue {
            (try? JSONValue.parse(Data(JSONCanonical.line(tree).replacingOccurrences(of: "01:00:00:00", with: "1 o'clock").utf8))) ?? .null
        }
        try check(.mediaIndex(edits.library.mediaIndex), breaking: broken)
        try check(.list(try XCTUnwrap(edits.list(42))), breaking: broken)
        try check(.playlist(edits.sunday), breaking: broken)
    }
}
