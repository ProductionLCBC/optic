import XCTest
import OCore
@testable import OApp

/// Spec 12 §4 and §7 — where a playlist's songs start in timecode: the rows that say it, and Timecode Start…, which sets
/// one on an item or a list.
@MainActor
final class SongStartsTests: XCTestCase {
    override func setUp() async throws {
        try await MainActor.run { try CatalogFile.install() }
    }

    private let great = "4d4d0000-0000-4000-8000-000000000002"

    private func playlist() throws -> Playlist { try XCTUnwrap(try Recorded.catalog().playlist(uuid: Recorded.sunday)).playlist }

    /// Spec 10 §3's own answer, and an item whose list is missing.
    private func answer(_ item: String, typed: Bool = false) -> [String: JSONValue] {
        ["starts": .array([
            .object(["item": .string(item), "uses": .bool(true), "start": .object(["tc": .string(typed ? "03:00:00:00" : "02:00:00:00")]),
                     "from": .string(typed ? "item" : "place"), "list": .null, "hour": .number(2)]),
            .object(["item": .string("gone"), "uses": .bool(false)]),
        ])]
    }

    func test_theAnswerIsReadByItem() throws {
        let songs = SongStart.all(answer: answer("a"))
        XCTAssertEqual(songs["a"], SongStart(uses: true, start: TimecodeStart(tc: "02:00:00:00"), hour: 2))
        XCTAssertEqual(songs["gone"], SongStart(uses: false))
        XCTAssertEqual(SongStart.all(answer: [:]), [:])
        // As the engine itself answers (`EngineContractTests` records it): every item but the headers, in order.
        let recorded = SongStart.all(answer: try RecordedAPI.load("timecodeStarts"))
        let songs42 = try playlist().items.filter { if case .header = $0.kind { return false } else { return true } }
        XCTAssertEqual(Set(recorded.keys), Set(songs42.map { $0.uuid.uuidString.lowercased() }))
        XCTAssertEqual(recorded[songs42[0].uuid.uuidString.lowercased()]?.start?.tc, "01:00:00:00")
    }

    /// "A playlist item whose song uses timecode shows its start, dim, at its row's right."
    func test_aRowShowsItsStartWhenItsSongUsesTimecode() throws {
        let items = try playlist().items.map { $0.uuid.uuidString.lowercased() }
        let starts = [Recorded.sunday: [items[1]: SongStart(uses: true, start: TimecodeStart(tc: "01:00:00:00"), hour: 1),
                                        items[2]: SongStart(uses: false, start: TimecodeStart(tc: "02:00:00:00"), hour: 2)]]
        let rows = PlaylistTree.rows(catalog: try Recorded.catalog(), live: LiveStatus(), expanded: [Recorded.sunday], shown: nil, showArchived: false,
                                     starts: starts)
        XCTAssertEqual(rows.map(\.start), [nil, nil, nil, "01:00:00:00", nil, nil, nil])
    }

    // MARK: - The form

    private func form(own: TimecodeStart? = nil, _ otherwise: SongStartForm.Otherwise = .hour(2), typed: String? = nil) throws -> SongStartForm {
        let playlist = try playlist()
        var form = SongStartForm(place: .item(playlist.items[1].uuid, playlist: playlist.uuid), own: own, otherwise: otherwise)
        if let typed { form.typed = typed }
        return form
    }

    private func sent(_ sending: Sending?) -> [String] { sending?.commands.compactMap(CommandText.print) ?? [] }

    func test_theFieldsPlaceholderIsWhatItWouldBeOtherwise() {
        XCTAssertEqual(TimecodeWording.placeholder(.hour(2)), "Hour 2, by its place")
        XCTAssertEqual(TimecodeWording.placeholder(.songsOwn(TimecodeStart(tc: "05:00:00:00"))), "05:00:00:00, the song’s own")
        XCTAssertEqual(TimecodeWording.placeholder(.place), "By its place in a playlist")
    }

    func test_theLineUnderATypedStart() throws {
        XCTAssertNil(TimecodeWording.line(try form()), "nothing typed: the placeholder says it")
        XCTAssertEqual(TimecodeWording.line(try form(typed: "03:00:00:00")), "Without it: hour 2, by its place")
        XCTAssertEqual(TimecodeWording.line(try form(.songsOwn(TimecodeStart(tc: "05:00:00:00")), typed: "3:0:0:0")), "Without it: 05:00:00:00, the song’s own")
        XCTAssertEqual(TimecodeWording.line(try form(.place, typed: "03:00:00:00")), "Without it: by its place in a playlist")
        for wrong in ["3:00", "03:00:00", "24:00:00:00", "03:00:00:30", "three"] {
            let form = try form(typed: wrong)
            XCTAssertTrue(form.isWrong, wrong)
            XCTAssertEqual(TimecodeWording.line(form), "Write it as 03:00:00:00", wrong)
            XCTAssertNil(form.set(comingIn: nil), wrong)
        }
    }

    func test_whatSetAndClearSend() throws {
        let own = TimecodeStart(tc: "03:00:00:00", rate: FrameRate(num: 30000, den: 1001), drop: true)
        let place = "edit playlist b1a70000-0000-4000-8000-000000000001 item \(try playlist().items[1].uuid.uuidString.lowercased()) timecodeStart"
        XCTAssertEqual(sent(try form(typed: " 3:0:0:0 ").set(comingIn: nil)), ["\(place) { \"tc\": \"03:00:00:00\" }"])
        XCTAssertEqual(sent(try form(typed: "03:00:00:00").set(comingIn: .fps25)), ["\(place) { \"rate\": { \"den\": 1, \"num\": 25 }, \"tc\": \"03:00:00:00\" }"],
                       "the rate being read when it was typed (§4)")
        XCTAssertNil(try form().set(comingIn: nil), "nothing typed and none set")
        XCTAssertNil(try form().clear())
        XCTAssertEqual(sent(try form(own: own).clear()), ["\(place) null"])
        XCTAssertEqual(sent(try form(own: own, typed: "").set(comingIn: nil)), ["\(place) null"], "emptied")
        XCTAssertNil(try form(own: own).set(comingIn: nil), "unchanged")
        XCTAssertNil(try form(own: own).set(comingIn: .fps2997Drop), "unchanged, at the rate it was typed at")
        XCTAssertEqual(sent(try form(own: own).set(comingIn: .fps25)).count, 1, "Set at another rate puts right a start typed at the wrong one")
        let list = SongStartForm(place: .list(uuid: Recorded.list42, number: 42), own: own, otherwise: .place)
        XCTAssertEqual(sent(list.clear()), ["edit list 42 timeline.start null"])
    }

    // MARK: - Opening it

    func test_anItemsFormAsksTheEngineWhatItsStartWouldBe() throws {
        let rig = try ShowModelTests.Rig()
        var answers: [(Reply?) -> Void] = []
        rig.model.transmit = { request, answer in
            rig.sent.append(request)
            answers.append(answer)
        }
        let item = try playlist().items[1].uuid.uuidString.lowercased()
        var shown: SongStartForm?
        rig.model.timecodeStart(item: item, in: Recorded.sunday) { shown = $0 }
        XCTAssertEqual(rig.sent.last, .query("timecodeStarts", ["playlist": .string(Recorded.sunday)]))
        XCTAssertNil(shown)
        answers.last?(.answer(answer(item)))
        XCTAssertEqual(shown?.otherwise, .hour(2))
        XCTAssertNil(shown?.own)
        var form = try XCTUnwrap(shown)
        form.typed = "03:00:00:00"
        XCTAssertNil(rig.model.set(form.set(comingIn: nil), for: form.place))
        XCTAssertEqual(rig.sent.last?.fields["source"], .string("ui"))
        XCTAssertEqual(rig.sent.last?.type, "command")
    }

    func test_aListsFormReadsTheListTheAppHoldsOrAsksForIt() throws {
        let rig = try ShowModelTests.Rig()
        rig.model.transmit = { request, _ in rig.sent.append(request) }
        var shown: SongStartForm?
        rig.model.timecodeStart(list: Recorded.list42) { shown = $0 }
        XCTAssertEqual(shown, SongStartForm(place: .list(uuid: Recorded.list42, number: 42), own: nil, otherwise: .place), "held: nothing is asked")
        XCTAssertTrue(rig.sent.isEmpty)
        rig.store.drop(list: Recorded.list42)
        rig.model.timecodeStart(list: Recorded.list42) { _ in }
        XCTAssertEqual(rig.sent.last, .query("list", ["listUuid": .string(Recorded.list42)]))
    }
}

/// Spec 12 §7 and Spec 10 §3 — the session asks for the open playlists' songs' starts, and again after a library change.
@MainActor
final class SongStartsSessionTests: XCTestCase {
    func test_itAsksForAnOpenPlaylistAndAgainAfterEachLibraryEvent() throws {
        let transport = FakeTransport(), store = ShowStore()
        let link = EngineLink(transport: transport)
        let session = EngineSession(link: link, hello: .test(), store: store, clock: ManualClock())
        link.start { incoming in immediateHop { session.receive(incoming) } }
        session.start()
        transport.engineAnswers(transport.id(of: "query", what: "state"), try RecordedAPI.load("state"))
        transport.engineAnswers(transport.id(of: "query", what: "catalog"), try RecordedAPI.load("catalog"))
        var told: [Set<StoreChange>] = []
        store.observe { told.append($0) }
        func asked() -> Int { transport.queries.filter { $0 == "timecodeStarts" }.count }

        session.hold(startsOf: [Recorded.sunday])
        XCTAssertEqual(asked(), 1)
        XCTAssertEqual(transport.sent.last?["playlist"], .string(Recorded.sunday))
        let starts: [String: JSONValue] = ["starts": .array([.object(["item": .string("a"), "uses": .bool(true), "start": .object(["tc": .string("01:00:00:00")])])])]
        transport.engineAnswers(transport.id(of: "query", what: "timecodeStarts"), starts)
        XCTAssertEqual(store.songStarts[Recorded.sunday]?["a"]?.start?.tc, "01:00:00:00")
        XCTAssertEqual(told, [[.songStarts]])

        // Any library event may move a start: a song added, a list's edit, the first hour.
        transport.engineSends(["type": .string("event"), "topic": .string("library"), "rev": .number(900), "cause": .string("edit"), "changed": .array([])])
        XCTAssertEqual(asked(), 2)
        transport.engineAnswers(transport.id(of: "query", what: "timecodeStarts"), starts)
        XCTAssertEqual(told.filter { $0.contains(.songStarts) }.count, 1, "the same starts change nothing")

        session.hold(startsOf: [])
        XCTAssertNil(store.songStarts[Recorded.sunday], "closed")
    }
}
