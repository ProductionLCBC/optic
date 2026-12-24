// OEngine — Spec 12 §5, "Following": the one rule that says what a file set to follow timecode does next.

import Foundation
import OCore

/// Spec 12 §5 — "A file set to follow is in one of these states". "Off", the
/// table's last, isn't one the file is in but one timecode is: a file keeps the
/// state below while timecode is switched off, and goes on from it.
enum FollowState: Equatable, Sendable {
    /// "The spot is before In, or there has been no reading since its cue was fired".
    case waiting
    /// "Timecode runs and the spot is inside the file".
    case following
    /// "The spot is past the end, and the file holds".
    case ended
    /// "It was following and timecode stopped, and it is set to run on or keep playing; or Play was pressed with no
    /// timecode running": until a moment on this Mac's clock, or nil for as long as it lasts.
    case runningOn(untilNs: Int64?)
    /// "It was following and timecode stopped, and it is set to freeze, or its time to run on is over".
    case frozen
    /// "The operator paused, stopped or moved it".
    case letGo
}

/// Spec 12 §5 — a reader opened somewhere else in the file, beside whatever the
/// channel shows, and what it waits for.
struct FollowTrip: Equatable, Sendable {
    enum Place: Equatable, Sendable {
        /// "A reader opens a little ahead of the spot".
        case ahead
        /// Its In: "A jump to before In puts the file back to waiting".
        case start
        /// Its last frame: "One to past the end puts it at its end".
        case end
    }

    var place: Place
    /// The file's own time the reader opens at.
    var targetMs: Double
    /// Whether it is put on "on the frame timecode gets there", rather than "on the first frame decoded".
    var meets: Bool
    /// How far ahead of the spot it was opened, and when timecode is due there if it runs on as it did.
    var leadMs: Double = 0
    var dueNs: Int64 = 0
}

/// Spec 12 §5 — timecode as a file sees it at a frame.
enum FollowClock: Equatable, Sendable {
    /// Switched off, or this Mac's input removed, which "acts as switching off".
    case off
    /// On, with none running; when the last label that counted began, if one has.
    case still(lastNs: Int64?)
    /// Running: the file's spot, the moment of the reading it is by, and how long a frame of the timecode is.
    case running(spotMs: Double, readingNs: Int64, frameMs: Double)
}

/// What the rule is asked with, at each frame.
struct FollowSight: Equatable, Sendable {
    var nowNs: Int64
    var clock: FollowClock
    /// Its In; the point past which the spot "counts as past the end" (its Out, or "the point where its Clear
    /// starts"); and its last frame. In the file's own time.
    var inMs: Double
    var endMs: Double
    var lastMs: Double
    /// Whether its end action is Clear, else it holds.
    var clears = false
    /// What it does when timecode stops.
    var stop: TimecodeStop = .play
    /// Where the file stands, by its own clock and before any sync offset shifts its picture.
    var ownMs: Double
    /// Whether it stands there with a first frame: its reader and its sound are in, no seek of the operator's waits.
    var isReady = true
    /// Whether the reader of the trip in hand has its first frame, and its sound.
    var tripReady = false
    /// Whether its write still waits behind what the channel shows.
    var arriving = false
    /// Play was pressed since the last look, and what the file was doing then.
    var played = false
    var wasStanding = false
    var wasStopped = false
}

/// What the rule answers: one thing to do now, or nothing.
enum FollowAct: Equatable, Sendable {
    /// Open the reader of the trip now in hand, letting go any opened before.
    case open
    /// Let go the reader in hand.
    case drop
    /// Put the reader in hand on, its clock at a time in the file.
    case land(atMs: Double)
    /// Go on with the file's own reader from a time ahead of where it stands, which it catches up with.
    case start(atMs: Double)
    /// Start its Clear.
    case clear
}

/// Spec 12 §5 — one file set to follow: its state, whether timecode holds it
/// still, and the reader on its way. A value of the control thread's that reads
/// no clock and opens nothing: it is asked at every frame (`look`) and says what
/// to do, and `ControlLoop` does it.
struct FollowRun: Equatable, Sendable {
    /// Spec 12 §5 — "The lead is 500 ms; a reader that misses it is opened again with twice the lead, up to two seconds."
    static let firstLeadMs = 500.0
    static let longestLeadMs = 2000.0
    /// "more than two frames of the timecode off for three readings running".
    static let framesOff = 2.0
    static let readingsOff = 3
    /// "Up to half a second in, the file starts at once".
    static let startWithinMs = 500.0
    /// "one that was following has ten seconds, not half of one, before the missing reading counts as a stop".
    static let relaunchNs: Int64 = 10_000_000_000

    var state: FollowState
    /// Whether timecode holds the file: its picture still and its sound silent, though it is set to play.
    var held: Bool
    private(set) var trip: FollowTrip?
    /// Adam's answer to the plan, 2026-12-23 (G-307) — "A file that needed a longer lead keeps it while it is on the channel."
    private(set) var leadMs = FollowRun.firstLeadMs
    /// How many readings running have found it off, and the last one that was judged.
    private var strikes = 0
    private var judgedNs: Int64?
    /// Where timecode last had the file.
    private var lastSpotMs: Double?
    /// After a relaunch: until when a missing reading isn't a stop.
    private(set) var graceUntilNs: Int64?

    init(state: FollowState, held: Bool, graceUntilNs: Int64? = nil) {
        self.state = state
        self.held = held
        self.graceUntilNs = graceUntilNs
    }

    /// A file as its cue puts it on: held on its first frame until timecode says otherwise, or, with timecode off,
    /// playing from In at once ("a cue fired meanwhile plays its file from In at once").
    static func fired(off: Bool) -> FollowRun {
        off ? FollowRun(state: .runningOn(untilNs: nil), held: false) : FollowRun(state: .waiting, held: true)
    }

    /// A file already playing that is set to follow from now on.
    static let playing = FollowRun(state: .runningOn(untilNs: nil), held: false)

    // MARK: - What the operator does

    /// "**Pause, Stop and seek** let the file go (choice TC-3), from any state." One still on its way "comes up on its
    /// first decoded frame, then does what was asked" (G-306).
    mutating func letGo(arriving: Bool) -> FollowAct? {
        state = .letGo
        held = false
        graceUntilNs = nil
        guard arriving else { return dropTrip() }
        trip?.meets = false
        return nil
    }

    /// Adam's answer to the plan, 2026-12-23 (G-303) — "Changing this Mac's offset moves every following file at once,
    /// however small the change."
    mutating func offsetChanged() {
        if state == .following { strikes = Self.readingsOff }
    }

    // MARK: - The rule

    mutating func look(_ s: FollowSight) -> FollowAct? {
        if state == .letGo {
            guard s.played else { return onItsWay(s) }
            takeBack(s)
        }
        switch s.clock {
        case .off, .still: return unled(s)
        case .running(let spot, let reading, let frame): return led(s, spotMs: spot, readingNs: reading, frameMs: frame)
        }
    }

    /// "**Play** takes the file back. With timecode running, it goes to its spot and follows, or waits. With none
    /// running, it plays by itself from where it is, from In if it was stopped". A paused one "hold[s] the picture until
    /// the cut" (G-305); a stopped one goes back to its In first, and is there what a waiting one is.
    private mutating func takeBack(_ s: FollowSight) {
        guard case .running = s.clock else {
            state = .runningOn(untilNs: nil)
            held = false
            return
        }
        state = s.wasStopped ? .waiting : .following
        held = s.wasStanding || s.wasStopped
        strikes = Self.readingsOff
    }

    // MARK: No timecode

    private mutating func unled(_ s: FollowSight) -> FollowAct? {
        var act: FollowAct?
        if s.arriving {
            // "if timecode stops ... or is switched off first, the transition starts on the first frame decoded".
            trip?.meets = false
        } else if trip?.place == .ahead {
            // On its way to a spot there no longer is: the file goes on from where it is.
            act = dropTrip()
        }
        let off = s.clock == .off
        switch state {
        case .following:
            // "one that was following has ten seconds" after a relaunch; the switch waits for nothing.
            if !off, let grace = graceUntilNs, s.nowNs < grace { return act ?? onItsWay(s) }
            stopped(s, off: off)
        case .runningOn(let until):
            // "it drops the limit": Play, and the switch (G-304).
            if off || s.played {
                state = .runningOn(untilNs: nil)
            } else if let until, until <= s.nowNs {
                state = .frozen
                held = true
            }
        case .waiting, .frozen, .ended:
            // "stay as they are until Play" (TC-8), which plays it "by itself from where it is".
            if s.played {
                state = .runningOn(untilNs: nil)
                held = false
            }
        case .letGo:
            break
        }
        // One that plays by itself and holds comes to its end by itself.
        if case .runningOn = state, !s.arriving, s.isReady, !s.clears, s.ownMs >= s.endMs {
            state = .ended
            held = true
        }
        return act ?? onItsWay(s)
    }

    /// "**When timecode stops** ..., a file that was following does what it is set to do". "Run On counts from the last reading."
    private mutating func stopped(_ s: FollowSight, off: Bool) {
        var last = s.nowNs
        if case .still(let lastNs?) = s.clock {
            last = lastNs
        } else if let grace = graceUntilNs {
            // With no reading since the relaunch, from the relaunch.
            last = grace - Self.relaunchNs
        }
        graceUntilNs = nil
        strikes = 0
        switch off ? .play : s.stop {
        case .play:
            state = .runningOn(untilNs: nil)
            held = false
        case .freeze:
            state = .frozen
            held = true
        case .runOn(let ms):
            let until = last + Int64(ms) * 1_000_000
            state = until > s.nowNs ? .runningOn(untilNs: until) : .frozen
            held = until <= s.nowNs
        }
    }

    /// A reader that waits for nothing but its first frame.
    private mutating func onItsWay(_ s: FollowSight) -> FollowAct? {
        guard let trip, !trip.meets, s.tripReady else {
            // Let go, or left without timecode, before a reader was opened: it comes up where it would have.
            guard trip == nil, s.arriving else { return nil }
            return open(FollowTrip(place: .ahead, targetMs: min(max(lastSpotMs ?? s.ownMs, s.inMs), s.lastMs), meets: false))
        }
        return land(at: trip.targetMs)
    }

    // MARK: Timecode running

    private mutating func led(_ s: FollowSight, spotMs spot: Double, readingNs: Int64, frameMs: Double) -> FollowAct? {
        graceUntilNs = nil
        lastSpotMs = spot
        let tolerance = Self.framesOff * frameMs
        if spot < s.inMs { return beforeIn(s) }
        if spot >= s.endMs { return pastEnd(s, tolerance: tolerance) }

        // Inside the file.
        if s.arriving {
            state = .following
            held = false
            return trip == nil || trip?.place != .ahead ? openAhead(s, of: spot) : meet(s, spotMs: spot, tolerance: tolerance)
        }
        switch state {
        case .waiting:
            guard s.isReady else { return nil }
            if trip?.place == .ahead { return meet(s, spotMs: spot, tolerance: tolerance) }
            if trip == nil, spot - s.inMs <= Self.startWithinMs, abs(s.ownMs - s.inMs) < 1 {
                // "the file starts at once, its clock at the spot, and its reader, already at In, catches up".
                state = .following
                held = false
                strikes = 0
                return .start(atMs: spot)
            }
            // "Further in, it keeps its first frame until a reader at the spot is ready, then cuts to it": it waits till then.
            return openAhead(s, of: spot)
        case .frozen, .runningOn, .ended:
            // "**When it runs again**, a file that is frozen or running on follows again, and is moved only if it is off by the rule".
            state = .following
        case .following, .letGo:
            break
        }
        if trip?.place == .ahead { return meet(s, spotMs: spot, tolerance: tolerance) }
        guard s.isReady else { return nil }
        let isOff = abs(s.ownMs - spot) > tolerance
        if held, !isOff {
            held = false
            strikes = 0
        }
        if judgedNs != readingNs {
            judgedNs = readingNs
            if strikes < Self.readingsOff { strikes = isOff ? strikes + 1 : 0 }
        }
        return strikes >= Self.readingsOff ? openAhead(s, of: spot) : nil
    }

    /// "The spot is before In": it waits on its first frame.
    private mutating func beforeIn(_ s: FollowSight) -> FollowAct? {
        state = .waiting
        strikes = 0
        if trip?.place == .start {
            return s.tripReady ? land(at: s.inMs) : nil
        }
        if !s.arriving, held, abs(s.ownMs - s.inMs) < 1 { return dropTrip() }
        return open(FollowTrip(place: .start, targetMs: s.inMs, meets: false))
    }

    /// "The spot is past the end": its last frame, or its Clear.
    private mutating func pastEnd(_ s: FollowSight, tolerance: Double) -> FollowAct? {
        strikes = 0
        let isThere = !s.arriving && s.isReady && s.ownMs >= s.endMs - tolerance
        if s.clears {
            // Within the rule's two frames of it, the picture's own clock starts the Clear, on its own frame (Spec 4 §6).
            return isThere && !held ? dropTrip() : .clear
        }
        state = .ended
        if isThere {
            // It plays out its last frames by itself.
            if s.ownMs >= s.endMs { held = true }
            return dropTrip()
        }
        if trip?.place == .end {
            return s.tripReady ? land(at: s.lastMs) : nil
        }
        return open(FollowTrip(place: .end, targetMs: s.lastMs, meets: false))
    }

    /// A reader on its way to the spot: "the write's transition starts on the frame timecode gets there", and a move's
    /// cut the same.
    private mutating func meet(_ s: FollowSight, spotMs spot: Double, tolerance: Double) -> FollowAct? {
        guard var now = trip else { return nil }
        let expected = now.targetMs + Double(s.nowNs - now.dueNs) / 1_000_000
        if abs(spot - expected) > tolerance {
            // Timecode jumped meanwhile: to where the file already is, or somewhere else.
            if !s.arriving, !held, s.isReady, abs(s.ownMs - spot) <= tolerance {
                strikes = 0
                return dropTrip()
            }
            return openAhead(s, of: spot)
        }
        let late = spot - now.targetMs
        if late < 0 {
            now.meets = true
            trip = now
            return nil
        }
        if s.tripReady, late <= tolerance || !now.meets { return land(at: spot) }
        guard now.meets, late > tolerance else { return nil }
        // "a reader that misses it is opened again with twice the lead, up to two seconds. After a miss at two seconds, ...
        // the transition starts on the first frame decoded", a move's cut likewise (G-308).
        guard now.leadMs < Self.longestLeadMs else {
            now.meets = false
            trip = now
            return s.tripReady ? land(at: spot) : nil
        }
        leadMs = min(Self.longestLeadMs, now.leadMs * 2)
        return openAhead(s, of: spot)
    }

    // MARK: - Trips

    /// A reader a lead ahead of the spot. With less than a lead left before the end there is nowhere to put one: the
    /// file goes to its end when timecode does.
    private mutating func openAhead(_ s: FollowSight, of spot: Double) -> FollowAct? {
        let target = spot + leadMs
        guard target < s.endMs else { return dropTrip() }
        return open(FollowTrip(place: .ahead, targetMs: target, meets: true, leadMs: leadMs, dueNs: s.nowNs + Int64(leadMs * 1_000_000)))
    }

    private mutating func open(_ next: FollowTrip) -> FollowAct {
        trip = next
        return .open
    }

    private mutating func dropTrip() -> FollowAct? {
        guard trip != nil else { return nil }
        trip = nil
        return .drop
    }

    private mutating func land(at ms: Double) -> FollowAct {
        switch (trip?.place, state) {
        case (.ahead?, .following), (.ahead?, .waiting):
            state = .following
            held = false
        case (.start?, .waiting), (.end?, .ended):
            held = true
        default:
            break
        }
        trip = nil
        strikes = 0
        return .land(atMs: ms)
    }

    /// No reader could be opened: nothing is on its way.
    mutating func tripFailed() { trip = nil }
}
