import XCTest
import OCore
@testable import OEngine

/// Spec 12 §5, "Following", and §11: "Each state of §5's table under each
/// event ... A reader late once, and late every time ... A timecode of each rate
/// against files of each rate stays within two frames for an hour." The rule on
/// its own, a file a minute long from its In at 1 s to its Out at 61 s, on a
/// clock the test sets.
final class FollowRuleTests: XCTestCase {
    private static let ms: Int64 = 1_000_000

    /// A file and its timecode, moved on by hand: what `ControlLoop` keeps, as plain numbers.
    private struct Bench {
        var run: FollowRun
        var nowNs: Int64 = 1_000_000_000_000
        var clock = FollowClock.still(lastNs: nil)
        var spot: Double?
        var own = 1000.0
        var ready = true
        var arriving = false
        var clears = false
        var stop = TimecodeStop.play
        /// How long a reader takes to open; when the one in hand is ready.
        var opensInMs = 100.0
        var tripReadyNs = Int64.max
        var frameMs = 40.0
        var acts: [FollowAct] = []
        /// How many readers were opened, and at what times in the file.
        var opened: [Double] = []

        init(_ state: FollowState, held: Bool, own: Double = 1000) {
            run = FollowRun(state: state, held: held)
            self.own = own
        }

        var sight: FollowSight {
            var clock = self.clock
            if let spot { clock = .running(spotMs: spot, readingNs: nowNs / 40_000_000, frameMs: frameMs) }
            var s = FollowSight(nowNs: nowNs, clock: clock, inMs: 1000, endMs: clears ? 59_000 : 61_000, lastMs: 60_999, ownMs: own)
            s.clears = clears
            s.stop = stop
            s.isReady = ready
            s.arriving = arriving
            s.tripReady = nowNs >= tripReadyNs
            return s
        }

        /// One look, and what it asked for done.
        @discardableResult
        mutating func look(_ change: (inout FollowSight) -> Void = { _ in }) -> FollowAct? {
            var s = sight
            change(&s)
            let act = run.look(s)
            guard let act else { return nil }
            acts.append(act)
            switch act {
            case .open:
                opened.append(run.trip?.targetMs ?? -1)
                tripReadyNs = nowNs + Int64(opensInMs * 1_000_000)
            case .drop:
                tripReadyNs = .max
            case .land(let at), .start(let at):
                own = at
                arriving = false
                tripReadyNs = .max
            case .clear:
                break
            }
            return act
        }

        /// A sixtieth of a second on: the file by its own clock, timecode by its own.
        mutating func tick(_ count: Int = 1) {
            for _ in 0..<count {
                nowNs += 16_666_667
                if !run.held, !arriving, ready { own += 1000.0 / 60 }
                if let s = spot { spot = s + 1000.0 / 60 }
                look()
            }
        }
    }

    private func following(at own: Double = 20_000) -> Bench {
        var bench = Bench(.following, held: false, own: own)
        bench.spot = own
        return bench
    }

    // MARK: - A cue fired

    func test_aWaitingFileStartsAtOnceUpToHalfASecondIn() {
        for (into, expected) in [(0.0, FollowAct.start(atMs: 1000)), (120, .start(atMs: 1120)), (500, .start(atMs: 1500))] {
            var bench = Bench(.waiting, held: true)
            bench.spot = 1000 + into
            XCTAssertEqual(bench.look(), expected, "\(into) ms in")
            XCTAssertEqual(bench.run.state, .following)
            XCTAssertFalse(bench.run.held)
        }
    }

    func test_furtherInItKeepsItsFirstFrameUntilAReaderAtTheSpotIsReady() {
        var bench = Bench(.waiting, held: true)
        bench.spot = 11_000
        XCTAssertEqual(bench.look(), .open)
        XCTAssertEqual(bench.opened, [11_300], "300 ms ahead of the spot")
        bench.tick(17)
        XCTAssertEqual(bench.own, 1000, "its first frame till then")
        XCTAssertEqual(bench.run.state, .waiting)
        bench.tick(2)
        XCTAssertEqual(bench.run.state, .following)
        XCTAssertFalse(bench.run.held)
        XCTAssertEqual(bench.own, try XCTUnwrap(bench.spot), accuracy: 0.001)
    }

    func test_beforeInAndWithNoTimecodeItWaits() {
        var bench = Bench(.waiting, held: true)
        bench.tick(120)
        XCTAssertEqual(bench.acts, [])
        bench.spot = -9000
        bench.tick(540)
        XCTAssertEqual(bench.acts, [])
        XCTAssertEqual(bench.run.state, .waiting)
        bench.tick(62)
        XCTAssertEqual(bench.acts.count, 1, "it starts once, when timecode reaches its In")
        XCTAssertEqual(bench.run.state, .following)
    }

    func test_oneNotReadyYetStartsWhenItIs() {
        var bench = Bench(.waiting, held: true)
        bench.ready = false
        bench.spot = 1000
        bench.tick(12)
        XCTAssertEqual(bench.acts, [])
        bench.ready = true
        XCTAssertEqual(bench.look(), .start(atMs: bench.spot ?? 0))
    }

    /// "The spot is inside the file. A reader opens a little ahead of the spot, and the write's transition starts on the frame timecode gets there."
    func test_firedLateItLandsOnTheFrameTimecodeGetsThere() throws {
        var bench = Bench(.waiting, held: true)
        bench.arriving = true
        bench.spot = 31_000
        XCTAssertEqual(bench.look(), .open)
        bench.tick(17)
        XCTAssertTrue(bench.arriving, "ready after 100 ms, it waits for timecode")
        bench.tick(2)
        XCTAssertFalse(bench.arriving)
        guard case .land(let at)? = bench.acts.last else { return XCTFail("\(bench.acts)") }
        XCTAssertEqual(at, 31_300, accuracy: 1000.0 / 60 + 0.01)
        XCTAssertGreaterThanOrEqual(at, 31_300, "never ahead of what its reader has")
        bench.tick(600)
        XCTAssertEqual(bench.opened.count, 1, "and it isn't moved after it")
    }

    /// "a reader that misses it is opened again with twice the lead".
    func test_aReaderLateOnce() {
        var bench = Bench(.waiting, held: true)
        bench.arriving = true
        bench.opensInMs = 450
        bench.spot = 31_000
        bench.look()
        bench.tick(120)
        XCTAssertFalse(bench.arriving)
        XCTAssertEqual(bench.opened.count, 2)
        XCTAssertEqual(bench.run.leadMs, 600)
        bench.opensInMs = 100
        bench.spot = 5000
        bench.tick(60)
        XCTAssertEqual(try XCTUnwrap(bench.opened.last) - 5000, 700, accuracy: 60, "the longer lead is kept while it is on the channel")
    }

    /// "up to two seconds. After a miss at two seconds ... the transition starts on the first frame decoded" (G-308: "its clock at the spot").
    func test_aReaderLateEveryTime() throws {
        for arriving in [true, false] {
            var bench = arriving ? Bench(.waiting, held: true) : following()
            bench.arriving = arriving
            bench.opensInMs = 2600
            bench.spot = 31_000
            bench.look()
            bench.tick(60 * 9)
            XCTAssertEqual(bench.opened.count, 4, "300, 600, 1200 and 2000 ms ahead")
            XCTAssertEqual(bench.run.leadMs, 2000)
            XCTAssertFalse(bench.arriving)
            XCTAssertEqual(bench.own, try XCTUnwrap(bench.spot), accuracy: 0.5)
            XCTAssertEqual(bench.run.state, .following)
        }
    }

    /// "or if timecode stops, jumps out of the file or is switched off first".
    func test_aLateFileWhoseTimecodeGoes() {
        // Stopped: on its first frame decoded, then as it is set.
        for (stop, held, state) in [(TimecodeStop.freeze, true, FollowState.frozen), (.play, false, .runningOn(untilNs: nil))] {
            var bench = Bench(.waiting, held: true)
            bench.arriving = true
            bench.stop = stop
            bench.spot = 31_000
            bench.look()
            bench.tick(2)
            bench.spot = nil
            bench.tick(6)
            XCTAssertFalse(bench.arriving)
            XCTAssertEqual(bench.run.held, held)
            XCTAssertEqual(bench.run.state, state)
            XCTAssertEqual(bench.own, 31_300, accuracy: held ? 0.01 : 60)
        }
        // Switched off: it plays by itself.
        var bench = Bench(.waiting, held: true)
        bench.arriving = true
        bench.stop = .freeze
        bench.spot = 31_000
        bench.look()
        bench.spot = nil
        bench.clock = .off
        bench.tick(8)
        XCTAssertFalse(bench.arriving)
        XCTAssertEqual(bench.run.state, .runningOn(untilNs: nil))
        // Back before the song: its first frame, never the middle's.
        bench = Bench(.waiting, held: true)
        bench.arriving = true
        bench.spot = 31_000
        bench.look()
        bench.spot = -5000
        bench.tick(8)
        XCTAssertFalse(bench.arriving)
        XCTAssertEqual(bench.own, 1000)
        XCTAssertTrue(bench.run.held)
        XCTAssertEqual(bench.run.state, .waiting)
        // Past its end: its last frame, or its Clear.
        for clears in [false, true] {
            bench = Bench(.waiting, held: true)
            bench.arriving = true
            bench.clears = clears
            bench.spot = 31_000
            bench.look()
            bench.spot = 70_000
            bench.tick(clears ? 1 : 8)
            if clears {
                XCTAssertEqual(bench.acts.last, .clear)
            } else {
                XCTAssertEqual(bench.own, 60_999)
                XCTAssertEqual(bench.run.state, .ended)
                XCTAssertTrue(bench.run.held)
            }
        }
        // Somewhere else inside: a new reader there.
        bench = Bench(.waiting, held: true)
        bench.arriving = true
        bench.spot = 31_000
        bench.look()
        bench.tick(3)
        bench.spot = 45_000
        bench.tick(25)
        XCTAssertFalse(bench.arriving)
        XCTAssertEqual(bench.opened.count, 2)
        XCTAssertEqual(bench.run.leadMs, 300, "a jump isn't a miss")
        XCTAssertEqual(bench.own, bench.spot ?? 0, accuracy: 0.5)
    }

    func test_firedPastTheEnd() {
        var bench = Bench(.waiting, held: true)
        bench.arriving = true
        bench.spot = 61_000
        XCTAssertEqual(bench.look(), .open)
        XCTAssertEqual(bench.opened, [60_999])
        bench.tick(7)
        XCTAssertEqual(bench.acts.last, .land(atMs: 60_999), "on its first frame decoded")
        XCTAssertEqual(bench.run.state, .ended)
        bench = Bench(.waiting, held: true)
        bench.arriving = true
        bench.clears = true
        bench.spot = 59_500
        XCTAssertEqual(bench.look(), .clear, "past the point where its Clear starts")
        XCTAssertEqual(bench.opened, [])
    }

    /// With less than a lead left there is nowhere to open one: it goes to its end when timecode does.
    func test_firedInItsLastMoments() {
        var bench = Bench(.waiting, held: true)
        bench.arriving = true
        bench.spot = 60_800
        XCTAssertNil(bench.look())
        bench.tick(13)
        XCTAssertEqual(bench.opened, [60_999])
        bench.tick(7)
        XCTAssertEqual(bench.run.state, .ended)
        XCTAssertTrue(bench.run.held)
    }

    // MARK: - While it follows

    /// "When it is more than two frames of the timecode off for three readings running, it is moved".
    func test_twoFramesOffIsLeftAlone() {
        for off in [0.0, 40, -40, 79, -79] {
            var bench = following()
            bench.own += off
            bench.tick(600)
            XCTAssertEqual(bench.acts, [], "\(off) ms")
        }
    }

    func test_furtherOffForThreeReadingsItIsMoved() throws {
        for off in [85.0, -85, 30_000, -15_000] {
            var bench = following()
            bench.own += off
            bench.tick(3)
            XCTAssertEqual(bench.opened, [], "two readings at most so far")
            bench.tick(6)
            XCTAssertEqual(bench.opened.count, 1)
            let own = bench.own
            bench.tick(10)
            XCTAssertEqual(bench.own, own + 10 * 1000.0 / 60, accuracy: 0.01, "it plays on until the cut")
            bench.tick(10)
            XCTAssertEqual(bench.own, try XCTUnwrap(bench.spot), accuracy: 0.01)
            XCTAssertEqual(bench.opened.count, 1)
        }
    }

    /// One stray reading, or two, moves nothing.
    func test_twoReadingsOffThenBackMoveNothing() {
        var bench = following()
        bench.look()
        let away = 5000.0
        bench.spot = (bench.spot ?? 0) + away
        bench.tick(4)
        bench.spot = (bench.spot ?? 0) - away
        bench.tick(60)
        XCTAssertEqual(bench.acts, [])
    }

    func test_aJumpBackToWhereItIsDropsTheReader() {
        var bench = following()
        bench.spot = 40_000
        bench.tick(12)
        XCTAssertEqual(bench.opened.count, 1)
        bench.spot = bench.own
        bench.tick(60)
        XCTAssertEqual(bench.acts.last, .drop)
        XCTAssertEqual(bench.opened.count, 1)
    }

    func test_aJumpBeforeInPutsItBackToWaiting() {
        var bench = following()
        bench.spot = -4000
        bench.look()
        XCTAssertEqual(bench.opened, [1000])
        XCTAssertFalse(bench.run.held, "it plays on until its first frame is there")
        bench.tick(7)
        XCTAssertEqual(bench.own, 1000)
        XCTAssertTrue(bench.run.held)
        XCTAssertEqual(bench.run.state, .waiting)
        bench.tick(120)
        XCTAssertEqual(bench.opened.count, 1)
    }

    func test_aJumpPastTheEnd() {
        var bench = following()
        bench.spot = 90_000
        bench.look()
        bench.tick(7)
        XCTAssertEqual(bench.own, 60_999)
        XCTAssertEqual(bench.run.state, .ended)
        XCTAssertTrue(bench.run.held)
        // "goes back to its spot if timecode does", its last frame till then.
        bench.spot = 30_000
        bench.tick(9)
        XCTAssertEqual(bench.own, 60_999)
        bench.tick(20)
        XCTAssertEqual(bench.own, bench.spot ?? 0, accuracy: 0.01)
        XCTAssertEqual(bench.run.state, .following)
        bench = following()
        bench.clears = true
        bench.spot = 90_000
        XCTAssertEqual(bench.look(), .clear)
    }

    /// It plays out by itself: no reader opened for the last frame it is about to show, and its own clock starts its Clear.
    func test_itsOwnEnd() {
        var bench = following(at: 60_500)
        bench.tick(90)
        XCTAssertEqual(bench.acts, [])
        XCTAssertEqual(bench.run.state, .ended)
        XCTAssertTrue(bench.run.held)
        bench = following(at: 58_990)
        bench.clears = true
        bench.own -= 30
        bench.tick(2)
        XCTAssertEqual(bench.acts, [], "left to its own clock (Spec 4 §6)")
    }

    // MARK: - Timecode stops, and runs again

    func test_whenTimecodeStops() {
        let cases: [(TimecodeStop, FollowState, Bool)] = [
            (.play, .runningOn(untilNs: nil), false), (.freeze, .frozen, true),
        ]
        for (stop, state, held) in cases {
            var bench = following()
            bench.stop = stop
            bench.spot = nil
            bench.look()
            XCTAssertEqual(bench.run.state, state)
            XCTAssertEqual(bench.run.held, held)
            XCTAssertEqual(bench.acts, [])
        }
        // "no other changes. A waiting one waits"; one let go stays let go; one at its end stays there.
        for (state, held) in [(FollowState.waiting, true), (.ended, true), (.letGo, false), (.frozen, true)] {
            var bench = Bench(state, held: held, own: state == .ended ? 60_999 : 1000)
            bench.stop = .freeze
            bench.tick(60)
            XCTAssertEqual(bench.run.state, state)
            XCTAssertEqual(bench.acts, [])
        }
    }

    /// "Run On counts from the last reading", then it freezes.
    func test_runOnCountsFromTheLastReading() {
        var bench = following()
        bench.stop = .runOn(ms: 5000)
        bench.spot = nil
        let last = bench.nowNs - 580 * Self.ms
        bench.clock = .still(lastNs: last)
        bench.look()
        XCTAssertEqual(bench.run.state, .runningOn(untilNs: last + 5000 * Self.ms))
        bench.tick(264)
        XCTAssertFalse(bench.run.held)
        bench.tick(2)
        XCTAssertEqual(bench.run.state, .frozen)
        XCTAssertTrue(bench.run.held)
        // One whose time was over before the stop was known.
        bench = following()
        bench.stop = .runOn(ms: 500)
        bench.spot = nil
        bench.clock = .still(lastNs: last)
        bench.look()
        XCTAssertEqual(bench.run.state, .frozen)
    }

    /// "a file that is frozen or running on follows again, and is moved only if it is off by the rule above."
    func test_whenItRunsAgain() {
        for held in [true, false] {
            // Where it is: it goes on, with no cut.
            var bench = Bench(held ? .frozen : .runningOn(untilNs: nil), held: held, own: 20_000)
            bench.spot = 20_050
            bench.tick(60)
            XCTAssertEqual(bench.acts, [])
            XCTAssertEqual(bench.run.state, .following)
            XCTAssertFalse(bench.run.held)
            // Somewhere else: moved, a frozen one's picture held till the cut (G-305).
            bench = Bench(held ? .frozen : .runningOn(untilNs: nil), held: held, own: 20_000)
            bench.spot = 25_000
            bench.tick(20)
            XCTAssertEqual(bench.own, held ? 20_000 : 20_000 + 20 * 1000.0 / 60, accuracy: 0.01)
            bench.tick(12)
            XCTAssertEqual(bench.own, bench.spot ?? 0, accuracy: 0.01)
            XCTAssertEqual(bench.opened.count, 1)
        }
    }

    /// Its own end, playing by itself: "its last frame, silent".
    func test_runningOnToItsEnd() {
        var bench = Bench(.runningOn(untilNs: nil), held: false, own: 60_900)
        bench.tick(10)
        XCTAssertEqual(bench.run.state, .ended)
        XCTAssertTrue(bench.run.held)
        bench = Bench(.runningOn(untilNs: nil), held: false, own: 58_900)
        bench.clears = true
        bench.tick(10)
        XCTAssertEqual(bench.run.state, .runningOn(untilNs: nil), "its Clear is its own clock's")
    }

    // MARK: - The operator

    func test_pauseStopAndSeekLetItGoFromAnyState() {
        for state in [FollowState.waiting, .following, .ended, .runningOn(untilNs: 5), .frozen] {
            var bench = Bench(state, held: true, own: 20_000)
            XCTAssertNil(bench.run.letGo(arriving: false))
            XCTAssertEqual(bench.run.state, .letGo)
            XCTAssertFalse(bench.run.held)
            bench.spot = 40_000
            bench.tick(120)
            bench.spot = nil
            bench.tick(120)
            XCTAssertEqual(bench.acts, [], "Timecode no longer moves it")
        }
        // One on its way somewhere stops going there.
        var bench = following()
        bench.spot = 40_000
        bench.tick(12)
        XCTAssertEqual(bench.run.letGo(arriving: false), .drop)
    }

    /// G-306 — "it comes up on its first decoded frame, then does what was asked."
    func test_letGoWhileItIsStillOnItsWay() {
        var bench = Bench(.waiting, held: true)
        bench.arriving = true
        bench.spot = 31_000
        bench.look()
        XCTAssertNil(bench.run.letGo(arriving: true))
        bench.tick(7)
        XCTAssertFalse(bench.arriving)
        XCTAssertEqual(bench.acts.last, .land(atMs: 31_300))
        XCTAssertEqual(bench.run.state, .letGo)
    }

    func test_playTakesItBack() {
        // Paused, timecode running: its picture held until the cut (G-305).
        var bench = Bench(.letGo, held: false, own: 20_000)
        bench.spot = 40_000
        XCTAssertEqual(bench.look { $0.played = true; $0.wasStanding = true }, .open)
        XCTAssertTrue(bench.run.held)
        bench.tick(19)
        XCTAssertEqual(bench.own, bench.spot ?? 0, accuracy: 0.01)
        XCTAssertFalse(bench.run.held)
        // Playing where it was sent: it plays on until then.
        bench = Bench(.letGo, held: false, own: 20_000)
        bench.spot = 40_000
        bench.look { $0.played = true }
        XCTAssertFalse(bench.run.held)
        // Where timecode is: it goes on, with no cut.
        bench = Bench(.letGo, held: false, own: 20_000)
        bench.spot = 20_030
        XCTAssertNil(bench.look { $0.played = true; $0.wasStanding = true })
        XCTAssertFalse(bench.run.held)
        XCTAssertEqual(bench.run.state, .following)
        // Before the song, it waits; stopped, it goes back to its In and is a waiting one.
        bench = Bench(.letGo, held: false, own: 20_000)
        bench.spot = -5000
        bench.look { $0.played = true; $0.wasStanding = true }
        bench.tick(8)
        XCTAssertEqual(bench.run.state, .waiting)
        XCTAssertEqual(bench.own, 1000)
        bench = Bench(.letGo, held: false)
        bench.ready = false
        bench.spot = 1200
        bench.look { $0.played = true; $0.wasStanding = true; $0.wasStopped = true }
        XCTAssertEqual(bench.run.state, .waiting)
        XCTAssertTrue(bench.run.held)
        bench.ready = true
        bench.tick(1)
        XCTAssertEqual(bench.run.state, .following)
    }

    /// "With none running, it plays by itself from where it is, ... the way to go on when the band's timecode has died.
    /// On a file running on for a set time, it drops the limit."
    func test_playWithNoTimecode() {
        for clock in [FollowClock.still(lastNs: 5), .off] {
            for (state, held) in [(FollowState.waiting, true), (.frozen, true), (.letGo, false), (.runningOn(untilNs: .max), false)] {
                var bench = Bench(state, held: held, own: 20_000)
                bench.clock = clock
                XCTAssertNil(bench.look { $0.played = true })
                XCTAssertEqual(bench.run.state, .runningOn(untilNs: nil), "\(state)")
                XCTAssertFalse(bench.run.held)
            }
        }
        var bench = following()
        XCTAssertNil(bench.look { $0.played = true }, "one that follows has it already")
        XCTAssertEqual(bench.run.state, .following)
    }

    // MARK: - The switch

    /// "Switched off, files that play go on by themselves, those waiting or frozen stay as they are until Play (choice TC-8)".
    func test_switchedOffAndOnAgain() {
        var bench = following()
        bench.stop = .freeze
        bench.spot = nil
        bench.clock = .off
        bench.tick(30)
        XCTAssertEqual(bench.run.state, .runningOn(untilNs: nil), "whatever it does when timecode stops")
        XCTAssertFalse(bench.run.held)
        bench = Bench(.runningOn(untilNs: bench.nowNs + 50 * Self.ms), held: false, own: 20_000)
        bench.clock = .off
        bench.tick(60)
        XCTAssertEqual(bench.run.state, .runningOn(untilNs: nil), "its limit dropped (G-304)")
        for (state, held) in [(FollowState.waiting, true), (.frozen, true), (.ended, true), (.letGo, false)] {
            bench = Bench(state, held: held, own: state == .ended ? 60_999 : 1000)
            bench.clock = .off
            bench.tick(60)
            XCTAssertEqual(bench.run.state, state)
            XCTAssertEqual(bench.run.held, held)
            // "Switched on again, each goes on as it is until a reading comes, however long that takes".
            bench.clock = .still(lastNs: nil)
            bench.tick(60 * 30)
            XCTAssertEqual(bench.run.state, state)
            XCTAssertEqual(bench.acts, [])
        }
        XCTAssertEqual(FollowRun.fired(off: true).state, .runningOn(untilNs: nil))
        XCTAssertFalse(FollowRun.fired(off: true).held, "\"a cue fired meanwhile plays its file from In at once\"")
    }

    // MARK: - This Mac's offset, and a relaunch

    /// G-303 — "Changing this Mac's offset moves every following file at once, however small the change."
    func test_anOffsetChangeMovesItAtOnce() {
        var bench = following()
        bench.tick(10)
        bench.spot = (bench.spot ?? 0) + 10
        bench.run.offsetChanged()
        XCTAssertEqual(bench.look(), .open)
        bench.tick(20)
        XCTAssertEqual(bench.own, bench.spot ?? 0, accuracy: 0.01)
        XCTAssertEqual(bench.opened.count, 1)
        bench = Bench(.letGo, held: false, own: 20_000)
        bench.spot = 20_000
        bench.run.offsetChanged()
        bench.tick(30)
        XCTAssertEqual(bench.acts, [])
    }

    /// "one that was following has ten seconds, not half of one, before the missing reading counts as a stop."
    func test_aRelaunch() {
        var bench = Bench(.following, held: false, own: 20_000)
        bench.stop = .freeze
        let launched = bench.nowNs
        bench.run = FollowRun(state: .following, held: false, graceUntilNs: launched + FollowRun.relaunchNs)
        bench.tick(595)
        XCTAssertEqual(bench.run.state, .following)
        bench.tick(10)
        XCTAssertEqual(bench.run.state, .frozen)
        // It reads again within them: it follows, and a stop after that is a stop.
        bench = Bench(.following, held: false, own: 20_000)
        bench.stop = .freeze
        bench.run = FollowRun(state: .following, held: false, graceUntilNs: bench.nowNs + FollowRun.relaunchNs)
        bench.tick(60)
        bench.spot = 21_050
        bench.tick(60)
        XCTAssertEqual(bench.acts, [], "within two frames")
        bench.spot = nil
        bench.tick(1)
        XCTAssertEqual(bench.run.state, .frozen)
        // Run On, with no reading at all, counts from the relaunch.
        bench = Bench(.following, held: false, own: 20_000)
        bench.stop = .runOn(ms: 12_000)
        let again = bench.nowNs
        bench.run = FollowRun(state: .following, held: false, graceUntilNs: again + FollowRun.relaunchNs)
        bench.tick(602)
        XCTAssertEqual(bench.run.state, .runningOn(untilNs: again + 12_000 * Self.ms))
    }

    // MARK: - An hour

    /// "A timecode of each rate against files of each rate stays within two frames for an hour", the file's clock and
    /// this Mac's fifty millionths apart, as two devices' are: it is moved when it drifts out, and at no other time.
    func test_anHourAtEachRate() {
        for rate in TimecodeRate.allCases {
            let frameMs = Double(rate.nanoseconds(frames: 1)) / 1_000_000
            for tickMs in [1000.0 / 60, 1001.0 / 60, 1000.0 / 50, 1001.0 / 30] {
                var bench = Bench(.waiting, held: true)
                bench.frameMs = frameMs
                var worst = 0.0, elapsed = 0.0
                let start = bench.nowNs
                while elapsed < 3_600_000 {
                    elapsed += tickMs
                    bench.nowNs = start + Int64(elapsed * 1_000_000)
                    // Its label, whole frames, and the time since that label began: what `timecode now` is.
                    let frames = (elapsed / frameMs).rounded(.down), reading = start + Int64(frames * frameMs * 1_000_000)
                    let spot = 1000 + frames * frameMs + Double(bench.nowNs - reading) / 1_000_000
                    if !bench.run.held { bench.own += tickMs * 1.00005 }
                    var s = FollowSight(nowNs: bench.nowNs, clock: .running(spotMs: spot, readingNs: reading, frameMs: frameMs),
                                        inMs: 1000, endMs: 7_200_000, lastMs: 7_199_999, ownMs: bench.own)
                    s.tripReady = bench.nowNs >= bench.tripReadyNs
                    switch bench.run.look(s) {
                    case .open?:
                        bench.opened.append(spot)
                        bench.tripReadyNs = bench.nowNs + 120_000_000
                    case .land(let at)?, .start(let at)?: bench.own = at
                    case .clear?, .drop?: XCTFail("\(rate)")
                    case nil: break
                    }
                    if elapsed > 1000 { worst = max(worst, abs(bench.own - spot)) }
                }
                XCTAssertLessThan(worst, 2 * frameMs + 0.1, "\(rate) on a \(tickMs) ms tick")
                XCTAssertLessThanOrEqual(bench.opened.count, 3)
            }
        }
    }
}
