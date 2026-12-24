// OApp — Spec 10 §6, §7 and Spec 8 §3, importing: the staging copy, `media import`, the jobs the pool's header shows, and what waits on an import.

import Foundation
import OCore

/// Spec 10 §6 — "the drop channel for the kind the file's type suggests".
/// The engine finds a file's kind by opening it (Spec 8 §3); before it has,
/// the app goes by the name (Area 13 reading), and a name that suggests
/// nothing asks for a channel.
public enum FileKind {
    private static let kinds: [String: MediaKind] = [
        "mov": .video, "mp4": .video, "m4v": .video,
        // Spec 13 §2, `codec` — the containers macOS reads that Spec 8 doesn't take, converted as they come in.
        "mpg": .video, "mpeg": .video, "avi": .video, "3gp": .video,
        "png": .image, "jpg": .image, "jpeg": .image, "heic": .image, "tif": .image, "tiff": .image, "gif": .image,
        "wav": .audio, "aif": .audio, "aiff": .audio, "m4a": .audio, "mp3": .audio,
    ]

    public static func suggested(forPath path: String) -> MediaKind? {
        kinds[(path as NSString).pathExtension.lowercased()]
    }

    /// The machine's drop channel for that kind (Spec 8 §8), or nil for "Ask".
    public static func dropChannel(forPath path: String, settings: MachineSettings?) -> Int? {
        switch suggested(forPath: path) {
        case .video?: return settings?.dropChannels?.video
        case .image?: return settings?.dropChannels?.image
        case .audio?: return settings?.dropChannels?.audio
        default: return nil
        }
    }
}

/// What a channel holds, as far as telling whether "a write or a clear has
/// reached the channel since the drop" (Spec 10 §7): its content and what
/// put it there. A refire that writes the same content from the same cue
/// leaves the channel as it was, and isn't told apart (Area 13 reading).
///
/// What it holds is told by what was written: a clip whose end action the operator changes, or whose file goes missing, is
/// the clip it was.
public struct ChannelStamp: Equatable, Sendable {
    private enum Held: Equatable, Sendable {
        case text([String: String])
        case media(String)
        case slide(String)
        case input(Int)
        case other(String)
    }

    private var content: Held?
    private var provenance: Provenance?

    public init(_ status: ChannelStatus?) {
        switch status?.content?.kind {
        case nil: content = nil
        case .text(let fields)?: content = .text(fields)
        case .media(let ref, _, _, _)?: content = .media(ref)
        case .slide(let ref)?: content = .slide(ref)
        case .input(let number)?: content = .input(number)
        case .other(let kind)?: content = .other(kind)
        }
        provenance = status?.provenance
    }
}

/// What waits on an import: "When the job's `done` names the item,
/// `imported` or `known`, the app sends ..." (Spec 10 §6, §7; choice U-8).
public enum PendingImport: Equatable, Sendable {
    /// "the edit a pool tile's drop sends (§10). The pending edit follows
    /// the cue by its uuid, and nothing is sent if by then the cue is gone
    /// or what it writes on that channel has changed."
    case cue(listUuid: String, cue: String, channel: Int, was: CueSays)
    /// "sends the live write when the job's `done` names the item ...
    /// Nothing is sent if a write or a clear has reached the channel since the drop".
    case live(channel: Int, was: ChannelStamp)
    /// "sends `media replace OLD NEW` when the import's `done` names the new id" (Spec 8 §6).
    case replace(old: String)
    /// Spec 13 §9 — a song dropped on Edit Set…'s list "by dropping files on the list": it joins the list once it is in,
    /// while that panel is open.
    case song(ticket: Int)
}

/// Why what waited on an import wasn't sent.
public enum NotSent: Equatable, Sendable {
    case cueGone
    /// "what it writes on that channel has changed".
    case cueChanged(channel: Int)
    /// "Not sent: channel 2 changed while importing".
    case channelChanged(channel: Int)
    /// "the engine ending drops it too and may lose the import, so the cell says to drop the file again".
    case engineEnded
}

/// One row of the pool header's jobs: a file on its way in, or an item being
/// converted by Optimize. Spec 13 §8 — "Every job is shown, whoever asked for it."
public struct ImportRow: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        /// The app is copying it to the staging folder (Spec 8 §3, "Staged").
        case copying
        /// The engine has it; its progress, when it has said.
        case importing(progress: Double?)
        /// Spec 13 §8 — ""waiting to convert" in line".
        case waiting
        /// Spec 13 §8 — ""Baptism.mov: converting… 42%, about 14 s left" ...; "converting… 42%, paused" while it gives way."
        case converting(progress: Double?, secondsLeft: Int?, paused: Bool)
        /// "`imported` or `known`".
        case done(known: Bool)
        /// Spec 13 §5, "When it fails" — "it comes in as it is, and the row says so".
        case notConverted
        /// Spec 13 §9 — a folder's songs came in, and the set of them was made, or was there already.
        case setMade(known: Bool)
        /// The engine refused it, with its reason's code.
        case refused(String)
        /// The copy failed, with the system's words.
        case copyFailed(String)
        /// There was no engine to import it, or it ended meanwhile.
        case engineAway
        /// It came in, and what waited on it wasn't sent.
        case notSent(NotSent)
    }

    public let id: Int
    public var name: String
    public var state: State
    /// The engine's name for the job, once its result gives it.
    var job: String?
    /// Whether an event has named this row's file yet.
    var isNamed = false
    var pending: PendingImport?
    /// Where the file was dropped from, to stage it again (Spec 13 §5, "The original later"); nil for a job others asked for.
    var path: String?
    /// How it was asked for: `media import "PATH" original` or `set` (Spec 13 §8).
    var importAs: MediaImportAs?
    /// Whether the command went, and its result, which names the job, hasn't come.
    var awaitsResult = false
    /// Spec 13 §7 — a job of `media optimize`.
    public var isOptimize = false
    /// Spec 13 §8 — why it waits, converts or was converted.
    public var reasons: [OptimizeReason] = []
    /// The format the engine can't play, as the engine names it: Use the Original can't bring that in.
    public var unplayable: String?
    /// Spec 13 §8 — "any file that waited or converted, one brought in with Use the Original among them": it never goes
    /// live by itself.
    var hasWaited = false

    init(id: Int, name: String, state: State, job: String? = nil, isNamed: Bool = false, pending: PendingImport? = nil) {
        self.id = id
        self.name = name
        self.state = state
        self.job = job
        self.isNamed = isNamed
        self.pending = pending
    }

    /// Whether it waits for its conversion, or is being converted: the row, and the cell it was dropped on, then offer
    /// Use the Original and Cancel (Spec 13 §8).
    public var isConversion: Bool {
        switch state {
        case .waiting, .converting: return true
        default: return false
        }
    }

    /// Whether Cancel is offered: something waits on it, or it is a conversion that can be ended (Spec 13 §5).
    public var canCancel: Bool {
        if case .song? = pending { return isConversion }
        return (pending != nil && !isOver) || isConversion
    }

    /// Whether Use the Original is offered: "a waiting or converting import", and never an Optimize (Spec 13 §8).
    public var offersOriginal: Bool { isConversion && !isOptimize }

    /// Whether it is finished, one way or another.
    public var isOver: Bool {
        switch state {
        case .copying, .importing, .waiting, .converting: return false
        default: return true
        }
    }

    /// "keeps refusals, with their reasons, until dismissed": a row that ended well leaves by itself, and so does one
    /// ended by a Cancel. One brought in as it is stays, since the file isn't what was asked for (G-280).
    public var staysUntilDismissed: Bool {
        switch state {
        case .done, .setMade, .refused("canceled"): return false
        default: return isOver
        }
    }

    /// The app's own reason for a folder it didn't send, there being nothing in it.
    static let emptyFolder = "emptyFolder"

    /// Whether the app gave it up when the connection closed: an engine still there may have gone on with it.
    var wasLost: Bool { state == .engineAway || state == .notSent(.engineEnded) }
}

/// What a cue's cell or a strip's cell says about a drop (Spec 10 §6, §7).
public enum DropNote: Equatable, Sendable {
    /// "showing the copy's progress".
    case copying(row: Int)
    /// "the cell shows the import's progress from the `media` topic, by the `job` its result names, with Cancel".
    case importing(row: Int, progress: Double?)
    /// Spec 13 §8 — "A file dropped on a cue waits for its conversion as it waits for an import now ..., and the cell says
    /// the same words with the same two buttons."
    case converting(row: Int, name: String, state: ImportRow.State)
    /// Spec 13 §8 — "The cell then says "Baptism.mov is ready" with Go Live, and Dismiss (choice OP-13)."
    case ready(name: String)
    case refused(String)
    case copyFailed(String)
    case notSent(NotSent)
    /// The drop itself was refused: the lock, a cue that takes no edit, or
    /// "several files, or a folder, are refused there, and the cell says to drop them on the pool."
    case cannot(CannotEdit)

    /// The row whose Cancel the cell offers.
    public var row: Int? {
        switch self {
        case .copying(let row), .importing(let row, _), .converting(let row, _, _): return row
        default: return nil
        }
    }
}

/// Spec 13 §8 — a file dropped on a strip cell that waited or was converted, come in: "Go Live sends the write the drop
/// would have sent. The offer goes when anything else is written to the channel, or it is cleared."
public struct LiveOffer: Equatable, Sendable {
    public var media: String
    public var name: String
    /// The channel as it was when the offer was made: another content, or none, and the offer goes.
    var was: ChannelStamp
}

/// Spec 13 §9 — what a folder of songs dropped on the pool asks: "One Set, the default, and Separate Files (choice OP-8)".
public enum FolderAnswer: Equatable, Sendable {
    case oneSet
    case separateFiles
}

/// Spec 8 §3, "Staged" — "A file dropped from outside both folders is first
/// copied by the app into its staging folder ..., outside both roots, and
/// imported from there". How a file gets there: a seam, so a test copies nothing.
public protocol MediaStager: AnyObject {
    /// Hands back the path to import: the copy's, or the file's own when it needn't be copied.
    @MainActor func stage(_ path: String, done: @escaping @MainActor (Result<String, StagingError>) -> Void)
}

public struct StagingError: Error, Equatable, Sendable {
    public var message: String

    public init(_ message: String) {
        self.message = message
    }
}

/// Spec 10 §6, "Importing" — "Files dropped on the pool from outside, or
/// chosen with Import…, are copied into the staging folder and imported with
/// `media import "PATH"` (Spec 8 §3). The header shows the jobs as the
/// `media` topic reports them, each file's progress and outcome, and keeps
/// refusals, with their reasons, until dismissed."
@MainActor
public final class MediaImports {
    private unowned let model: ShowModel
    public var stager: (any MediaStager)?
    /// Whether a dropped path is a folder; a test says so itself.
    public var isFolder: (String) -> Bool = { path in
        var folder: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &folder) && folder.boolValue
    }
    /// The files a dropped folder holds, at any depth, by their paths from it, as far as the first one `goesOn` says no to,
    /// so a folder of anything else is known by its first file; nil for one that can't be read, whose copy then says why. A
    /// test says so itself. Hidden files aren't among them.
    public var folderFiles: (_ path: String, _ goesOn: (String) -> Bool) -> [String]? = { path, goesOn in
        guard FileManager.default.isReadableFile(atPath: path), let walker = FileManager.default.enumerator(atPath: path) else { return nil }
        var files: [String] = []
        while let item = walker.nextObject() as? String {
            let name = (item as NSString).lastPathComponent
            if name.hasPrefix(".") {
                walker.skipDescendants()
                continue
            }
            guard walker.fileAttributes?[.type] as? FileAttributeType == .typeRegular else { continue }
            files.append(item)
            guard goesOn(item) else { break }
        }
        return files
    }
    /// How the window asks "Walk-in: 12 songs", One Set or Separate Files; nil is Cancel. With no window, its files come
    /// in as files.
    public var askFolder: ((_ name: String, _ songs: Int, _ answer: @escaping @MainActor (FolderAnswer?) -> Void) -> Void)?
    public private(set) var rows: [ImportRow] = []
    /// What each cue's cell says, by its list's and its own uuid; and each strip cell, by its channel.
    public private(set) var cueNotes: [String: DropNote] = [:]
    public private(set) var stripNotes: [Int: DropNote] = [:]
    /// Spec 13 §8 — the files ready to go live, by channel (choice OP-13).
    public private(set) var offers: [Int: LiveOffer] = [:]
    private var nextID = 0
    /// What a job said before a result of ours could name it, in the order the jobs were first heard of.
    private var early: [(job: String, events: [MediaEvent])] = []
    /// What a cell is told for a few seconds: a refusal, over what stands there meanwhile.
    private var said: [Place: DropNote] = [:]
    private var noteTasks: [Place: any ClockTask] = [:]

    /// Where a note stands: a cue's cell, by its list's and its own uuid, or a channel's.
    private enum Place: Hashable {
        case cue(String)
        case channel(Int)
    }

    /// The set editors waiting for songs dropped on them, by ticket; and each drop's songs still to be handed over, in the
    /// order they were dropped, whichever comes in first.
    private var songTakers: [Int: SongTaker] = [:]
    private var songDrops: [SongDrop] = []

    /// Takes a song that has come in: its id, its name, and its place in the list.
    public typealias SongTaker = @MainActor (_ id: String, _ name: String, _ place: Int) -> Void

    private struct SongDrop {
        struct Slot {
            var row: Int
            var isOver = false
            var song: (id: String, name: String)?
        }

        var ticket: Int
        /// Where in the list its next song goes.
        var place: Int
        var slots: [Slot]
    }

    /// How long a cell's last word stays, and a row that ended well.
    public static let seconds: TimeInterval = 5

    init(model: ShowModel) {
        self.model = model
    }

    public nonisolated static func key(list: String, cue: String) -> String { list + "/" + cue }

    /// The jobs the header has room for: what is under way, whose Cancel and Use the Original are wanted now, then what must
    /// be read, which has a place of its own where there are several, then what ended well (G-285).
    public func shown(limit: Int) -> [ImportRow] {
        let underWay = rows.filter { !$0.isOver }, toRead = rows.filter(\.staysUntilDismissed)
        let first = underWay.prefix(limit > 1 && !toRead.isEmpty ? limit - 1 : limit)
        let ordered = first + toRead + underWay.dropFirst(first.count) + rows.filter { $0.isOver && !$0.staysUntilDismissed }
        return Array(ordered.prefix(limit))
    }

    /// The file on its way to a channel, dropped on its cell.
    public func row(onChannel channel: Int) -> ImportRow? {
        rows.last { row in
            guard case .live(channel, _)? = row.pending else { return false }
            return !row.isOver
        }
    }

    /// The lists whose cues wait for a file: held while they do, whatever the grid browses to meanwhile, so the edit "follows
    /// the cue by its uuid" (Spec 10 §6) through a conversion of minutes.
    var awaitedLists: Set<String> {
        Set(rows.compactMap { row in
            guard case .cue(let list, _, _, _)? = row.pending, !row.isOver else { return nil }
            return list
        })
    }

    // MARK: - Starting an import

    /// Why no file can be imported now: the engine is away or silent, or the lock is on (Spec 8 §2).
    public var cannotImport: Unavailable? { model.store.cannotEdit(master: false) }

    /// Files dropped on the pool, or chosen with Import…: each is a row of its own. A folder is one row until its files are named.
    ///
    /// Spec 13 §9 — "A folder dropped on the pool that holds two or more files, all of them sound, asks first ... Any other
    /// folder comes in as files": each such folder is asked about in its turn, once everything else has started.
    @discardableResult
    public func importFiles(_ paths: [String]) -> CannotEdit? {
        if let cannot = cannotImport { return .unavailable(cannot) }
        var folders: [(path: String, songs: Int)] = []
        for path in paths {
            if askFolder != nil, let songs = songs(inFolder: path) {
                folders.append((path, songs))
            } else if isFolder(path), folderFiles(path, { _ in false })?.isEmpty == true {
                // Nothing in it to send, and so nothing the engine would ever say of it.
                nextID += 1
                rows.append(ImportRow(id: nextID, name: (path as NSString).lastPathComponent, state: .copying))
                finish(nextID, .refused(ImportRow.emptyFolder))
            } else {
                start(path, pending: nil)
            }
        }
        ask(folders[...])
        return nil
    }

    /// How many songs a folder of nothing else holds, by the files' names, or nil when it isn't one to ask about.
    func songs(inFolder path: String) -> Int? {
        guard isFolder(path) else { return nil }
        guard let files = folderFiles(path, Self.isSound), files.count >= 2, files.allSatisfy(Self.isSound) else { return nil }
        return files.count
    }

    private nonisolated static func isSound(_ path: String) -> Bool { FileKind.suggested(forPath: path) == .audio }

    private func ask(_ folders: ArraySlice<(path: String, songs: Int)>) {
        guard let folder = folders.first, let askFolder else { return }
        askFolder((folder.path as NSString).lastPathComponent, folder.songs) { [weak self] answer in
            guard let self else { return }
            // The lock may have come on, or the engine gone, while the question stood.
            if answer != nil, let cannot = self.cannotImport {
                self.model.say(.notSent(.unavailable(cannot)), at: .pool)
                return
            }
            switch answer {
            // "One Set sends `media import "PATH" set`."
            case .oneSet?: self.start(folder.path, pending: nil, as: .set)
            case .separateFiles?: self.start(folder.path, pending: nil)
            case nil: break
            }
            self.ask(folders.dropFirst())
        }
    }

    /// A file dropped on a cue, once its channel is chosen (Spec 10 §6, "Drops on the grid").
    @discardableResult
    public func importFile(_ path: String, intoCue cell: CueCell, in section: GridSection, channel: Int) -> CannotEdit? {
        if let cannot = model.cueContext(cell, in: section).edit { return cannot }
        guard let listUuid = section.listUuid, let found = model.cue(cell, in: section) else { return .missing }
        start(path, pending: .cue(listUuid: listUuid, cue: cell.uuid, channel: channel, was: CueSays.about(channel, in: found.cue)))
        return nil
    }

    /// A file dropped on a strip cell (Spec 10 §7, "Drops").
    @discardableResult
    public func importFile(_ path: String, liveOn channel: Int) -> CannotEdit? {
        if let cannot = cannotImport { return .unavailable(cannot) }
        start(path, pending: .live(channel: channel, was: ChannelStamp(model.store.channels[channel])))
        return nil
    }

    /// Replace with… (Spec 10 §6, "A tile's menu").
    @discardableResult
    public func importFile(_ path: String, replacing old: String) -> CannotEdit? {
        if let cannot = cannotImport { return .unavailable(cannot) }
        start(path, pending: .replace(old: old))
        return nil
    }

    /// Spec 13 §9 — files dropped on Edit Set…'s list: imported as any are, and handed over in the order they were dropped, a
    /// folder's songs as the Finder lists them. The ticket ends it, and counts what is on its way.
    public func openSongs(_ take: @escaping SongTaker) -> Int {
        nextID += 1
        songTakers[nextID] = take
        return nextID
    }

    /// `place` is where in the list they were let go. A folder's songs are sent one by one, and what else it holds, its cover
    /// among them, stays out: a set is made of sound.
    @discardableResult
    public func importSongs(_ paths: [String], at place: Int, for ticket: Int) -> CannotEdit? {
        if let cannot = cannotImport { return .unavailable(cannot) }
        let files = paths.flatMap { path in
            isFolder(path) ? (folderFiles(path) { _ in true } ?? []).filter(Self.isSound).sorted(by: Self.finderOrder).map { path + "/" + $0 } : [path]
        }
        // The drop is known before its files start: one refused at once ends its place in it.
        songDrops.append(SongDrop(ticket: ticket, place: place, slots: files.indices.map { SongDrop.Slot(row: nextID + 1 + $0) }))
        for file in files { start(file, pending: .song(ticket: ticket)) }
        handOver(ticket)
        return nil
    }

    /// Spec 13 §9 — "in the order the Finder lists them", a folder's own among its files, as the engine has it for One Set.
    private nonisolated static func finderOrder(_ a: String, _ b: String) -> Bool {
        let one = a.split(separator: "/"), other = b.split(separator: "/")
        for (x, y) in zip(one, other) where x != y {
            switch String(x).localizedStandardCompare(String(y)) {
            case .orderedAscending: return true
            case .orderedDescending: return false
            case .orderedSame: return x < y
            }
        }
        return one.count < other.count
    }

    /// How many of a ticket's songs are still on their way in.
    public func songsComing(for ticket: Int) -> Int {
        songDrops.filter { $0.ticket == ticket }.map(\.slots.count).reduce(0, +)
    }

    /// One of a drop's files has come in, or won't: the songs at the drop's front go to its list, in their order.
    private func songEnded(row id: Int, _ song: (id: String, name: String)?) {
        for drop in songDrops.indices {
            guard let slot = songDrops[drop].slots.firstIndex(where: { $0.row == id && !$0.isOver }) else { continue }
            songDrops[drop].slots[slot].isOver = true
            songDrops[drop].slots[slot].song = song
            handOver(songDrops[drop].ticket)
            // How many are still on their way has changed, whether this one joined or not.
            return model.changed([.jobs])
        }
    }

    private func handOver(_ ticket: Int) {
        var ready: [(id: String, name: String, place: Int)] = []
        for drop in songDrops.indices where songDrops[drop].ticket == ticket {
            while let first = songDrops[drop].slots.first, first.isOver {
                songDrops[drop].slots.removeFirst()
                guard let song = first.song else { continue }
                ready.append((song.id, song.name, songDrops[drop].place))
                songDrops[drop].place += 1
            }
        }
        songDrops.removeAll { $0.slots.isEmpty }
        // Told once the drops are as they should be: whoever takes a song may close its list, or drop more.
        for song in ready { songTakers[ticket]?(song.id, song.name, song.place) }
    }

    /// The editor closed: what was dropped on it still comes into the pool, with nothing waiting on it.
    public func closeSongs(_ ticket: Int) {
        songTakers[ticket] = nil
        songDrops.removeAll { $0.ticket == ticket }
        for index in rows.indices where rows[index].pending == .song(ticket: ticket) { rows[index].pending = nil }
        model.changed([.jobs])
    }

    private func start(_ path: String, pending: PendingImport?, as importAs: MediaImportAs? = nil) {
        nextID += 1
        var row = ImportRow(id: nextID, name: (path as NSString).lastPathComponent, state: .copying, pending: pending)
        row.path = path
        row.importAs = importAs
        rows.append(row)
        supersede(pending, by: row.id)
        stage(row.id, path)
    }

    /// Another file for the same place takes that place from one still on its way there, which goes on into the pool. One
    /// that is ready to go live stays offered until the new one is in, and is offered again if that isn't taken.
    private func supersede(_ pending: PendingImport?, by id: Int) {
        guard let pending, let place = Self.place(of: pending) else { return }
        for index in rows.indices where rows[index].id != id && !rows[index].isOver && rows[index].pending.map({ Self.isSameTarget($0, pending) }) == true {
            rows[index].pending = nil
        }
        said[place] = nil
    }

    private nonisolated static func isSameTarget(_ a: PendingImport, _ b: PendingImport) -> Bool {
        switch (a, b) {
        case (.live(let one, _), .live(let other, _)): return one == other
        case (.cue(let list, let cue, let channel, _), .cue(let otherList, let otherCue, let otherChannel, _)):
            return list == otherList && cue == otherCue && channel == otherChannel
        default: return false
        }
    }

    private func stage(_ id: Int, _ path: String) {
        tell(id)
        guard let stager else { return finish(id, .copyFailed("")) }
        stager.stage(path) { [weak self] result in
            guard let self, let index = self.index(id), !self.rows[index].isOver else { return }
            switch result {
            case .failure(let error): self.finish(id, .copyFailed(error.message))
            case .success(let staged): self.send(id, staged)
            }
        }
    }

    private func index(_ id: Int) -> Int? {
        rows.firstIndex { $0.id == id }
    }

    private func send(_ id: Int, _ path: String) {
        guard let index = index(id) else { return }
        guard model.store.cannotSend == nil, let transmit = model.transmit else { return finish(id, .engineAway) }
        rows[index].state = .importing(progress: nil)
        rows[index].awaitsResult = true
        tell(id)
        transmit(.command(.media(.importFile(path: path, as: rows[index].importAs)), source: .ui)) { [weak self] reply in
            guard let self, let index = self.index(id) else { return }
            self.rows[index].awaitsResult = false
            defer { self.settleEarly() }
            guard !self.rows[index].isOver else { return }
            guard let outcome = reply?.outcome else { return self.finish(id, .engineAway) }
            if outcome.kind == .rejected { return self.finish(id, .refused(outcome.rejection?.code ?? "")) }
            guard let job = outcome.job else { return }
            self.rows[index].job = job
            // What the job said before its result named it.
            if let place = self.early.firstIndex(where: { $0.job == job }) {
                for event in self.early.remove(at: place).events { self.event(event) }
            }
        }
    }

    // MARK: - What the engine says (Spec 8 §7 and Spec 13 §8, the `media` topic)

    /// Once no import of ours waits for its result, the jobs that are left were asked for elsewhere: they are shown too.
    private func settleEarly() {
        guard !rows.contains(where: \.awaitsResult) else { return }
        let left = early
        early = []
        for (_, events) in left {
            for event in events { show(event) }
        }
    }

    func event(_ event: MediaEvent) {
        guard event.op == "import" || event.op == "optimize", let job = event.job else { return }
        // A job no row has may be one of ours whose result is still on its way.
        guard rows.contains(where: { $0.job == job }) || !rows.contains(where: \.awaitsResult) || event.op == "optimize" else {
            if let place = early.firstIndex(where: { $0.job == job }) {
                early[place].events.append(event)
            } else {
                early.append((job, [event]))
            }
            return
        }
        show(event)
    }

    /// Brings the event's row up to date, or makes one: a folder's next file, or a job asked for from somewhere else.
    private func show(_ event: MediaEvent) {
        guard let job = event.job else { return }
        let file = event.file ?? ""
        let index: Int
        if let named = rows.lastIndex(where: { $0.job == job && $0.isNamed && $0.name == file }) {
            index = named
        } else if let first = rows.firstIndex(where: { $0.job == job && !$0.isNamed }) {
            // The row made when the file was dropped is the first file the engine names.
            index = first
            if !file.isEmpty { rows[index].name = file }
            rows[index].isNamed = true
        } else {
            nextID += 1
            var row = ImportRow(id: nextID, name: file, state: .importing(progress: nil), job: job, isNamed: true)
            row.isOptimize = event.op == "optimize"
            rows.append(row)
            index = rows.count - 1
        }
        let id = rows[index].id
        // One given up when the connection closed is still under way in an engine that never ended.
        guard !rows[index].isOver || (rows[index].wasLost && !(event.isDone && rows[index].state != .engineAway)) else { return }
        guard event.isDone else {
            let before = rows[index]
            if !event.reasons.isEmpty { rows[index].reasons = event.reasons }
            if let format = event.format { rows[index].unplayable = format }
            switch event.state {
            case "waiting":
                rows[index].state = .waiting
                rows[index].hasWaited = true
            case "converting":
                rows[index].state = .converting(progress: event.progress, secondsLeft: event.secondsLeft, paused: event.paused)
                rows[index].hasWaited = true
            default:
                rows[index].state = .importing(progress: event.progress)
            }
            // The `media` query says again what the topic said.
            if rows[index] != before || !before.isNamed { tell(id) }
            return
        }
        if let format = event.format { rows[index].unplayable = format }
        switch event.outcome {
        case "imported", "known":
            imported(id, media: event.id ?? "", known: event.outcome == "known", notConverted: event.note == "notConverted")
        case "refused":
            finish(id, .refused(event.reason ?? ""))
        default:
            finish(id, .refused(event.outcome ?? ""))
        }
    }

    /// The file is in the pool: what waited on it is sent, or said not to have been.
    private func imported(_ id: Int, media: String, known: Bool, notConverted: Bool) {
        guard let index = index(id) else { return }
        let pending = rows[index].pending
        var failure: NotSent?
        let grade = model.store.media.first { $0.id == media }?.entry.defaults.grade
        switch pending {
        case nil:
            break
        case .cue(let listUuid, let cueUuid, let channel, let was)?:
            if let list = model.store.lists[listUuid]?.list, let cue = list.cues.first(where: { $0.uuid.uuidString.lowercased() == cueUuid }) {
                if CueSays.about(channel, in: cue) == was {
                    model.edit(Edits.write(media: media, defaultGrade: grade, on: channel, cue: cue, list: list.number), at: .grid)
                } else {
                    failure = .cueChanged(channel: channel)
                }
            } else {
                failure = .cueGone
            }
        case .live(let channel, let was)?:
            if ChannelStamp(model.store.channels[channel]) != was {
                failure = .channelChanged(channel: channel)
            } else if rows[index].hasWaited {
                // Spec 13 §8 — "never goes live by itself after a conversion, which may take minutes".
                offers[channel] = LiveOffer(media: media, name: rows[index].name, was: was)
            } else {
                offers[channel] = nil
                model.goLive(imported: media, on: channel, defaultGrade: grade)
            }
        case .replace(let old)?:
            // Spec 13 §5, "The original later" — "When that comes back `known` as the very item being replaced, it stages the
            // file again and sends `media import "PATH" original`, which brings the file in as it is".
            if media == old, rows[index].importAs == nil, let path = rows[index].path {
                rows[index].importAs = .original
                rows[index].job = nil
                rows[index].isNamed = false
                rows[index].state = .copying
                return stage(id, path)
            }
            // The item itself, chosen to replace itself: there is nothing to replace.
            if media != old { model.edit(Edits.replaceMedia(old: old, new: media), at: .pool) }
        case .song?:
            // What the pool already knows to be something else isn't a song; Save checks what it doesn't know yet.
            let isSound = model.store.media.first { $0.id == media }.map { $0.entry.kind == .audio } ?? true
            songEnded(row: id, isSound ? (media, ((rows[index].name as NSString).lastPathComponent as NSString).deletingPathExtension) : nil)
        }
        if let failure { return finish(id, .notSent(failure)) }
        if media.hasPrefix(MediaID.setPrefix) { return finish(id, .setMade(known: known)) }
        finish(id, notConverted ? .notConverted : .done(known: known))
    }

    // MARK: - Use the Original and Cancel (Spec 13 §5, §8)

    /// Spec 13 §8 — "Use the Original, disabled where the engine can't play it ("Project O can't play AV1")": why it can't
    /// be pressed on this row, or nil. Under the lock the engine refuses it as it does an import.
    public enum CannotUseOriginal: Equatable, Sendable {
        case unavailable(Unavailable)
        case unplayable(format: String)
    }

    public func cannotUseOriginal(row: ImportRow) -> CannotUseOriginal? {
        if let format = row.unplayable { return .unplayable(format: format) }
        return cannotImport.map(CannotUseOriginal.unavailable)
    }

    /// Spec 13 §5 — "While a file waits or converts, `media original` drops the conversion and copies the original in as
    /// it is". Sent for the one file, as the topic names it.
    public func useOriginal(row id: Int) {
        guard let index = index(id), rows[index].offersOriginal, cannotUseOriginal(row: rows[index]) == nil, let job = rows[index].job else { return }
        model.edit(Sending([.media(.original(job: job, file: rows[index].name))]), at: .pool)
    }

    /// The pool row's Cancel. Spec 13 §5 — "Cancel, in the pool, sends `media cancel`, which ends an import that is waiting
    /// or converting. Nothing comes in." While a file is only being copied, it drops what waited on it, as a cell's does.
    public func cancelFromPool(row id: Int) {
        guard let index = index(id) else { return }
        guard rows[index].isConversion, let job = rows[index].job else { return cancel(row: id) }
        guard cannotImport == nil else { return }
        model.edit(Sending([.media(.cancel(job: job, file: rows[index].name))]), at: .pool)
    }

    // MARK: - Ready to go live (Spec 13 §8; OP-13)

    /// "Go Live sends the write the drop would have sent." A live write, so the lock leaves it working (Spec 10 §12).
    public func goLive(offerOn channel: Int) {
        guard let offer = offers[channel], model.store.cannotSend == nil else { return }
        withdraw(offerOn: channel)
        model.goLive(imported: offer.media, on: channel, defaultGrade: model.store.media.first { $0.id == offer.media }?.entry.defaults.grade)
    }

    /// Dismiss: the file stays in the pool, and the cell has nothing more to say.
    public func withdraw(offerOn channel: Int) {
        guard offers.removeValue(forKey: channel) != nil else { return }
        show(.channel(channel))
    }

    /// "The offer goes when anything else is written to the channel, or it is cleared", and when its item is deleted.
    func storeChanged(_ changes: Set<StoreChange>) {
        guard !offers.isEmpty, !changes.isDisjoint(with: [.channels, .media]), model.store.hasState else { return }
        for (channel, offer) in offers {
            let gone = model.store.media.first { $0.id == offer.media }?.isDeleted ?? false
            if gone || ChannelStamp(model.store.channels[channel]) != offer.was { withdraw(offerOn: channel) }
        }
    }

    // MARK: - Ending

    private func finish(_ id: Int, _ state: ImportRow.State) {
        guard let index = index(id) else { return }
        rows[index].state = state
        rows[index].awaitsResult = false
        tell(id)
        let pending = rows[index].pending
        rows[index].pending = nil
        if case .song? = pending { songEnded(row: id, nil) }
        // The list its cue is in was held for it.
        if case .cue? = pending { model.holdListsAgain() }
        if !rows[index].staysUntilDismissed {
            // A row that ended well leaves by itself.
            model.later(Self.seconds) { [weak self] in
                self?.rows.removeAll { $0.id == id }
                self?.model.changed([.jobs])
            }
        }
    }

    /// "Cancel drops the pending edit, and the import still finishes into the pool".
    public func cancel(row id: Int) {
        guard let index = index(id), let pending = rows[index].pending else { return }
        rows[index].pending = nil
        if let place = Self.place(of: pending) { show(place) }
        if case .cue = pending { model.holdListsAgain() }
        model.changed([.jobs])
    }

    /// A refusal is dismissed.
    public func dismiss(row id: Int) {
        rows.removeAll { $0.id == id && $0.isOver }
        model.changed([.jobs])
    }

    public func dismissAll() {
        rows.removeAll(where: \.isOver)
        model.changed([.jobs])
    }

    /// "the engine ending drops it too and may lose the import, so the cell says to drop the file again."
    func engineEnded() {
        early = []
        for row in rows where !row.isOver {
            if row.pending != nil {
                finish(row.id, .notSent(.engineEnded))
            } else {
                finish(row.id, .engineAway)
            }
        }
    }

    // MARK: - What the cells say

    /// Says something on a cue's cell that isn't about an import: a refusal of the drop itself.
    public func say(_ note: DropNote, onCue key: String) { say(note, at: .cue(key)) }

    public func say(_ note: DropNote, onChannel channel: Int) { say(note, at: .channel(channel)) }

    /// For its few seconds; then the cell says again what stands there, a file on its way or one ready to go live.
    private func say(_ note: DropNote, at place: Place) {
        said[place] = note
        noteTasks[place]?.cancel()
        noteTasks[place] = model.later(Self.seconds) { [weak self] in
            self?.said[place] = nil
            self?.noteTasks[place] = nil
            self?.show(place)
        }
        show(place)
    }

    private nonisolated static func place(of pending: PendingImport) -> Place? {
        switch pending {
        case .cue(let list, let cue, _, _): return .cue(key(list: list, cue: cue))
        case .live(let channel, _): return .channel(channel)
        case .replace, .song: return nil
        }
    }

    /// Brings a cell's note up to date: what it was told a moment ago, or else what stands there.
    private func show(_ place: Place) {
        let note = said[place] ?? standing(at: place)
        switch place {
        case .cue(let key): cueNotes[key] = note
        case .channel(let channel): stripNotes[channel] = note
        }
        model.changed([.dropNotes])
    }

    /// The last file on its way to the place, or on a channel the one ready to go live there.
    private func standing(at place: Place) -> DropNote? {
        if let row = rows.last(where: { !$0.isOver && $0.pending.flatMap(Self.place) == place }) {
            switch row.state {
            case .copying: return .copying(row: row.id)
            case .importing(let progress): return .importing(row: row.id, progress: progress)
            default: return .converting(row: row.id, name: row.name, state: row.state)
            }
        }
        if case .channel(let channel) = place { return offers[channel].map { .ready(name: $0.name) } }
        return nil
    }

    /// Brings the pool's header, and the cell the row's drop landed on, up to date with the row.
    private func tell(_ id: Int) {
        guard let index = index(id) else { return }
        let row = rows[index]
        model.changed([.jobs])
        guard let place = row.pending.flatMap(Self.place) else { return }
        switch row.state {
        case .refused(let reason): say(.refused(reason), at: place)
        case .copyFailed(let message): say(.copyFailed(message), at: place)
        case .engineAway: say(.notSent(.engineEnded), at: place)
        case .notSent(let why): say(.notSent(why), at: place)
        default: show(place)
        }
    }
}
