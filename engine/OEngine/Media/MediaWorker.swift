// OEngine — Spec 8 §2–§4, the media worker: the walk and import, off the control and render threads.

import Foundation
import OCore
import OFormats

/// Spec 8 §4 — the walk's first look: every file in the folders it reads,
/// its size and date, before anything is hashed. Presence follows it at
/// once: a file that went is missing from the next build.
public struct MediaListing: Sendable {
    public var folders: Set<MediaFolder>
    public var files: [MediaLocation: MediaFileStat]
    public var overrideTargets: Set<MediaLocation>
    /// Spec 8 §5 — the poster files in each folder's `.posters/`, which the
    /// walk skips as media: what the poster loader and the thumbnail
    /// versions know of posters (a change there "makes it look again").
    public var posters: Set<MediaLocation> = []
}

/// Spec 8 §6 — what a parked `media delete` or `media undelete` asks of the
/// worker for one item.
public struct MediaMove: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// "The worker moves the item's file, and any identical copy the walk found, to the Trash."
        case trash([MediaLocation])
        /// "moves the files back to where they came from ... and checks each file against the id".
        case restore([MediaTrashedFile])
    }

    public var id: String
    public var kind: Kind
    /// The entry's own size and date, which confirm a restored file's id
    /// without hashing it (Spec 8 §2, "otherwise from the entry's own size
    /// and date when they match").
    public var size: Int?
    public var modified: String?

    public init(id: String, kind: Kind, size: Int? = nil, modified: String? = nil) {
        self.id = id
        self.kind = kind
        self.size = size
        self.modified = modified
    }

    /// The locations whose files this move takes away while it runs, which
    /// the walk doesn't count as gone (the plan's "in-flight moves hidden
    /// from the walk").
    public var locations: [MediaLocation] {
        switch kind {
        case .trash(let locations): return locations
        case .restore(let files): return files.map(\.location)
        }
    }
}

/// Spec 8 §4 — what the walk found, ready for its rules on the control thread.
public struct MediaFindings: Sendable {
    public var folders: Set<MediaFolder>
    public var found: [MediaLocation: MediaFound]
    public var overrideTargets: Set<MediaLocation>
}

/// Spec 8 §2 — "The engine does all of it (M1). Importing, walking the
/// media folders, hashing, reading metadata ... happen in the engine
/// process, on a worker at background priority, never on the control or
/// render threads (Spec 4 §3)."
///
/// The worker reads the disk and writes copies; it never changes an index.
/// What it finds goes to the control thread as reports, which a build takes
/// in "through the one queue" (Spec 8 §2) and applies against the indexes as
/// they are then, so an import and a walk never race an edit. Walks and
/// imports run one at a time, in the order asked, so a walk always sees the
/// copies of the imports before it. The control thread hands the worker
/// what it applied (`adopt`), which the worker reads to decide what to hash,
/// read and copy.
public final class MediaWorker: @unchecked Sendable {
    /// Spec 8 §11 — "Free space, the watcher's events, the Trash and the
    /// clock are seams, so the tests run without real volumes or waits."
    public struct Seams: Sendable {
        /// The wall clock: the two seconds a file must hold, and `addedAt`.
        public var now: @Sendable () -> Date
        /// Run something later on another thread: the walk again once the
        /// files still being written have held for two seconds. Tests leave it out.
        public var schedule: (@Sendable (TimeInterval, @escaping @Sendable () -> Void) -> Void)?
        /// Spec 8 §3 — "found by opening the file".
        public var probe: any MediaProbe
        /// The free bytes of the volume a folder is on.
        public var freeBytes: @Sendable (URL) -> Int64?
        /// Spec 4 §10 — background work waits while the render thread is skipping aux passes.
        public var blocked: @Sendable () -> Bool
        /// Tests only: runs with a file's source once it is hashed, before its
        /// copy is made (Spec 8 §11, "a file changed mid-import is refused").
        public var beforeCopy: (@Sendable (URL) -> Void)?
        /// Spec 8 §5 — "the frame at the video's default in-point ... taken exactly".
        public var frames: any MediaFrames
        /// Spec 8 §6 — where `media delete` moves files, and `media undelete` finds them.
        public var trash: any MediaTrash
        /// Spec 13 §6 — what converts a file; without one, a file that needs it can't be converted.
        public var converter: (any MediaConverting)?

        public init(now: @escaping @Sendable () -> Date = { Date() },
                    schedule: (@Sendable (TimeInterval, @escaping @Sendable () -> Void) -> Void)? = nil,
                    probe: any MediaProbe = AVMediaProbe(),
                    freeBytes: @escaping @Sendable (URL) -> Int64? = MediaWorker.freeBytes,
                    blocked: @escaping @Sendable () -> Bool = { false },
                    beforeCopy: (@Sendable (URL) -> Void)? = nil,
                    frames: any MediaFrames = AVMediaFrames(),
                    trash: any MediaTrash = SystemTrash(),
                    converter: (any MediaConverting)? = nil) {
            self.converter = converter
            self.now = now
            self.schedule = schedule
            self.probe = probe
            self.freeBytes = freeBytes
            self.blocked = blocked
            self.beforeCopy = beforeCopy
            self.frames = frames
            self.trash = trash
        }

        /// The engine's own: the real clock, a timer, AVFoundation, the volume's free space, and the engine's own program
        /// to convert with.
        public static func live(blocked: @escaping @Sendable () -> Bool = { false }, converter: (any MediaConverting)? = nil) -> Seams {
            Seams(schedule: { delay, work in DispatchQueue.global(qos: .background).asyncAfter(deadline: .now() + delay, execute: work) },
                  blocked: blocked, converter: converter)
        }
    }

    /// What the control thread last applied.
    public struct Snapshot: Sendable {
        public var library: MediaIndex
        public var machine: MediaLocalIndex
        public var libraryWritable: Bool
        public var importFolder: String
        public var cache: MediaCache
        public var missing: Set<String>
        /// Spec 8 §2 — what is known of each location, for each entry's own presence.
        public var files: [MediaLocation: MediaFileState]
        /// Spec 13 §2 — `machine.optimizeOnImport`: whether an import converts a file that needs it.
        public var optimizeOnImport: Bool
        /// What the worker's own imports have reported and this doesn't hold yet (`current()`).
        var reported = Reported()

        public init(library: MediaIndex = MediaIndex(), machine: MediaLocalIndex = MediaLocalIndex(), libraryWritable: Bool = false,
                    importFolder: String = "imports", cache: MediaCache = MediaCache(), missing: Set<String> = [],
                    files: [MediaLocation: MediaFileState] = [:], optimizeOnImport: Bool = true) {
            self.optimizeOnImport = optimizeOnImport
            self.library = library
            self.machine = machine
            self.libraryWritable = libraryWritable
            self.importFolder = importFolder
            self.cache = cache
            self.missing = missing
            self.files = files
        }

        func entry(_ id: String) -> MediaEntry? {
            MediaResolver.entry(for: id, library: library, machine: machine)?.entry
        }

        /// The entry whose path is this location, if one holds it.
        func entry(at location: MediaLocation) -> MediaEntry? {
            switch location.folder {
            case .mediaRoot: return library.entries.first { $0.path == location.path && !$0.isDeleted }
            case .machineMedia: return machine.entries.first { $0.path == location.path && !$0.isDeleted }
            case .absolute: return nil
            }
        }

        /// The entry whose path each location is, for a whole walk at once.
        func holders() -> [MediaLocation: MediaEntry] {
            var out: [MediaLocation: MediaEntry] = [:]
            for e in library.entries where !e.isDeleted {
                if let location = MediaLocation(.mediaRoot, e.path), out[location] == nil { out[location] = e }
            }
            for e in machine.entries where !e.isDeleted {
                if let location = MediaLocation(.machineMedia, e.path), out[location] == nil { out[location] = e }
            }
            return out
        }
    }

    /// What the worker hands the control thread.
    public enum Report: Sendable {
        case listed(MediaListing)
        case walked(MediaFindings)
        /// Spec 8 §7 — a `media` event's own fields, for the topic.
        case event([String: JSONValue])
        /// Spec 8 §3 — a file from outside both folders, copied in, or
        /// converted (Spec 13 §5); `note` is `notConverted` on one that couldn't
        /// be and was brought in as it is.
        case copied(job: String, file: String, MediaImport.Copied, note: String?)
        /// Spec 13 §5, step 1 — nothing copied: the item `id` takes the place of the converted item made from it, which has gone.
        case takesPlace(job: String, file: String, id: String, of: String)
        /// Spec 13 §7 — an Optimize's new file, checked and in the old one's folder.
        case optimized(job: String, file: String, id: String, source: CommandSource, MediaImport.Copied)
        /// Spec 13 §7 — an Optimize that came to nothing.
        case notOptimized(job: String, file: String, MediaImportRefusal, String?)
        /// Spec 8 §3 — a file's outcome, decided with nothing copied.
        case decided(job: String, file: String, MediaImportOutcome)
        /// Spec 13 §9 — the files of a folder that is to be a set, "in the order the Finder lists them", before any of them
        /// is brought in; the folder's name, and the pool's folder the set goes in.
        case folder(job: String, name: String, folder: String, files: [String])
        /// Spec 8 §3 — a file already in a folder, which the walk indexes where it is.
        case inPlace(job: String, file: String, MediaLocation)
        /// Spec 8 §5 — posters made (or that failed), and the old files that
        /// went once the new ones were written. Spec 4 §10 as corrected
        /// 2026-12-08 (Area 26) — `pictures`, the thumbnail frames' PNGs
        /// written, which name nothing in an entry but are poster files the
        /// thumbnails are drawn against from the moment they are written.
        case posters(made: [MediaPosters.Made], removed: [MediaLocation], pictures: [MediaLocation])
        /// Spec 8 §5 — the pool tiles there now, by name, after a pass drew some.
        case tiles(Set<String>)
        /// Spec 8 §6 — a park's files moved, by id: where each came from and
        /// where it went; or why not, every file already moved put back.
        case moved(park: Int, Result<[String: [MediaTrashedFile]], Rejection>)
        /// Spec 8 §6 — a park's files are back where they were.
        case undone(park: Int)
    }

    /// Spec 8 §4 — "A file is read once its size and modification date have held for two seconds".
    public static let settle: TimeInterval = 2
    /// Spec 8 §3 — "An import that would leave less than 1 GB free on its volume is refused".
    public static let reserve: Int64 = 1_000_000_000

    /// Spec 8 §2 — the media root and `machine/media/`; Spec 10 §11 — "Changing
    /// the media root" applies at once (Area 17): the next walk reads the new
    /// one (`setFolders`).
    public var folders: MediaFolders {
        foldersLock.lock()
        defer { foldersLock.unlock() }
        return currentFolders
    }
    private var currentFolders: MediaFolders
    private let foldersLock = NSLock()
    let machineRoot: URL?
    let staging: URL?
    let seams: Seams
    let log: EngineLog
    /// Spec 13 §5 — the files waiting to be converted, and the one that is being.
    let line = ConversionLine()
    private let queue = DispatchQueue(label: "o.engine.media", qos: .background)
    /// Spec 8 §6 — "the worker's urgent queue, ahead of all background work": Trash moves.
    private let urgent = DispatchQueue(label: "o.engine.media.urgent", qos: .userInitiated)
    private let lock = NSLock()
    private var snapshot = Snapshot()
    private var reports: [Report] = []
    private var walkQueued = false
    private var walkScheduled = false
    private var postersQueued = false
    /// Work that waits for nothing but the file in hand: what a person asked for now, and a conversion that has ended.
    private var ahead: [@Sendable () -> Void] = []
    private var hashes = 0
    private var submissions = 0

    /// How many files the worker has hashed, for the tests of the cache (Spec 8 §11).
    public var hashCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return hashes
    }

    func countHash() {
        lock.lock()
        hashes += 1
        lock.unlock()
    }

    // On the queue only.
    struct Memo {
        var stat: MediaFileStat
        var id: String?
        var read: MediaRead?
        var notYet = false
        /// Spec 13 §5 — "The walk reads it, once": whether this file was opened for its facts alone, and what it found.
        var askedFacts = false
        var facts: MediaFacts?
    }
    var memo: [MediaLocation: Memo] = [:]
    /// What an import has reported, until the control thread's snapshot holds it. It goes as that snapshot is published, and
    /// not when the worker next looks at one: an item deleted before that look would be remembered for good, so its file
    /// dropped again would be called known, or come in under a second name. Behind `lock`.
    struct Reported {
        /// Its ids.
        var ids: Set<String> = []
        /// The paths its copies took.
        var claimed: Set<MediaLocation> = []
        /// Spec 13 §5 — the originals of its converted files, each with the item it became.
        var converted: [String: String] = [:]

        mutating func forget(_ snap: Snapshot) {
            if !converted.isEmpty { converted = converted.filter { snap.entry($0.value) == nil } }
            if !ids.isEmpty { ids = ids.filter { snap.entry($0) == nil } }
            if !claimed.isEmpty { claimed = claimed.filter { snap.entry(at: $0) == nil } }
        }
    }
    private var reportedNow = Reported()

    func remember(_ change: (inout Reported) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        change(&reportedNow)
    }
    /// Spec 8 §5 — posters whose extraction failed this run, with their
    /// video's size and date then: tried again only once that file changes.
    var failedPosters: [MediaLocation: (source: MediaLocation, stat: MediaFileStat?)] = [:]
    /// Whether the tiles there have been reported since launch.
    private var tilesReported = false
    /// Tiles that couldn't be drawn this run, with their source's size and
    /// date then: drawn again only once that file changes.
    private var failedTiles: [String: MediaFileStat?] = [:]

    /// Spec 10 §11 — a new media root: what the worker reads from now on. The
    /// caller asks for a walk, which lists it and reports what it finds.
    public func setFolders(_ folders: MediaFolders) {
        foldersLock.lock()
        currentFolders = folders
        foldersLock.unlock()
    }

    public init(folders: MediaFolders, machineRoot: URL?, staging: URL?, seams: Seams = .live(), log: EngineLog) {
        currentFolders = folders
        self.machineRoot = machineRoot
        self.staging = staging
        self.seams = seams
        self.log = log
    }

    // MARK: - The control thread's side

    /// The indexes, mode, import folder, cache and missing set the control
    /// thread applied, for the worker to read.
    public func adopt(_ next: Snapshot) {
        lock.lock()
        snapshot = next
        reportedNow.forget(next)
        lock.unlock()
    }

    func current() -> Snapshot {
        lock.lock()
        defer { lock.unlock() }
        var now = snapshot
        // The two together: what leaves the one is in the other.
        now.reported = reportedNow
        return now
    }

    /// Spec 8 §4 — "The engine walks the media root and `machine/media/` at
    /// launch, on `media rebuild`, and whenever its watcher reports a change
    /// under either folder". Asks made while a walk waits are one walk.
    public func requestWalk() {
        lock.lock()
        let queued = walkQueued
        walkQueued = true
        lock.unlock()
        guard !queued else { return }
        enqueue { [self] in
            lock.lock()
            walkQueued = false
            lock.unlock()
            walk()
        }
    }

    /// Spec 8 §5 — "by the walk when one is missing": the posters and tiles
    /// the indexes as last adopted lack, made now. Asks made while a pass
    /// waits are one pass.
    public func requestPosters() {
        lock.lock()
        let queued = postersQueued
        postersQueued = true
        lock.unlock()
        guard !queued else { return }
        enqueue { [self] in
            lock.lock()
            postersQueued = false
            lock.unlock()
            posterPass()
        }
    }

    /// Spec 8 §3 — `media import "PATH"`, the job its result named.
    /// Spec 13 §5 — with `original`, every file comes in as it is; §9 — with
    /// `asSet`, a folder's files are told of first, for the set they make.
    public func importPath(job: String, path: String, original: Bool = false, asSet: Bool = false) {
        enqueue { [self] in runImport(job: job, path: path, original: original, asSet: asSet) }
    }

    /// Spec 8 §4 — write the cache the control thread applied.
    public func persist(_ cache: MediaCache) {
        enqueue { [self] in
            guard let machineRoot else { return }
            let path = DocumentKind.mediaCache.fixedPath ?? "media-cache.json"
            do {
                try LocalFiles.execute(WritePlan(operations: [.replace(path: path, data: Writer.data(for: .mediaCache(cache)))]), in: machineRoot)
            } catch {
                log.error("could not write the media cache: \(error)")
            }
        }
    }

    /// Spec 8 §3 — "empties the folder at launch".
    public func emptyStaging() {
        enqueue { [self] in
            guard let staging, let items = try? FileManager.default.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil) else { return }
            for item in items { try? FileManager.default.removeItem(at: item) }
        }
    }

    /// Spec 8 §4 — the posters of the entries the launch pruned, and their
    /// pool tiles. Only files in a `.posters/` folder or among the tiles are
    /// ever removed.
    public func removePosters(_ locations: [MediaLocation], tilesOf ids: [String] = []) {
        enqueue { [self] in
            for location in locations where location.path.hasPrefix(MediaPosters.posterFolder + "/") {
                guard let url = folders.url(for: location) else { continue }
                try? FileManager.default.removeItem(at: url)
            }
            if let tiles = tilesFolder, !ids.isEmpty {
                for name in (try? FileManager.default.contentsOfDirectory(atPath: tiles.path)) ?? []
                where ids.contains(where: { MediaPosters.belongs(name, to: $0) }) {
                    try? FileManager.default.removeItem(at: tiles.appendingPathComponent(name))
                }
            }
        }
    }

    /// Whether anything waits for the control thread to take it.
    public var hasReports: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !reports.isEmpty
    }

    /// Everything reported since the last call, in order.
    public func takeReports() -> [Report] {
        lock.lock()
        defer { lock.unlock() }
        let out = reports
        reports.removeAll()
        return out
    }

    /// Wait until the worker has done everything asked so far, and what that
    /// work asked for in turn (an import in place asks for a walk).
    public func waitUntilIdle() {
        while true {
            let before = submitted
            urgent.sync {}
            queue.sync {}
            if submitted == before { return }
        }
    }

    /// Everything the worker does goes through here, one piece at a time.
    func enqueue(_ work: @escaping @Sendable () -> Void) {
        lock.lock()
        submissions += 1
        lock.unlock()
        queue.async(execute: work)
    }

    /// Runs before what else is queued: between two files of an import, and a
    /// walk stops for it and starts again. Spec 13 §5 — "for the Sunday morning
    /// when a file is wanted now".
    func enqueueAhead(_ work: @escaping @Sendable () -> Void) {
        lock.lock()
        submissions += 1
        ahead.append(work)
        lock.unlock()
        queue.async { [self] in runAhead() }
    }

    /// On the queue, between two pieces of work that don't depend on what is in the folders between them.
    private func runAhead() {
        while true {
            lock.lock()
            let next = ahead.isEmpty ? nil : ahead.removeFirst()
            lock.unlock()
            guard let next else { return }
            next()
        }
    }

    private var hasAhead: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !ahead.isEmpty
    }

    private func enqueueUrgent(_ work: @escaping @Sendable () -> Void) {
        lock.lock()
        submissions += 1
        lock.unlock()
        urgent.async(execute: work)
    }

    private var submitted: Int {
        lock.lock()
        defer { lock.unlock() }
        return submissions
    }

    func report(_ report: Report) {
        lock.lock()
        reports.append(report)
        lock.unlock()
    }

    func waitWhileBlocked() {
        var waited = 0
        while seams.blocked(), waited < 200 {
            Thread.sleep(forTimeInterval: 0.05)
            waited += 1
        }
    }

    // MARK: - The walk (Spec 8 §4)

    private func walk() {
        let snap = current()
        let now = seams.now().timeIntervalSince1970
        var stats: [MediaLocation: (stat: MediaFileStat, modified: Double)] = [:]
        var walked: Set<MediaFolder> = []
        for folder in [MediaFolder.mediaRoot, .machineMedia] {
            guard let root = folders.folder(folder) else { continue }
            walked.insert(folder)
            list(root, folder, into: &stats)
        }
        // Spec 8 §2 — the files overrides point at: skipped as entries, read for their entry's presence.
        var targets: Set<MediaLocation> = []
        for value in snap.machine.overrides.values {
            guard let target = MediaLocation.override(value) else { continue }
            targets.insert(target)
            if target.folder == .absolute, let url = folders.url(for: target) {
                walked.insert(.absolute)
                if let found = LocalFiles.mediaStatTime(url) { stats[target] = found }
            }
        }
        var posters: Set<MediaLocation> = []
        for folder in [MediaFolder.mediaRoot, .machineMedia] where walked.contains(folder) {
            posters.formUnion(posterFiles(in: folder))
        }
        report(.listed(MediaListing(folders: walked, files: stats.mapValues(\.stat), overrideTargets: targets, posters: posters)))
        report(.event(["op": .string("walk"), "state": .string("started"), "files": .number(Double(stats.count))]))

        var found: [MediaLocation: MediaFound] = [:]
        let holders = snap.holders()
        let factsKnown = Set(snap.cache.factsByID.filter { $0.value.hardwareDecoder != nil }.keys)
        var settles: Double?
        let locations = stats.keys.sorted()
        var lastProgress = Date.distantPast
        for (index, location) in locations.enumerated() {
            guard let (stat, modified) = stats[location], let url = folders.url(for: location) else { continue }
            waitWhileBlocked()
            // What comes in now isn't in this walk's list, so the walk starts again after it; what it has hashed it remembers.
            if hasAhead {
                requestWalk()
                return
            }
            if now - modified < Self.settle {
                found[location] = .pending
                settles = min(settles ?? .infinity, modified + Self.settle)
                continue
            }
            if let result = identify(location, url: url, stat: stat, snap: snap, holders: holders, factsKnown: factsKnown) {
                found[location] = result
            }
            if Date().timeIntervalSince(lastProgress) > 0.5 {
                lastProgress = Date()
                report(.event(["op": .string("walk"), "state": .string("hashing"),
                               "progress": .number(Double(index + 1) / Double(max(1, locations.count)))]))
            }
        }
        report(.walked(MediaFindings(folders: walked, found: found, overrideTargets: targets)))
        // Spec 13 §8 — how many videos' facts it read, so an app that has asked for the pool asks again (G-287).
        let read = found.values.filter { if case .file(let file) = $0, file.facts != nil { return !factsKnown.contains(file.id) } else { return false } }.count
        report(.event(["op": .string("walk"), "state": .string("done")].merging(read > 0 ? ["read": .number(Double(read))] : [:]) { $1 }))
        // Spec 8 §4 — a file still being written is read by a later walk, once it has held for two seconds.
        if let settles, let schedule = seams.schedule {
            lock.lock()
            let already = walkScheduled
            walkScheduled = true
            lock.unlock()
            if !already {
                schedule(max(0.1, settles - now + 0.05)) { [self] in
                    lock.lock()
                    walkScheduled = false
                    lock.unlock()
                    requestWalk()
                }
            }
        }
    }

    /// Spec 8 §4 — "What it skips: hidden files and folders (names starting
    /// with a dot, so `.posters/`), a sync tool's temporary files (Spec 1 §5),
    /// `fonts/` (Spec 1 §7)", and symbolic links, which it doesn't follow.
    private func list(_ root: URL, _ folder: MediaFolder, into stats: inout [MediaLocation: (stat: MediaFileStat, modified: Double)]) {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return }
        let base = root.standardizedFileURL.path + "/"
        for case let item as URL in walker {
            let full = item.standardizedFileURL.path
            guard full.hasPrefix(base) else { continue }
            let relative = String(full.dropFirst(base.count))
            let values = try? item.resourceValues(forKeys: Set(keys))
            if values?.isSymbolicLink == true { continue }
            if values?.isDirectory == true {
                if FileLayout.isIgnored(path: relative) || (folder == .mediaRoot && relative == "fonts") { walker.skipDescendants() }
                continue
            }
            guard values?.isRegularFile == true, !FileLayout.isIgnored(path: relative),
                  let location = MediaLocation(folder, relative), let stat = LocalFiles.mediaStatTime(item) else { continue }
            stats[location] = stat
        }
    }

    /// Spec 8 §2 — "The hash is known from this machine's cache record for
    /// that location when the file's size and modification date match it,
    /// otherwise from the entry's own size and date when they match,
    /// otherwise by hashing the file"; and the file is read when no index
    /// holds its id or its entry lacks metadata. Nil when it can't be read.
    /// Spec 13 §5 — "What the check read is about the file and this Mac ...
    /// The walk reads it, once, for the videos already there": a video none of
    /// whose records has it is opened for that alone, and one that doesn't open
    /// is what it was.
    private func identify(_ location: MediaLocation, url: URL, stat: MediaFileStat, snap: Snapshot,
                          holders: [MediaLocation: MediaEntry], factsKnown: Set<String>) -> MediaFound? {
        var known = memo[location].flatMap { $0.stat == stat ? $0 : nil }
        if known?.notYet == true { return .pending }
        var id = known?.id
        if id == nil { id = snap.cache.hash(at: location, size: stat.size, modified: stat.modified) }
        if id == nil, let entry = holders[location], entry.size == stat.size, entry.modified == stat.modified { id = entry.id }
        if id == nil {
            countHash()
            guard let hashed = MediaHashing.identity(of: url) else {
                // A slide that doesn't parse yet, or a file that can't be read now: left for a later walk.
                memo[location] = Memo(stat: stat, notYet: true)
                return .pending
            }
            guard LocalFiles.mediaStat(url) == stat else { return .pending }
            id = hashed
        }
        guard let id else { return nil }
        var read = known?.read
        let entry = snap.entry(id)
        let wantsRead = (entry == nil && !snap.reported.ids.contains(id)) || entry.map(Self.lacksMetadata) == true
        if wantsRead, read == nil {
            guard let probed = seams.probe.read(url) else {
                // "a file that doesn't open yet as a kind v1 takes ... is left for a later walk".
                memo[location] = Memo(stat: stat, id: id, notYet: true)
                return .pending
            }
            read = probed
        }
        var next = Memo(stat: stat, id: id, read: read, askedFacts: known?.askedFacts ?? false, facts: known?.facts)
        // One whose hardware decoder couldn't be asked about is asked again at the next launch.
        if !wantsRead, entry?.kind == .video, !factsKnown.contains(id), !next.askedFacts {
            next.askedFacts = true
            next.facts = read?.metadata?.facts ?? seams.probe.read(url)?.metadata?.facts
        }
        memo[location] = next
        return .file(MediaFoundFile(id: id, size: stat.size, modified: stat.modified, read: wantsRead ? read : nil, facts: next.facts))
    }

    static func lacksMetadata(_ e: MediaEntry) -> Bool {
        switch e.kind {
        case .video: return e.durationMs == nil || e.width == nil || e.height == nil || e.codec == nil
        case .image: return e.width == nil || e.height == nil
        case .audio: return e.durationMs == nil
        case .audioSet, .slide, .template: return false
        }
    }

    // MARK: - Import (Spec 8 §3)

    /// Spec 8 §3 — `media import "PATH"`: a file or a folder. "A dropped
    /// folder imports its files recursively and keeps its subfolders under
    /// the import folder ... Hidden files and folders are skipped, and a file
    /// v1 doesn't take is refused without stopping the rest." A PATH already
    /// in the media root or `machine/media/` is "Indexed where it is", by the
    /// walk it asks for.
    private func runImport(job: String, path: String, original: Bool, asSet: Bool) {
        let source = URL(fileURLWithPath: path).standardizedFileURL
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: source.path, isDirectory: &isFolder) else {
            report(.decided(job: job, file: source.lastPathComponent, .refused(.changed, nil)))
            return
        }
        var files: [(url: URL, name: String, subfolder: String)] = []
        if isFolder.boolValue {
            let parent = source.deletingLastPathComponent().path + "/"
            let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey]
            if let walker = FileManager.default.enumerator(at: source, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) {
                for case let item as URL in walker {
                    let values = try? item.resourceValues(forKeys: Set(keys))
                    guard values?.isRegularFile == true, values?.isSymbolicLink != true else { continue }
                    let full = item.standardizedFileURL.path
                    let relative = full.hasPrefix(parent) ? String(full.dropFirst(parent.count)) : item.lastPathComponent
                    let subfolder = (relative as NSString).deletingLastPathComponent
                    files.append((item.standardizedFileURL, relative, subfolder))
                }
            }
            if asSet {
                files.sort { Self.finderOrder($0.name, $1.name) }
                let folder = location(of: source)?.path ?? directory(source.lastPathComponent, in: current())
                report(.folder(job: job, name: source.lastPathComponent, folder: folder, files: files.map(\.name)))
            } else {
                files.sort { $0.name < $1.name }
            }
        } else {
            files = [(source, source.lastPathComponent, "")]
        }
        // A folder with nothing in it still ends its job, for whoever asked.
        if isFolder.boolValue, files.isEmpty, !asSet { report(.decided(job: job, file: source.lastPathComponent, .refused(.unsupported, "a folder with no files in it"))) }
        var inPlace = false
        for file in files {
            if let location = location(of: file.url) {
                report(.inPlace(job: job, file: file.name, location))
                inPlace = true
            } else {
                importFile(job: job, file: file.name, url: file.url, subfolder: file.subfolder, original: original)
            }
            runAhead()
        }
        if isFolder.boolValue, isStaged(source) { removeEmptyFolders(source) }
        if inPlace { requestWalk() }
    }

    /// The folder an import's files go into, relative to its media folder.
    private func directory(_ subfolder: String, in snap: Snapshot) -> String {
        [snap.importFolder, subfolder].filter { !$0.isEmpty }.joined(separator: "/")
    }

    /// Spec 13 §9 — "in the order the Finder lists them": by name as a person
    /// reads it, `Song 2` before `Song 10`, a folder's own among its files.
    static func finderOrder(_ a: String, _ b: String) -> Bool {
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

    /// The location of a file already in the media root or `machine/media/`.
    func location(of url: URL) -> MediaLocation? {
        let path = DiskWatcher.realPath(url)
        for folder in [MediaFolder.mediaRoot, .machineMedia] {
            guard let root = folders.folder(folder) else { continue }
            let base = DiskWatcher.realPath(root) + "/"
            if path.hasPrefix(base) { return MediaLocation(folder, String(path.dropFirst(base.count))) }
        }
        return nil
    }

    func isStaged(_ url: URL) -> Bool {
        guard let staging else { return false }
        return DiskWatcher.realPath(url).hasPrefix(DiskWatcher.realPath(staging) + "/")
    }

    func event(_ job: String, _ file: String, _ state: String, op: String = "import", progress: Double? = nil, more: [String: JSONValue] = [:]) {
        var fields: [String: JSONValue] = ["job": .string(job), "op": .string(op), "file": .string(file), "state": .string(state)]
        if let progress { fields["progress"] = .number((progress * 100).rounded() / 100) }
        report(.event(fields.merging(more) { $1 }))
    }

    /// One file from outside both folders: "Staged ... Hash first ... The
    /// kind ... Copy ... Index" (Spec 8 §3), with converting in place of the
    /// copy for one that needs it (Spec 13 §5), which waits in line for it.
    private func importFile(job: String, file: String, url: URL, subfolder: String, original: Bool) {
        let staged = isStaged(url)
        func done(_ outcome: MediaImportOutcome) {
            report(.decided(job: job, file: file, outcome))
            // "removes a staged file once its import is done".
            if staged { try? FileManager.default.removeItem(at: url) }
        }
        // 2. Hash first.
        event(job, file, "hashing", progress: 0)
        guard let before = LocalFiles.mediaStat(url) else { return done(.refused(.changed, nil)) }
        var last = Date()
        countHash()
        let identity = MediaHashing.identity(of: url) { share in
            if Date().timeIntervalSince(last) > 0.25 {
                last = Date()
                self.event(job, file, "hashing", progress: share)
            }
        }
        guard let id = identity, LocalFiles.mediaStat(url) == before else { return done(.refused(.changed, nil)) }
        let snap = current()
        let place: Place
        switch self.place(for: id, original: original, in: snap) {
        case .copy(let into): place = into
        case .done(let outcome): return done(outcome)
        case .takesPlace(let present, let gone):
            report(.takesPlace(job: job, file: file, id: present, of: gone))
            if staged { try? FileManager.default.removeItem(at: url) }
            return
        }
        // 3. The kind, for a new item: "found by opening the file"; and Spec 13 §2, whether it is to be converted.
        var metadata: MediaMetadata?
        if place.bringsBack == nil {
            let read = seams.probe.read(url)
            switch MediaImport.treatment(of: read, size: before.size, bringsBack: false, original: original, optimize: snap.optimizeOnImport) {
            case .copy: metadata = read?.metadata
            case .refuse(let format): return done(.refused(.unsupported, format ?? "a file that doesn't open as a kind v1 takes"))
            case .convert(let reasons):
                return convert(ConversionItem(job: job, file: file, id: id, url: url, stat: before, reasons: reasons,
                                              work: .importing(subfolder: subfolder, staged: staged, playable: read?.refusedFormat == nil,
                                                               format: read?.refusedFormat)))
            }
        }
        bringIn(Incoming(job: job, file: file, url: url, name: url.lastPathComponent, importFolder: snap.importFolder, subfolder: subfolder, isOurs: staged,
                         id: id, stat: before, metadata: metadata, place: place))
    }

    /// Where a file that comes in goes: which folder, which index, and the items it brings back or takes the place of.
    struct Place {
        var folder: MediaFolder
        var tier: MediaTier
        var bringsBack: String?
        var takesPlaceOf: String?
    }

    enum Placing {
        case copy(Place)
        case takesPlace(id: String, of: String)
        case done(MediaImportOutcome)
    }

    /// Spec 8 §3, step 2, and Spec 13 §5, step 1 — what is there already for this id, or where its file goes.
    func place(for id: String, original: Bool, in snap: Snapshot) -> Placing {
        if snap.reported.ids.contains(id) { return .done(.known(id)) }
        if !original, let became = snap.reported.converted[id] { return .done(.known(became)) }
        switch MediaImport.decide(id: id, original: original, libraryWritable: snap.libraryWritable, library: snap.library, machine: snap.machine,
                                  state: { snap.files[$0] ?? .absent }) {
        case .known(let resolved): return .done(.known(resolved))
        case .refused(let reason): return .done(.refused(reason, nil))
        case .copy(let into, let tier, let back, let gone): return .copy(Place(folder: into, tier: tier, bringsBack: back, takesPlaceOf: gone))
        case .takesPlace(let present, let gone): return .takesPlace(id: present, of: gone)
        }
    }

    /// A file on its way into a media folder: a copy of what was given, or what was made from it.
    struct Incoming {
        var job: String
        var file: String
        var op = "import"
        /// The file to put there, and the name it is to have.
        var url: URL
        var name: String
        /// The folder it goes in, relative to its media folder, and the folder under that a dropped folder's file keeps.
        var importFolder: String
        var subfolder = ""
        /// Whether it is the engine's to move, and to remove once it is in: a staged file, or a converted one.
        var isOurs: Bool
        var id: String
        var stat: MediaFileStat
        var metadata: MediaMetadata?
        var place: Place
        var optimized: MediaOptimized?
        var note: String?
    }

    /// Steps 4 and 5 for an import, and its outcome reported.
    func bringIn(_ incoming: Incoming) {
        switch put(incoming) {
        case .success(let copied):
            if let from = copied.optimized?.from { remember { $0.converted[from] = copied.file.id } }
            report(.copied(job: incoming.job, file: incoming.file, copied, note: incoming.note))
        case .failure(let refused):
            report(.decided(job: incoming.job, file: incoming.file, .refused(refused.reason, nil)))
        }
    }

    struct Refused: Error {
        var reason: MediaImportRefusal
    }

    /// Spec 8 §3, step 4 — "Copy", under a name no file and no entry holds;
    /// and step 5 as far as the entry, which the control thread makes. What is
    /// the engine's own is gone from where it was, whatever comes of it.
    func put(_ incoming: Incoming) -> Result<MediaImport.Copied, Refused> {
        let url = incoming.url, job = incoming.job, file = incoming.file, op = incoming.op, id = incoming.id, folder = incoming.place.folder
        defer { if incoming.isOurs { try? FileManager.default.removeItem(at: url) } }
        let snap = current()
        guard let root = folders.folder(folder) else {
            log.warning("media \(op) of \(file): the \(folder.rawValue) folder isn't read here, so nothing can be put into it")
            return .failure(Refused(reason: .readOnlyLibrary))
        }
        let directory = [incoming.importFolder, incoming.subfolder].filter { !$0.isEmpty }.joined(separator: "/")
        var taken = Set(names(in: root, directory: MediaLocation(folder, directory) != nil ? directory : ""))
        let index = folder == .mediaRoot ? snap.library.entries.map(\.path) : snap.machine.entries.map(\.path)
        taken.formUnion(index.filter { !$0.isEmpty })
        taken.formUnion(snap.reported.claimed.filter { $0.folder == folder }.map(\.path))
        guard var destination = MediaImport.destination(name: incoming.name, subfolder: incoming.subfolder, importFolder: incoming.importFolder, folder: folder,
                                                        taken: taken),
              var target = folders.url(for: destination) else { return .failure(Refused(reason: .changed)) }
        let sameVolume = incoming.isOurs && Self.volume(url) == Self.volume(root)
        if !sameVolume, let free = seams.freeBytes(root), free - Int64(incoming.stat.size) < Self.reserve { return .failure(Refused(reason: .diskFull)) }
        let metadata = incoming.metadata
        var poster: String?
        func makePoster(from file: URL) {
            guard metadata?.kind == .video, let path = MediaPosters.posterPath(id: id, inMs: 0), let location = MediaLocation(folder, path) else { return }
            // Spec 8 §5 — "At import": a new item's in-point is 0, its defaults being empty.
            event(job, incoming.file, "poster", op: op)
            if writePoster(from: file, at: location, inMs: 0, alpha: metadata?.hasAlpha ?? false) { poster = path }
        }
        // Spec 13 §5 — nothing would know a converted file left in the library without its entry: its poster is made first, so
        // its entry follows it at once, and it never goes in while the engine stops, "The import is lost".
        var landed = false
        defer {
            if !landed, incoming.optimized != nil, let url = poster.flatMap({ MediaLocation(folder, $0) }).flatMap({ folders.url(for: $0) }) {
                try? FileManager.default.removeItem(at: url)
            }
        }
        if incoming.optimized != nil {
            event(job, file, "reading", op: op)
            makePoster(from: url)
        }
        seams.beforeCopy?(url)
        event(job, file, "copying", op: op, progress: 0)
        do {
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            log.error("media \(op) of \(file): \(error)")
            return .failure(Refused(reason: .changed))
        }
        // "The copy is written under a hidden name and renamed when complete, so the walk never reads half of it".
        let hidden = target.deletingLastPathComponent().appendingPathComponent("." + target.lastPathComponent + ".importing-" + job)
        var moved = false
        if sameVolume, case .moved = LocalFiles.moveMedia(url, to: hidden) {
            moved = LocalFiles.mediaStat(hidden) == incoming.stat
            if !moved {
                _ = LocalFiles.moveMedia(hidden, to: url)
                return .failure(Refused(reason: .changed))
            }
        }
        // "a file that changes while it's imported is refused with `changed`".
        if !moved, copy(url, to: hidden, job: job, file: file, op: op) != id {
            try? FileManager.default.removeItem(at: hidden)
            return .failure(Refused(reason: .changed))
        }
        var attempts = 0
        while true {
            var result = LocalFiles.MediaMove.failed("the engine is stopping")
            if incoming.optimized == nil {
                result = LocalFiles.moveMedia(hidden, to: target)
            } else {
                _ = line.whileOpen { result = LocalFiles.moveMedia(hidden, to: target) }
            }
            switch result {
            case .moved:
                break
            case .taken where attempts < 50:
                attempts += 1
                taken.insert(destination.path)
                guard let next = MediaImport.destination(name: incoming.name, subfolder: incoming.subfolder, importFolder: incoming.importFolder, folder: folder,
                                                        taken: taken),
                      let nextURL = folders.url(for: next) else { break }
                destination = next
                target = nextURL
                continue
            default:
                // A moved file goes back where it was; a copy of ours is removed.
                if moved { _ = LocalFiles.moveMedia(hidden, to: url) } else { try? FileManager.default.removeItem(at: hidden) }
                return .failure(Refused(reason: .changed))
            }
            break
        }
        landed = true
        // 5. Index: the metadata read, the poster extracted, the entry made on the control thread. A converted file's come first.
        if incoming.optimized == nil { event(job, file, "reading", op: op) }
        guard let stat = LocalFiles.mediaStat(target) else { return .failure(Refused(reason: .changed)) }
        if incoming.optimized == nil { makePoster(from: target) }
        if metadata?.kind == .video, poster == nil, let path = MediaPosters.posterPath(id: id, inMs: 0), let location = MediaLocation(folder, path) {
            failedPosters[location] = (destination, stat)
            log.warning("media \(op) of \(file): no poster, its first frame couldn't be extracted")
        }
        remember {
            $0.ids.insert(id)
            $0.claimed.insert(destination)
        }
        memo[destination] = Memo(stat: stat, id: id, read: metadata.map(MediaRead.media))
        return .success(MediaImport.Copied(location: destination,
                                           file: MediaFoundFile(id: id, size: stat.size, modified: stat.modified, read: metadata.map(MediaRead.media)),
                                           metadata: metadata, tier: incoming.place.tier, bringsBack: incoming.place.bringsBack, poster: poster,
                                           optimized: incoming.optimized, takesPlaceOf: incoming.place.takesPlaceOf))
    }

    /// Spec 8 §3 — the copy, hashed as it is written, so it "is checked
    /// against the hash"; the id of what was written, or nil.
    private func copy(_ from: URL, to: URL, job: String, file: String, op: String) -> String? {
        guard let input = try? FileHandle(forReadingFrom: from) else { return nil }
        defer { try? input.close() }
        guard FileManager.default.createFile(atPath: to.path, contents: nil), let output = try? FileHandle(forWritingTo: to) else { return nil }
        defer { try? output.close() }
        let total = Double(LocalFiles.mediaStat(from)?.size ?? 0)
        var running = MediaHashing.Running()
        var written = 0.0
        var last = Date()
        do {
            while let piece = try input.read(upToCount: MediaHashing.chunk), !piece.isEmpty {
                waitWhileBlocked()
                try output.write(contentsOf: piece)
                running.update(piece)
                written += Double(piece.count)
                if total > 0, Date().timeIntervalSince(last) > 0.25 {
                    last = Date()
                    event(job, file, "copying", op: op, progress: min(1, written / total))
                }
            }
            try output.synchronize()
        } catch {
            return nil
        }
        return running.finish()
    }

    /// The names in the folder a copy goes into, as paths relative to the
    /// media folder, hidden ones included, for numbered names: "A name that a
    /// file holds".
    private func names(in root: URL, directory: String) -> [String] {
        let folder = directory.isEmpty ? root : root.appendingPathComponent(directory)
        let prefix = directory.isEmpty ? "" : directory + "/"
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).map { prefix + $0 }
    }

    private func removeEmptyFolders(_ folder: URL) {
        guard let items = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey]) else { return }
        for item in items where (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { removeEmptyFolders(item) }
        let rest = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        if rest.allSatisfy({ $0 == ".DS_Store" }) { try? FileManager.default.removeItem(at: folder) }
    }

    // MARK: - Posters and tiles (Spec 8 §5)

    /// Spec 1 §5 — "thumbnails/ ...; pool tiles in pool/ (Spec 8 §5)", in the machine root.
    var tilesFolder: URL? {
        machineRoot?.appendingPathComponent(MediaPosters.tileFolder, isDirectory: true)
    }

    /// The poster files in a folder's `.posters/`.
    func posterFiles(in folder: MediaFolder) -> Set<MediaLocation> {
        guard let root = folders.folder(folder), folder != .absolute else { return [] }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(MediaPosters.posterFolder).path)) ?? []
        return Set(names.filter { !$0.hasPrefix(".") && $0.hasSuffix(".png") }
            .compactMap { MediaLocation(folder, MediaPosters.posterFolder + "/" + $0) })
    }

    private func exists(_ location: MediaLocation) -> Bool {
        folders.url(for: location).map { LocalFiles.mediaStat($0) != nil } ?? false
    }

    /// Spec 8 §5 — "The walk extracts missing posters", and "Tiles are a
    /// machine cache, never synced, and made again when missing": every
    /// poster the indexes this machine writes lack, then every tile missing,
    /// from the indexes and file states the control thread last adopted.
    private func posterPass() {
        let snap = current()
        var failed: Set<MediaLocation> = []
        for (poster, recorded) in failedPosters {
            let now = folders.url(for: recorded.source).flatMap(LocalFiles.mediaStat)
            if now == recorded.stat { failed.insert(poster) } else { failedPosters[poster] = nil }
        }
        let tasks = MediaPosters.posters(library: snap.library, machine: snap.machine, libraryWritable: snap.libraryWritable,
                                         state: { snap.files[$0] ?? .absent }, posterExists: exists, failed: failed)
        var made: [MediaPosters.Made] = []
        var removed: [MediaLocation] = []
        for task in tasks {
            waitWhileBlocked()
            runAhead()
            if task.extract, !writePoster(of: task.source, at: task.poster, inMs: task.inMs, alpha: task.alpha) {
                failedPosters[task.poster] = (task.source, folders.url(for: task.source).flatMap(LocalFiles.mediaStat))
                log.warning("media: no poster for \(task.id): its frame at \(task.inMs) ms couldn't be extracted from \(task.source.folder.rawValue) \(task.source.path)")
                made.append(MediaPosters.Made(id: task.id, tier: task.tier, inMs: task.inMs, path: nil))
                continue
            }
            made.append(MediaPosters.Made(id: task.id, tier: task.tier, inMs: task.inMs, path: task.poster.path))
            removed += removeOldPosters(of: task.id, keeping: kept(task.id, tier: task.tier, in: snap, besides: task.poster))
        }
        // Spec 8 §5 as corrected 2026-12-07 (Area 26) — the thumbnail frames' PNGs, made as posters are; they name
        // nothing in the entry, so there is nothing to apply. Spec 4 §10 as corrected 2026-12-08 — each one written is
        // reported, so the thumbnails that went without it are drawn again.
        let pictures = MediaPosters.pictures(library: snap.library, machine: snap.machine, libraryWritable: snap.libraryWritable,
                                             state: { snap.files[$0] ?? .absent }, posterExists: exists, failed: failed)
        var written: [MediaLocation] = []
        for task in pictures {
            waitWhileBlocked()
            runAhead()
            guard writePoster(of: task.source, at: task.poster, inMs: task.inMs, alpha: task.alpha) else {
                failedPosters[task.poster] = (task.source, folders.url(for: task.source).flatMap(LocalFiles.mediaStat))
                log.warning("media: no thumbnail frame for \(task.id): its frame at \(task.inMs) ms couldn't be extracted from \(task.source.folder.rawValue) \(task.source.path)")
                continue
            }
            written.append(task.poster)
            removed += removeOldPosters(of: task.id, keeping: kept(task.id, tier: task.tier, in: snap, besides: task.poster))
        }
        removed += removeStalePictures(snap)
        if !made.isEmpty || !written.isEmpty || !removed.isEmpty { report(.posters(made: made, removed: removed, pictures: written)) }
        makeTiles(snap)
    }

    /// What of an item's stays in `.posters/`: "the poster's own file always kept", and its thumbnail frame's.
    private func kept(_ id: String, tier: MediaTier, in snap: Snapshot, besides written: MediaLocation) -> Set<MediaLocation> {
        let entry = tier == .library ? snap.library.entry(id) : snap.machine.entry(id)
        let paths = [entry.flatMap(MediaPosters.posterPath(of:)), entry.flatMap(MediaPosters.picturePath(of:))].compactMap { $0 }
        return Set(paths.compactMap { MediaLocation(written.folder, $0) } + [written])
    }

    /// Spec 8 §5 as corrected 2026-12-07 (Area 26) — a thumbnail frame let go, or moved, leaves its last PNG: on the
    /// indexes this machine writes, a video's files in `.posters/` that are neither its poster nor its picture go, once
    /// both of those are there (so nothing goes while a new one is still to be made).
    private func removeStalePictures(_ snap: Snapshot) -> [MediaLocation] {
        var removed: [MediaLocation] = []
        var listed: [MediaFolder: Set<MediaLocation>] = [:]
        func sweep(_ entry: MediaEntry, tier: MediaTier) {
            guard entry.kind == .video, !entry.isDeleted, let poster = MediaPosters.posterPath(of: entry), let picture = MediaPosters.picturePath(of: entry) else { return }
            let folder = MediaPosters.folder(of: tier)
            guard let posterAt = MediaLocation(folder, poster), let pictureAt = MediaLocation(folder, picture), exists(posterAt), exists(pictureAt) else { return }
            let files = listed[folder] ?? posterFiles(in: folder)
            listed[folder] = files
            for other in files where other != posterAt && other != pictureAt && MediaPosters.belongs(other.name, to: entry.id) {
                guard let url = folders.url(for: other), (try? FileManager.default.removeItem(at: url)) != nil else { continue }
                removed.append(other)
            }
        }
        if snap.libraryWritable {
            for entry in snap.library.entries { sweep(entry, tier: .library) }
        }
        for entry in snap.machine.entries { sweep(entry, tier: .machine) }
        return removed
    }

    /// Spec 8 §5 — the frame at the in-point, "a PNG fitted within 1920 ×
    /// 1080, with alpha when the video has it", at `.posters/<hex>-<in>.png`.
    private func writePoster(of source: MediaLocation, at poster: MediaLocation, inMs: Int, alpha: Bool) -> Bool {
        folders.url(for: source).map { writePoster(from: $0, at: poster, inMs: inMs, alpha: alpha) } ?? false
    }

    private func writePoster(from url: URL, at poster: MediaLocation, inMs: Int, alpha: Bool) -> Bool {
        guard let target = folders.url(for: poster),
              let frame = seams.frames.frame(of: url, atMs: inMs, alpha: alpha),
              let fitted = MediaImages.fitted(frame.image) else { return false }
        return MediaImages.writePNG(fitted, to: target)
    }

    /// Spec 8 §5 — "The old file goes once the new one is written": the
    /// other posters of the same id beside it.
    private func removeOldPosters(of id: String, keeping kept: Set<MediaLocation>) -> [MediaLocation] {
        guard let folder = kept.first?.folder else { return [] }
        var removed: [MediaLocation] = []
        for other in posterFiles(in: folder) where !kept.contains(other) && MediaPosters.belongs(other.name, to: id) {
            guard let url = folders.url(for: other) else { continue }
            if (try? FileManager.default.removeItem(at: url)) != nil { removed.append(other) }
        }
        return removed
    }

    /// Spec 8 §5 — "Pool tiles (M3) are 480 px wide PNGs at
    /// `machine/thumbnails/pool/<hex>-<in>.png` ..., made from the poster for
    /// video and from the image for an image"; a new tile replaces the
    /// item's old ones.
    private func makeTiles(_ snap: Snapshot) {
        guard let folder = tilesFolder else { return }
        var names = Set(((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") })
        let tasks = MediaPosters.tiles(library: snap.library, machine: snap.machine, state: { snap.files[$0] ?? .absent },
                                       posterExists: exists, tileExists: { names.contains($0) })
        var drew = false
        for task in tasks {
            waitWhileBlocked()
            runAhead()
            let stat = folders.url(for: task.source).flatMap(LocalFiles.mediaStat)
            if let failed = failedTiles[task.name], failed == stat { continue }
            guard let source = folders.url(for: task.source), let tile = MediaImages.tile(from: source),
                  MediaImages.writePNG(tile, to: folder.appendingPathComponent(task.name)) else {
                failedTiles[task.name] = stat
                log.warning("media: no pool tile for \(task.id): \(task.source.folder.rawValue) \(task.source.path) couldn't be drawn")
                continue
            }
            failedTiles[task.name] = nil
            names.insert(task.name)
            drew = true
            for other in names where other != task.name && MediaPosters.belongs(other, to: task.id) {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(other))
                names.remove(other)
            }
        }
        if drew || !tilesReported {
            tilesReported = true
            report(.tiles(names))
        }
    }

    // MARK: - The Trash (Spec 8 §6)

    /// Spec 8 §6 — a park's moves, on the urgent queue: every file of each
    /// delete to the Trash, every file of each undelete back where it came
    /// from. "If one move fails, the files already moved go back"; "Any
    /// failure puts every moved file back and rejects the group".
    public func moveFiles(park: Int, moves: [MediaMove]) {
        enqueueUrgent { [self] in
            var done: [String: [MediaTrashedFile]] = [:]
            var failure: Rejection?
            for move in moves where failure == nil {
                switch move.kind {
                case .trash(let locations):
                    done[move.id] = []
                    for location in locations where failure == nil {
                        guard let url = folders.url(for: location), LocalFiles.mediaStat(url) != nil else { continue }
                        switch seams.trash.trash(url) {
                        case .success(let trashed):
                            done[move.id, default: []].append(MediaTrashedFile(location: location, trash: trashed.path))
                        case .failure(.noTrash):
                            failure = Rejection(reason: .noTrash, message: "\(location.folder.rawValue) \(location.path) is on a volume with no Trash")
                        case .failure(let other):
                            failure = Rejection(reason: .conflict, message: "\(location.folder.rawValue) \(location.path) couldn't move to the Trash: \(other)")
                        }
                    }
                case .restore(let files):
                    done[move.id] = []
                    for file in files where failure == nil {
                        switch restore(file, of: move.id) {
                        case .success(let back):
                            done[move.id, default: []].append(back)
                            if !holds(move, at: back.location) {
                                failure = Rejection(reason: .conflict, message: "the file put back at \(back.location.path) isn't \(move.id)")
                            }
                        case .failure(let rejection):
                            failure = rejection
                        }
                    }
                }
            }
            if let failure {
                undoNow(done, moves: moves)
                log.warning("media: files moved back: \(failure.message)")
                report(.moved(park: park, .failure(failure)))
            } else {
                report(.moved(park: park, .success(done)))
            }
        }
    }

    /// Spec 8 §6 — a park the control thread didn't apply (its second check
    /// failed, or it gave up waiting): every file goes back where it was.
    public func undoMoves(_ done: [String: [MediaTrashedFile]], moves: [MediaMove], park: Int) {
        enqueueUrgent { [self] in
            undoNow(done, moves: moves)
            report(.undone(park: park))
        }
    }

    private func undoNow(_ done: [String: [MediaTrashedFile]], moves: [MediaMove]) {
        for move in moves {
            for file in done[move.id] ?? [] {
                switch move.kind {
                case .trash:
                    // Out of the Trash, to its place or a numbered name beside it.
                    if case .failure(let why) = restore(file, of: move.id) { log.error("media: \(file.trash) couldn't go back: \(why.message)") }
                case .restore:
                    // Back into the Trash, where the delete's record says it is.
                    guard let url = folders.url(for: file.location) else { continue }
                    if case .failed(let why) = LocalFiles.moveMedia(url, to: URL(fileURLWithPath: file.trash)) {
                        log.error("media: \(file.location.path) couldn't go back to the Trash: \(why)")
                    }
                }
            }
        }
    }

    /// Spec 8 §6 — one file out of the Trash: "It never overwrites a file now
    /// at one of those paths, giving the restored one a numbered name
    /// instead, as an import does (§3) ... if the Trash has been emptied, the
    /// undo fails with `conflict`". Where it went, and where it came from.
    /// The item's own entry doesn't count as holding its path: a delete
    /// refused after its files moved leaves the entry where it was.
    private func restore(_ file: MediaTrashedFile, of id: String) -> Result<MediaTrashedFile, Rejection> {
        var target = file.location
        let trashed = URL(fileURLWithPath: file.trash)
        for _ in 0..<50 {
            guard let url = folders.url(for: target) else {
                return .failure(Rejection(reason: .conflict, message: "\(target.path) isn't where media may live now"))
            }
            if LocalFiles.mediaStat(url) != nil || named(target, except: id) {
                guard let next = numbered(target, except: id) else { break }
                target = next
                continue
            }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            switch seams.trash.putBack(trashed, to: url) {
            case .success:
                return .success(MediaTrashedFile(location: target, trash: file.trash))
            case .failure(.taken):
                continue
            case .failure(.gone):
                return .failure(Rejection(reason: .conflict, message: "the Trash no longer holds \(file.trash): it has been emptied"))
            case .failure(let other):
                return .failure(Rejection(reason: .conflict, message: "\(file.trash) couldn't come back: \(other)"))
            }
        }
        return .failure(Rejection(reason: .conflict, message: "no free name for \(file.location.path)"))
    }

    /// The paths the entries of a location's folder hold, but one item's.
    private func entryPaths(in folder: MediaFolder, except id: String) -> [String] {
        let snap = current()
        let entries = folder == .mediaRoot ? snap.library.entries : folder == .machineMedia ? snap.machine.entries : []
        return entries.filter { $0.id != id && !$0.path.isEmpty }.map(\.path)
    }

    /// Whether another entry's path holds a location ("or that another entry's path holds").
    private func named(_ location: MediaLocation, except id: String) -> Bool {
        entryPaths(in: location.folder, except: id).contains { $0.lowercased() == location.path.lowercased() }
    }

    /// The next numbered name beside a location, as the Finder names copies.
    private func numbered(_ location: MediaLocation, except id: String) -> MediaLocation? {
        guard let url = folders.url(for: location) else { return nil }
        let directory = url.deletingLastPathComponent()
        let parent = location.parent
        let prefix = parent.isEmpty ? "" : (location.folder == .absolute && parent == "/" ? "/" : parent + "/")
        var taken = Set(((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).map { prefix + $0 })
        taken.insert(location.path)
        taken.formUnion(entryPaths(in: location.folder, except: id))
        return MediaImport.destination(name: location.name, importFolder: parent, folder: location.folder, taken: taken)
    }

    /// Spec 8 §6 — "checks each file against the id": by the entry's own
    /// size and date when they match (Spec 8 §2), else by hashing it.
    private func holds(_ move: MediaMove, at location: MediaLocation) -> Bool {
        guard let url = folders.url(for: location), let stat = LocalFiles.mediaStat(url) else { return false }
        if stat.size == move.size, stat.modified == move.modified { return true }
        countHash()
        return MediaHashing.identity(of: url) == move.id
    }

    // MARK: - Volumes

    /// The volume a path is on (its device), from its nearest existing folder.
    static func volume(_ url: URL) -> UInt64? {
        var current = url.standardizedFileURL
        var info = stat()
        while stat(current.path, &info) != 0 {
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path { return nil }
            current = parent
        }
        return UInt64(info.st_dev)
    }

    /// The free bytes of the volume a folder is on, as macOS reports them for important use.
    public static func freeBytes(_ url: URL) -> Int64? {
        var current = url.standardizedFileURL
        while !FileManager.default.fileExists(atPath: current.path) {
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path { return nil }
            current = parent
        }
        let values = try? current.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }
}

extension MediaPlaces {
    /// Spec 8 §2, choice M-8 — this Mac's places: the user's home, and the
    /// startup volume, which on macOS is two volumes in one group: the system
    /// volume at `/` and the data volume at `/System/Volumes/Data` that
    /// `/Users` and the rest of the writable folders are on.
    public static func thisMac(home: String = NSHomeDirectory()) -> MediaPlaces {
        MediaPlaces(home: home, isOnStartupVolume: { path in
            guard let device = MediaWorker.volume(URL(fileURLWithPath: path)) else { return false }
            return [MediaWorker.volume(URL(fileURLWithPath: "/")), MediaWorker.volume(URL(fileURLWithPath: "/System/Volumes/Data"))]
                .compactMap { $0 }.contains(device)
        })
    }
}
