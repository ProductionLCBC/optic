import XCTest
@testable import OCore

/// Spec 3 §9, rows 39 to 51 — how a file follows timecode, "through the
/// projection and the runner alike" (the area's plan): a fired cue's writes are
/// worked out whole for the state and one at a time for what the engine acts
/// on, and both must start a file by the song being fired.
final class TimecodeProjectionTests: XCTestCase {
    typealias F = Fixtures

    private static let song = TimecodeSetting(follow: .song(offsetMs: 0))

    private static func write(_ ref: String, _ timecode: TimecodeSetting? = song, loop: Bool = false) -> Command {
        .channelWrite(ChannelWrite(channel: .number(1), content: .media(MediaContent(ref: ref, loop: loop, timecode: timecode))))
    }

    private static func list(_ number: Int, _ commands: [Command], start: String? = nil) -> List {
        var list = List(uuid: F.listUuid(number), number: number, title: "Song \(number)", cues: [
            F.cue(list: number, 1, commands: commands), F.cue(list: number, 2, commands: [F.write(2, text: "words")]),
        ])
        list.timecodeStart = start.map { TimecodeStart(tc: $0) }
        return list
    }

    /// Row 39's show: song 1 and song 2, both using timecode, two items of a playlist, the pointer on song 1.
    private struct Show {
        var library = F.library
        var machine = F.machine
        var state: ShowState

        init(items: [PlaylistItem], lists: [List], firstHour: Int = 1, input: TimecodeInput? = .ltc(device: "BlackHole2ch_UID", channel: 1)) {
            library.lists = lists
            machine.playlists = [Playlist(uuid: F.playlistUuid, title: "Sunday", items: items)]
            machine.clocks.timecode = TimecodeSettings(input: input, firstHour: firstHour)
            state = ShowState.fresh(library: library, machine: machine)
            state = project(state, [.playlistLoad(title: "Sunday")], context: ProjectionContext(frame: 1, library: library, machine: machine, source: CommandSource(kind: .ui))).0
        }

        static func two(start2: String? = nil, itemStart2: String? = nil) -> Show {
            var second = PlaylistItem.linked(list: 12, listUuid: F.listUuid(12), uuid: F.itemUuid(2))
            second.timecodeStart = itemStart2.map { TimecodeStart(tc: $0) }
            return Show(items: [.linked(list: 11, listUuid: F.listUuid(11), uuid: F.itemUuid(1)), second],
                        lists: [TimecodeProjectionTests.list(11, [TimecodeProjectionTests.write(F.mediaB)]),
                                TimecodeProjectionTests.list(12, [TimecodeProjectionTests.write(F.mediaA, TimecodeSetting(follow: .song(offsetMs: 12_000)))], start: start2)])
        }

        /// Runs the commands both ways, checks they agree, and keeps the state: the effects the engine would act on.
        @discardableResult
        mutating func run(_ commands: Command..., file: StaticString = #filePath, line: UInt = #line) -> [Effect] {
            let context = ProjectionContext(frame: 100, library: library, machine: machine, source: CommandSource(kind: .ui))
            let (projected, _) = project(state, commands, context: context)
            let group = CommandGroup(id: GroupID("g"), source: CommandSource(kind: .ui), commands: commands.map { GuardedCommand($0) })
            guard case .success(let outcome) = CommandRunner.run(group, state: state, context: context, validate: false) else {
                XCTFail("the run was refused", file: file, line: line)
                return []
            }
            XCTAssertEqual(outcome.state, projected, "the projection and the runner", file: file, line: line)
            let effects = outcome.executed.flatMap(\.effects)
            // What the engine acts on is the write's own effect: it carries the start the state has.
            var last: [Int: MediaInstance] = [:]
            for effect in effects { if case .transition(let t) = effect { last[t.channel] = t.to.media } }
            for (channel, written) in last {
                guard let now = projected.channels[channel]?.content.media, written.ref == now.ref else { continue }
                XCTAssertEqual(written.timecode?.start, now.timecode?.start, "the effect's start and the state's", file: file, line: line)
            }
            state = projected
            return effects
        }

        var media: MediaInstance? { state.channels[1]?.content.media }
        var start: String? { media?.timecode?.start.tc }
    }

    private static let fire1 = Command.itemCue(item: 1, cue: 1)

    // MARK: - Starts

    /// Row 39 — "A's `timecode`: start 02:00:00:00, `offsetMs` 12000, stop `play`, `released` false".
    func test_row39_theSecondSongStartsAtTheSecondHour() {
        var show = Show.two()
        show.run(Self.fire1)
        XCTAssertEqual(show.start, "01:00:00:00", "a song's first cue takes its own song's start")
        show.run(.itemCue(item: 2, cue: 1))
        XCTAssertEqual(show.media?.timecode, MediaTimecode(start: TimecodeStart(tc: "02:00:00:00"), offsetMs: 12_000, stop: .play, released: false))
    }

    /// The same by `next`, which crosses from one song into the other.
    func test_nextIntoASongTakesItsStart() {
        var show = Show.two()
        show.run(Self.fire1)
        show.run(.next)
        show.run(.next)
        XCTAssertEqual(show.start, "02:00:00:00")
    }

    /// Row 40 — the item's start, then the list's.
    func test_row40_theItemsStartThenTheLists() {
        var show = Show.two(start2: "03:00:00:00", itemStart2: "05:00:00:00")
        show.run(Self.fire1, .itemCue(item: 2, cue: 1))
        XCTAssertEqual(show.start, "05:00:00:00")
        show = Show.two(start2: "03:00:00:00")
        show.run(Self.fire1, .itemCue(item: 2, cue: 1))
        XCTAssertEqual(show.start, "03:00:00:00")
        show = Show.two(start2: "03:00:00:00", itemStart2: "soon")
        show.run(.itemCue(item: 2, cue: 1))
        XCTAssertEqual(show.start, "03:00:00:00", "what isn't a timecode is no start")
    }

    /// Row 41 — "with a header, a missing list and a song that uses no timecode between the two, and song 1's start typed".
    func test_row41_whatCountsAsASlot() {
        var first = PlaylistItem.linked(list: 11, listUuid: F.listUuid(11), uuid: F.itemUuid(1))
        first.timecodeStart = TimecodeStart(tc: "09:00:00:00")
        var show = Show(items: [first, .header(label: "Welcome", uuid: F.itemUuid(3)), .linked(list: 99, listUuid: F.listUuid(99), uuid: F.itemUuid(4)),
                                .linked(list: 13, listUuid: F.listUuid(13), uuid: F.itemUuid(5)),
                                .linked(list: 12, listUuid: F.listUuid(12), uuid: F.itemUuid(2))],
                        lists: [Self.list(11, [Self.write(F.mediaB)]), Self.list(12, [Self.write(F.mediaA)]), Self.list(13, [F.write(1, media: F.mediaC)])])
        show.run(.itemCue(item: 5, cue: 1))
        XCTAssertEqual(show.start, "02:00:00:00")
    }

    /// Row 42 — "`firstHour` 10, nothing live": the playlist's first song, "then song 1 from the library".
    func test_row42_anotherFirstHour() {
        var show = Show.two()
        show.machine.clocks.timecode.firstHour = 10
        show.run(.playlistLoad(title: "Sunday"), .next)
        XCTAssertEqual(show.start, "10:00:00:00")
        show.run(.listCue(list: 11, cue: 1))
        XCTAssertEqual(show.start, "10:00:00:00")
        show.run(.listCue(list: 12, cue: 1))
        XCTAssertEqual(show.start, "10:00:00:00", "a list fired from the library has no slot")
    }

    /// Spec 12 §4 — "hour 0 after 23".
    func test_hoursPastTwentyThree() {
        var show = Show.two()
        show.machine.clocks.timecode.firstHour = 23
        show.run(.itemCue(item: 2, cue: 1))
        XCTAssertEqual(show.start, "00:00:00:00")
    }

    /// Row 43 — "Song 2's start edited | A's start unchanged".
    func test_row43_anEditMovesNothingLive() {
        var show = Show.two()
        show.run(.itemCue(item: 2, cue: 1))
        show.machine.playlists[0].items[1].timecodeStart = TimecodeStart(tc: "07:00:00:00")
        show.run(.channelGain(channel: .number(1), db: -6))
        XCTAssertEqual(show.start, "02:00:00:00")
    }

    /// Spec 12 §4 — "A write that isn't a cue's ... takes the live song's start, or the first hour with none."
    func test_aWriteNoCueMakes() {
        var show = Show.two()
        show.run(Self.write(F.mediaC))
        XCTAssertEqual(show.start, "01:00:00:00")
        show.run(.itemCue(item: 2, cue: 2))
        show.run(Self.write(F.mediaC))
        XCTAssertEqual(show.start, "02:00:00:00", "song 2 is live")
        show.machine.playlists[0].items[1].timecodeStart = TimecodeStart(tc: "07:00:00:00")
        show.run(Self.write(F.mediaC))
        XCTAssertEqual(show.start, "07:00:00:00")
    }

    /// Adam, 2026-12-23 — "A macro a cue runs counts as the cue's own writes when songs are given their hours", its write's start too.
    func test_aMacroACueRuns() {
        var show = Show.two()
        show.library.macros = [Macro(number: 5, commands: [GuardedCommand(Self.write(F.mediaB))]), Macro(number: 6, commands: [GuardedCommand(.macro(5))])]
        show.library.lists[0] = Self.list(11, [.macro(6)])
        show.run(.itemCue(item: 2, cue: 1))
        XCTAssertEqual(show.start, "02:00:00:00", "song 1 uses timecode through its macros")
        show.library.lists[1] = Self.list(12, [.macro(6)])
        show.run(Self.fire1, .itemCue(item: 2, cue: 1))
        XCTAssertEqual(show.media?.ref, F.mediaB)
        XCTAssertEqual(show.start, "02:00:00:00")
        // A macro that calls itself is refused elsewhere; counting stops at the levels there are.
        show.library.macros = [Macro(number: 6, commands: [GuardedCommand(.macro(6))])]
        XCTAssertFalse(TimecodeSongs(library: show.library, machine: show.machine).usesTimecode(show.library.lists[0]))
    }

    /// Spec 7 §4 — the item gone from the playlist while its song runs on: the song keeps the hour of its place.
    func test_aGoneItemsSongKeepsItsPlace() {
        var show = Show.two()
        show.run(.itemCue(item: 2, cue: 2))
        let kept = KeptCopies().refreshed(for: show.state.pointer, library: show.library, machine: show.machine)
        show.machine.playlists[0].items.remove(at: 1)
        var context = ProjectionContext(frame: 1, library: show.library, machine: show.machine, source: CommandSource(kind: .ui))
        context.kept = kept
        for commands in [[Command.cue(1)], [Self.write(F.mediaC)]] {
            let (state, _) = project(show.state, commands, context: context)
            XCTAssertEqual(state.channels[1]?.content.media?.timecode?.start.tc, "02:00:00:00")
        }
    }

    /// Spec 10 §3, `timecodeStarts` — each song of a playlist: whether it uses timecode, its start, and where that comes from.
    func test_theSongsOfAPlaylist() {
        var second = PlaylistItem.linked(list: 12, listUuid: F.listUuid(12), uuid: F.itemUuid(2))
        second.timecodeStart = TimecodeStart(tc: "05:00:00:00")
        let show = Show(items: [.header(label: "Welcome", uuid: F.itemUuid(6)), .linked(list: 13, listUuid: F.listUuid(13), uuid: F.itemUuid(3)),
                                .linked(list: 11, listUuid: F.listUuid(11), uuid: F.itemUuid(1)), .linked(list: 99, listUuid: F.listUuid(99), uuid: F.itemUuid(4)), second],
                        lists: [Self.list(11, [Self.write(F.mediaB)]), Self.list(12, [Self.write(F.mediaA)], start: "03:00:00:00"), Self.list(13, [])])
        let songs = TimecodeSongs(library: show.library, machine: show.machine).songs(of: show.machine.playlists[0])
        XCTAssertEqual(songs, [
            TimecodeSongs.Song(item: F.itemUuid(3), uses: false, start: TimecodeStart(tc: "01:00:00:00"), from: .place, list: nil, hour: 1),
            TimecodeSongs.Song(item: F.itemUuid(1), uses: true, start: TimecodeStart(tc: "01:00:00:00"), from: .place, list: nil, hour: 1),
            TimecodeSongs.Song(item: F.itemUuid(4), uses: false),
            TimecodeSongs.Song(item: F.itemUuid(2), uses: true, start: TimecodeStart(tc: "05:00:00:00"), from: .item, list: TimecodeStart(tc: "03:00:00:00"), hour: 2),
        ])
    }

    // MARK: - A long Sunday

    /// Twenty-five songs of forty cues, a headerless playlist of them, and a pool of eight hundred items: the last song's
    /// first cue is the next one.
    private static func longSunday(thatFollow: Int) -> Show {
        let lists = (0..<25).map { n in
            var list = List(uuid: F.listUuid(100 + n), number: 100 + n, title: "Song \(n)", cues: (0..<40).map { cue in
                F.cue(list: 100 + n, cue + 1, commands: [cue == 39 && n < thatFollow ? write(F.mediaB) : F.write(1, media: F.mediaC),
                                                         F.write(2, text: "Line \(cue)")])
            })
            if n == 24 { list.cues[0].commands = [GuardedCommand(write(F.mediaA))] }
            return list
        }
        var show = Show(items: (0..<25).map { .linked(list: 100 + $0, listUuid: F.listUuid(100 + $0), uuid: F.itemUuid($0 + 1)) }, lists: lists)
        show.library.mediaIndex.entries = ((0..<800).map { "sha256:" + String(repeating: "0", count: 60) + String(format: "%04d", $0) } + [F.mediaA, F.mediaB, F.mediaC])
            .sorted().map { MediaEntry(id: $0, path: $0 + ".mov", kind: .video, size: 1) }
        show.run(.itemCue(item: 24, cue: 40))
        return show
    }

    /// `ProjectionContext.songHours` — the hours worked out beforehand are those the fold would find, and an edit of either
    /// root puts them away.
    func test_theHoursWorkedOutBeforehand() {
        for follow in [0, 7, 24] {
            let show = Self.longSunday(thatFollow: follow)
            var context = ProjectionContext(frame: 100, library: show.library, machine: show.machine, source: CommandSource(kind: .ui))
            let without = project(show.state, [.next], context: context).0
            context.songHours = TimecodeSongs(library: show.library, machine: show.machine).hours(of: show.machine.playlists[0])
            XCTAssertEqual(context.songHours?.count, 25)
            XCTAssertEqual(project(show.state, [.next], context: context).0, without)
            XCTAssertEqual(without.channels[1]?.content.media?.timecode?.start.tc, TimecodeSongs.start(hour: (1 + follow) % 24).tc)
            context.machine.clocks.timecode.firstHour = 3
            XCTAssertNil(context.songHours)
            XCTAssertEqual(project(show.state, [.next], context: context).0.channels[1]?.content.media?.timecode?.start.tc, TimecodeSongs.start(hour: (3 + follow) % 24).tc)
            context.songHours = [:]
            context.library.lists = []
            XCTAssertNil(context.songHours)
        }
    }

    /// What the next cue costs the control thread at every frame: `O_BENCH=1 swift test -c release --filter
    /// TimecodeProjectionTests/test_whatTheNextCueCosts` prints it for a long Sunday whose last song's file follows it.
    func test_whatTheNextCueCosts() throws {
        guard ProcessInfo.processInfo.environment["O_BENCH"] == "1" else { throw XCTSkip("set O_BENCH=1 to time the next cue") }
        func microseconds(_ body: () -> Void) -> Double {
            let clock = ContinuousClock()
            let took = clock.measure { for _ in 0..<500 { body() } }
            return Double(took.components.attoseconds) / 1e12 / 500 + Double(took.components.seconds) * 1e6 / 500
        }
        for follow in [0, 24] {
            let show = Self.longSunday(thatFollow: follow)
            var context = ProjectionContext(frame: 100, library: show.library, machine: show.machine, source: CommandSource(kind: .engine))
            let found = microseconds { _ = project(show.state, [.next], context: context) }
            context.songHours = TimecodeSongs(library: show.library, machine: show.machine).hours(of: show.machine.playlists[0])
            let given = microseconds { _ = project(show.state, [.next], context: context) }
            context.machine.clocks.timecode.input = nil
            let none = microseconds { _ = project(show.state, [.next], context: context) }
            print("next cue, \(follow) of 25 songs before it following: \(Int(found)) µs finding its hour, \(Int(given)) µs given it, \(Int(none)) µs with no timecode input")
        }
    }

    // MARK: - What follows

    private func item(_ kind: MediaKind = .video, loop: Bool = false, timecode: TimecodeSetting? = nil) -> MediaEntry {
        MediaEntry(id: F.mediaA, path: "a.mov", kind: kind, size: 1, defaults: MediaDefaults(loop: loop, timecode: timecode))
    }

    /// Row 44 — "No timecode input; item A loops": "No `timecode` on the instance; `endBehavior` loop".
    func test_row44_noInput() {
        for input in [nil, TimecodeInput(kind: .other("artnet"), device: "")] {
            var show = Show(items: [], lists: [], input: input)
            show.library.mediaIndex.entries = [item(loop: true)]
            show.run(Self.write(F.mediaA))
            XCTAssertNil(show.media?.timecode)
            XCTAssertEqual(show.media?.endBehavior, .loop)
        }
    }

    /// Row 45 — "`timecode` set; `endBehavior` hold, `loop` false".
    func test_row45_theItemsLoopIsHold() {
        var show = Show(items: [], lists: [])
        show.library.mediaIndex.entries = [item(loop: true, timecode: Self.song)]
        show.run(F.write(1, media: F.mediaA))
        XCTAssertNotNil(show.media?.timecode)
        XCTAssertEqual(show.media?.endBehavior, .hold)
        XCTAssertEqual(show.media?.loop, false)
    }

    /// Row 46 — "`channel 1 write media A onstop play`; `channel 1 write media A timecode off`": each part falls back by itself.
    func test_row46_theTwoPartsFallBackByThemselves() {
        var show = Show(items: [], lists: [])
        show.library.mediaIndex.entries = [item(loop: true, timecode: TimecodeSetting(follow: .song(offsetMs: 700), stop: .freeze))]
        show.run(F.write(1, media: F.mediaA))
        XCTAssertEqual(show.media?.timecode?.stop, .freeze)
        show.run(Self.write(F.mediaA, TimecodeSetting(stop: .play)))
        XCTAssertEqual(show.media?.timecode?.offsetMs, 700)
        XCTAssertEqual(show.media?.timecode?.stop, .play)
        show.run(Self.write(F.mediaA, TimecodeSetting(follow: .at(TimecodeStart(tc: "04:00:10:00")))))
        XCTAssertEqual(show.media?.timecode, MediaTimecode(start: TimecodeStart(tc: "04:00:10:00"), stop: .freeze))
        show.run(Self.write(F.mediaA, TimecodeSetting(follow: .off)))
        XCTAssertNil(show.media?.timecode)
        XCTAssertEqual(show.media?.endBehavior, .loop, "and it loops again")
    }

    /// Spec 12 §5 — "Stills, text, audio sets and missing files don't follow. A sound file does, as a video does."
    func test_whatDoesntFollow() {
        for (kind, follows) in [(MediaKind.video, true), (.audio, true), (.image, false), (.audioSet, false)] {
            var show = Show(items: [], lists: [])
            show.library.mediaIndex.entries = [item(kind)]
            show.run(Self.write(F.mediaA))
            XCTAssertEqual(show.media?.timecode != nil, follows, "\(kind)")
        }
        // A set in the index that says it follows, written by hand: it plays, and its song uses no timecode.
        let (library, machine) = AudioSetSample.roots()
        var sets = Show(items: [], lists: [])
        sets.library.mediaIndex = library.mediaIndex
        sets.machine.mediaLocal = machine.mediaLocal
        if let at = sets.library.mediaIndex.position(of: AudioSetSample.walkIn) { sets.library.mediaIndex.entries[at].defaults.timecode = Self.song }
        sets.run(Self.write(AudioSetSample.walkIn, nil))
        XCTAssertEqual(sets.media?.ref, AudioSetSample.walkIn)
        XCTAssertNil(sets.media?.timecode)
        XCTAssertEqual(sets.media?.endBehavior, .loop, "its Loop stays a loop")
        let songs = TimecodeSongs(library: sets.library, machine: sets.machine)
        XCTAssertFalse(songs.usesTimecode(Self.list(21, [Self.write(AudioSetSample.walkIn)])))
        // A song whose only follower is a still uses no timecode.
        var show = Show.two()
        show.library.mediaIndex.entries = [MediaEntry(id: F.mediaB, path: "b.png", kind: .image, size: 1)]
        show.run(.itemCue(item: 2, cue: 1))
        XCTAssertEqual(show.start, "01:00:00:00")
    }

    // MARK: - The transport

    /// Row 48 — "`paused` and `released`; `playing` and not `released`; the same again; `applied` each time".
    func test_row48_pauseLetsGoAndPlayTakesBack() {
        var show = Show.two()
        show.run(Self.fire1)
        let pause = Command.channelTransport(channel: .number(1), mode: .pause), play = Command.channelTransport(channel: .number(1), mode: .play)
        XCTAssertEqual(show.run(pause), [.applied(pause)])
        XCTAssertEqual(show.media?.transport, .paused)
        XCTAssertEqual(show.media?.timecode?.released, true)
        for _ in 0..<2 {
            XCTAssertEqual(show.run(play), [.applied(play)])
            XCTAssertEqual(show.media?.transport, .playing)
            XCTAssertEqual(show.media?.timecode?.released, false)
        }
        let stop = Command.channelTransport(channel: .number(1), mode: .stop)
        XCTAssertEqual(show.run(stop), [.applied(stop)])
        XCTAssertEqual(show.media?.timecode?.released, true)
    }

    /// Row 49 — "`seek` effect {1, 30000} and `released`; `noop`".
    func test_row49_aSeekLetsGoAndEndLoopDoesNothing() {
        var show = Show.two()
        show.run(Self.fire1)
        XCTAssertEqual(show.run(.channelSeek(channel: .number(1), ms: 30_000)), [.seek(channel: 1, ms: 30_000)])
        XCTAssertEqual(show.media?.timecode?.released, true)
        XCTAssertEqual(show.media?.transport, .playing)
        let loop = Command.channelEndBehavior(channel: .number(1), mode: .loop), clear = Command.channelEndBehavior(channel: .number(1), mode: .clear)
        XCTAssertEqual(show.run(loop), [.noop(loop)])
        XCTAssertEqual(show.run(clear), [.applied(clear)])
    }

    /// A file that doesn't follow keeps Spec 3 §4's transport as it was.
    func test_aFileThatDoesntFollow() {
        var show = Show.two()
        show.run(F.write(1, media: F.mediaC))
        let play = Command.channelTransport(channel: .number(1), mode: .play)
        XCTAssertEqual(show.run(play), [.noop(play)])
        XCTAssertNil(show.media?.timecode)
    }

    // MARK: - Firing with `state`

    /// Row 51 — "Cue 1 writes A, set to follow, on channel 1, which plays A `released` | `cue 2 state` | A plays on, `released` still true".
    func test_row51_stateLeavesAPlayingFileInItsState() {
        var show = Show.two()
        show.run(Self.fire1, .channelTransport(channel: .number(1), mode: .pause))
        show.run(.cue(2, state: true))
        XCTAssertEqual(show.media?.timecode?.released, true)
        XCTAssertEqual(show.media?.startedAtFrame, 100, "it plays on")
    }

    /// Spec 3 §5 — a file `state` starts begins by the song being fired, in the second song as in the first; one that plays takes that state's timecode setting.
    func test_stateStartsByTheSongBeingFired() {
        var show = Show.two()
        show.run(Self.fire1)
        show.run(.itemCue(item: 2, cue: 2, state: true))
        XCTAssertEqual(show.media?.ref, F.mediaA)
        XCTAssertEqual(show.media?.timecode, MediaTimecode(start: TimecodeStart(tc: "02:00:00:00"), offsetMs: 12_000))
        show.library.lists[1] = Self.list(12, [Self.write(F.mediaA, TimecodeSetting(follow: .song(offsetMs: 5000), stop: .freeze))])
        show.run(.cue(2, state: true))
        XCTAssertEqual(show.media?.timecode, MediaTimecode(start: TimecodeStart(tc: "02:00:00:00"), offsetMs: 5000, stop: .freeze))
    }

    // MARK: - The state on disk

    func test_theInstanceRoundTrips() throws {
        var show = Show.two()
        show.run(.itemCue(item: 2, cue: 1))
        XCTAssertEqual(try JSONCoding.decode(ShowState.self, from: JSONCoding.encode(show.state)), show.state)
        XCTAssertEqual(try JSONCoding.encode(try XCTUnwrap(show.media?.timecode)),
                       try JSONValue.parse(Data(#"{ "start": { "tc": "02:00:00:00" }, "offsetMs": 12000, "stop": "play", "released": false }"#.utf8)))
        let runOn = MediaTimecode(start: TimecodeStart(tc: "02:00:00:00"), stop: .runOn(ms: 5000), released: true)
        XCTAssertEqual(try JSONCoding.decode(MediaTimecode.self, from: JSONCoding.encode(runOn)), runOn)
        show.run(F.write(1, media: F.mediaC))
        XCTAssertNil(try JSONCoding.encode(show.state)["channels"]?["1"]?["content"]?["timecode"], "written only when set")
    }
}
