// OEngine — Spec 8 §2–§4 and §7, the control thread's side of the media worker.

import Foundation
import OCore
import OFormats

extension ControlLoop {
    // MARK: - Attaching the worker (Spec 8 §4, at launch)

    /// Spec 8 §4 — the media worker: "The engine walks the media root and
    /// `machine/media/` at launch". Called once, before the engine starts.
    /// The first build then prunes ("Only the launch walk prunes, before
    /// anything can be undone") before any queued group runs, and Staging is
    /// emptied ("empties the folder at launch", Spec 8 §3).
    public func attachMedia(_ worker: MediaWorker) {
        mediaWorker = worker
        mediaLaunchPending = true
        if let refused = media.refused {
            log.warning("the media root \(refused.path) \(refused.problem.description), where media may not live (Spec 8 §2): nothing there is read, and library media shows missing")
        }
        worker.adopt(mediaSnapshot)
        worker.emptyStaging()
        worker.requestWalk()
        // Spec 8 §5 — posters and tiles missing since the last run, after the launch walk.
        worker.requestPosters()
    }

    /// What the worker reads: the indexes, the mode, the import folder, the cache and the missing set.
    var mediaSnapshot: MediaWorker.Snapshot {
        MediaWorker.Snapshot(library: library.mediaIndex, machine: machine.mediaLocal,
                             libraryWritable: machine.settings.libraryMode == .writable,
                             importFolder: machine.settings.defaultImportFolder, cache: mediaCache, missing: missing, files: mediaFiles,
                             optimizeOnImport: machine.settings.optimizesOnImport)
    }

    var libraryWritable: Bool { machine.settings.libraryMode == .writable }

    // MARK: - What the worker found, through the one queue (Spec 8 §2)

    /// Spec 8 §2 — "The index changes an import job or the walk makes later
    /// aren't commands: they reach the control thread through the one queue
    /// (Spec 5 §2), bump the library revision and send the `library` event
    /// with cause `media`, but they aren't in the command log and never join
    /// the undo stack ... Operator lock doesn't stop them ... The engine log
    /// records them, by id (Spec 9 §2)."
    func absorbMedia(frame: Int64, now: MonotonicTime) {
        guard let worker = mediaWorker else { return }
        if mediaLaunchPending {
            mediaLaunchPending = false
            pruneAtLaunch(worker, now: now)
        }
        for report in worker.takeReports() {
            switch report {
            // Spec 8 §6 (plan) — files moving for a parked delete are hidden from the walk: its looks are set
            // aside while one is parked, and a fresh walk follows the park.
            case .listed(let listing): if mediaPark == nil { applyListing(listing) }
            case .walked(let findings): if mediaPark == nil { applyWalk(findings, worker: worker, now: now) }
            case .moved(let park, let result): parkMoved(park, result, frame: frame, now: now)
            case .undone(let park):
                if reopenAfterUndo == park {
                    reopenAfterUndo = nil
                    openParked(frame: frame)
                }
            case .event(let fields): mediaEvent(fields)
            case .copied(let job, let file, let copied, let note): applyCopied(copied, job: job, file: file, note: note, worker: worker, now: now)
            case .takesPlace(let job, let file, let id, let gone): done(job: job, file: file, takePlace(id: id, of: gone, now: now))
            case .optimized(let job, let file, let id, let source, let copied):
                optimizesReady.append(OptimizeReady(job: job, file: file, id: id, source: source, made: .file(copied)))
            case .notOptimized(let job, let file, let reason, let why): notOptimized(job: job, file: file, reason, why)
            case .decided(let job, let file, let outcome): done(job: job, file: file, outcome)
            case .folder(let job, let name, let folder, let files):
                setImports[job] = SetImport(name: name, folder: folder, files: files)
                makeSetIfDone(job, now: now)
            case .inPlace(let job, let file, let location): waitingInPlace.append((job, file, location))
            case .posters(let made, let removed, let pictures): applyPosters(made, removed: removed, pictures: pictures, now: now)
            case .tiles(let names): mediaTiles = names
            }
        }
        for job in setImports.keys.sorted() { makeSetIfDone(job, now: now) }
        finishOptimizes(frame: frame, now: now)
        tendConversion(worker, now: now)
    }

    /// Spec 13 §5 — the engine is stopping, its worker converting no more
    /// (`stopConverting`): a converted file already in the library has its entry
    /// written with it, and an Optimize that waited for its step is let go.
    func absorbLastMedia(frame: Int64, now: MonotonicTime) {
        guard let worker = mediaWorker, worker.hasReports || !optimizesReady.isEmpty else { return }
        absorbMedia(frame: frame, now: now)
        for one in optimizesReady {
            if case .file(let copied) = one.made { worker.discard(copied) }
        }
        optimizesReady = []
        worker.stopConverting()
    }

    /// Spec 8 §4 — "Only the launch walk prunes, before anything can be
    /// undone: replaced entries whose file is gone and that nothing on this
    /// machine names, with their posters. Their mappings stay".
    func pruneAtLaunch(_ worker: MediaWorker, now: MonotonicTime) {
        let named = MediaReferences.named(library: library, machine: machine)
        let files = mediaFiles
        let result = MediaLaunch.prune(library: library.mediaIndex, machine: machine.mediaLocal, libraryWritable: libraryWritable,
                                       state: { files[$0] ?? .absent }, named: named)
        guard !result.changes.isEmpty else { return }
        let before = (library: library, machine: machine)
        library.mediaIndex = result.library
        machine.mediaLocal = result.machine
        indexesChanged(result.changes, before: before, now: now)
        worker.removePosters(result.posters, tilesOf: result.changes.map(\.id))
        if !result.posters.isEmpty {
            posterFiles.subtract(result.posters)
            posterFilesChanged = true
        }
    }

    /// Spec 8 §4 — the walk's first look: a file that went is missing at
    /// once; one that changed counts present until the walk hashes it
    /// (Adam's answer of 2026-11-11), unless the cache or its entry's own size
    /// and date say what it holds.
    func applyListing(_ listing: MediaListing) {
        let named = MediaLaunch.locations(library: library.mediaIndex, machine: machine.mediaLocal)
        var states = mediaFiles
        for location in states.keys where listing.folders.contains(location.folder) && listing.files[location] == nil {
            states[location] = .absent
        }
        for (location, stat) in listing.files {
            if let hash = mediaCache.hash(at: location, size: stat.size, modified: stat.modified) {
                states[location] = .holds(hash)
            } else if let entry = named[location]?.first(where: { $0.size == stat.size && $0.modified == stat.modified }) {
                states[location] = .holds(entry.id)
            } else if case .holds? = states[location] {
                states[location] = .unhashed
            } else if states[location] == nil || states[location] == .absent {
                states[location] = .unhashed
            }
        }
        if states != mediaFiles {
            mediaFiles = states
            mediaFilesChanged = true
        }
        // Spec 8 §5 — "a change under `.posters/` makes it look again".
        var posters = posterFiles.filter { !listing.folders.contains($0.folder) }
        posters.formUnion(listing.posters)
        if posters != posterFiles {
            posterFiles = posters
            posterFilesChanged = true
        }
    }

    /// Spec 8 §4 — the walk's rules against the indexes as they are now, and
    /// presence from what it found.
    func applyWalk(_ findings: MediaFindings, worker: MediaWorker, now: MonotonicTime) {
        let before = (library: library, machine: machine)
        let missingBefore = missing
        let result = MediaWalk.plan(MediaWalk.Input(library: library.mediaIndex, machine: machine.mediaLocal, libraryWritable: libraryWritable,
                                                    found: findings.found, folders: findings.folders,
                                                    overrideTargets: findings.overrideTargets, cache: mediaCache, now: variables.timestamp()))
        library.mediaIndex = result.library
        machine.mediaLocal = result.machine
        var states = mediaFiles
        for location in states.keys where findings.folders.contains(location.folder) && findings.found[location] == nil {
            states[location] = .absent
        }
        for (location, found) in findings.found { states[location] = found.state }
        if states != mediaFiles {
            mediaFiles = states
            mediaFilesChanged = true
        }
        if result.cache != mediaCache {
            mediaCache = result.cache
            worker.persist(mediaCache)
        }
        indexesChanged(result.changes, before: before, now: now)
        // Spec 8 §4 — reported, and "the reference report lists" kinds v1 doesn't take: once a run in the engine log.
        for note in result.notes where mediaNotesLogged.insert(note).inserted {
            log.info("media: " + note.text)
        }
        // Spec 8 §3 — files imported where they lie take their outcome from this walk.
        var waiting: [(job: String, file: String, location: MediaLocation)] = []
        for item in waitingInPlace {
            // Spec 13 §5, step 1 — an original whose converted item has gone, imported from where it lies: it takes that place.
            if findings.folders.contains(item.location.folder),
               let takes = MediaImport.inPlaceTakes(findings.found[item.location], library: library.mediaIndex, machine: machine.mediaLocal,
                                                    state: { states[$0] ?? .absent }) {
                done(job: item.job, file: item.file, takePlace(id: takes.id, of: takes.of, now: now))
                continue
            }
            guard findings.folders.contains(item.location.folder),
                  let outcome = MediaImport.inPlaceOutcome(at: item.location, found: findings.found[item.location],
                                                           before: (before.library.mediaIndex, before.machine.mediaLocal),
                                                           presentBefore: { !missingBefore.contains($0) }, walk: result,
                                                           libraryWritable: libraryWritable) else {
                waiting.append(item)
                continue
            }
            done(job: item.job, file: item.file, outcome)
        }
        waitingInPlace = waiting
    }

    /// Spec 8 §3, step 5 — a copied file joins the index; a converted one
    /// (Spec 13 §5) with what was done to it. One that comes to nothing, its
    /// original having come in meanwhile, is taken out of the folder again.
    func applyCopied(_ copied: MediaImport.Copied, job: String, file: String, note: String?, worker: MediaWorker, now: MonotonicTime) {
        let before = (library: library, machine: machine)
        var index = library.mediaIndex
        var local = machine.mediaLocal
        let files = mediaFiles
        let (outcome, changes) = MediaImport.apply(copied, library: &index, machine: &local, libraryWritable: libraryWritable,
                                                   state: { files[$0] ?? .absent }, now: variables.timestamp())
        if copied.optimized != nil, outcome.word != "imported" {
            worker.discard(copied)
            return done(job: job, file: file, outcome)
        }
        library.mediaIndex = index
        machine.mediaLocal = local
        fileArrived(copied, worker: worker)
        indexesChanged(changes, before: before, now: now)
        done(job: job, file: file, outcome, reasons: copied.optimized?.reasons, note: note)
    }

    /// A file the worker put in a media folder: its presence, its poster, and
    /// its record in the cache with what the check read of it.
    private func fileArrived(_ copied: MediaImport.Copied, worker: MediaWorker) {
        mediaFiles[copied.location] = .holds(copied.file.id)
        mediaFilesChanged = true
        if let poster = copied.poster, let location = MediaLocation(copied.location.folder, poster) {
            posterFiles.insert(location)
            posterFilesChanged = true
        }
        mediaCache = MediaCache(records: mediaCache.records + [MediaCacheRecord(location: copied.location, size: copied.file.size,
                                                                                modified: copied.file.modified, hash: copied.file.id,
                                                                                facts: copied.metadata?.facts)],
                                extra: mediaCache.extra)
        worker.persist(mediaCache)
    }

    /// Spec 13 §5, step 1 — an item that is there takes the place of the converted item made from it, which has gone.
    private func takePlace(id: String, of gone: String, now: MonotonicTime) -> MediaImportOutcome {
        let before = (library: library, machine: machine)
        var index = library.mediaIndex
        var local = machine.mediaLocal
        let files = mediaFiles
        let (outcome, changes) = MediaImport.takePlace(id: id, of: gone, library: &index, machine: &local, libraryWritable: libraryWritable,
                                                       state: { files[$0] ?? .absent })
        library.mediaIndex = index
        machine.mediaLocal = local
        indexesChanged(changes, before: before, now: now)
        return outcome
    }

    // MARK: - A folder as a set (Spec 13 §9)

    /// A folder coming in as an audio set: what each of its files has come to.
    struct SetImport {
        var name: String
        var folder: String
        var files: [String]
        /// The item each file is, nil for one that was refused.
        var came: [String: String?] = [:]
        /// The files that wait to be converted, which are no songs: the set doesn't wait for them.
        var converting: Set<String> = []
        /// When something last came of it.
        var heard: MonotonicTime?

        var left: [String] { files.filter { !came.keys.contains($0) && !converting.contains($0) } }
    }

    /// How long a set waits for a file in the library that doesn't open: past any walk that follows one being copied there.
    static let setPatience: Int64 = 10_000_000_000

    /// Spec 13 §9 — "A file that is refused is left out": so is one that lies in
    /// the library and doesn't open, which the walk leaves for later (Spec 8 §4)
    /// and may be damaged for good.
    private func leaveOutWhatNeverOpens(_ job: String, now: MonotonicTime) {
        guard let coming = setImports[job], !coming.left.isEmpty else { return }
        guard let heard = coming.heard else {
            setImports[job]?.heard = now
            return
        }
        let here = Set(waitingInPlace.filter { $0.job == job }.map(\.file))
        guard now - heard >= Self.setPatience, coming.left.allSatisfy(here.contains) else { return }
        waitingInPlace.removeAll { $0.job == job && coming.left.contains($0.file) }
        for file in coming.left { done(job: job, file: file, .refused(.unsupported, "a file that doesn't open as a kind v1 takes")) }
    }

    /// Spec 13 §9 — "The songs come in as any import does; then the set is made
    /// ... The set's own `done` event names its id."
    private func makeSetIfDone(_ job: String, now: MonotonicTime) {
        leaveOutWhatNeverOpens(job, now: now)
        guard let coming = setImports[job], coming.left.isEmpty else { return }
        setImports[job] = nil
        let before = (library: library, machine: machine)
        var index = library.mediaIndex
        var local = machine.mediaLocal
        let (outcome, changes) = MediaImport.makeSet(name: coming.name, folder: coming.folder, files: coming.files.map { coming.came[$0] ?? nil },
                                                     library: &index, machine: &local, libraryWritable: libraryWritable, id: MediaID.set(UUID()),
                                                     now: variables.timestamp())
        library.mediaIndex = index
        machine.mediaLocal = local
        indexesChanged(changes, before: before, now: now)
        done(job: job, file: coming.name, outcome)
    }

    // MARK: - Optimize, by hand (Spec 13 §7)

    /// An Optimize ready for the step it ends in.
    struct OptimizeReady {
        var job: String
        var file: String
        var id: String
        var source: CommandSource
        var made: MediaOptimizing.Made
    }

    /// Spec 13 §7 — "the engine ... runs `media replace OLD NEW` with the
    /// source that asked, in one step. So every cue, preset and macro that
    /// named the old file names the new one". Not while a delete's files are
    /// moving or a snapshot is being read: it follows them.
    private func finishOptimizes(frame: Int64, now: MonotonicTime) {
        guard !optimizesReady.isEmpty, mediaPark == nil, !restoreIsParked else { return }
        let ready = optimizesReady
        optimizesReady = []
        for one in ready {
            var file: MediaImport.Copied?
            if case .file(let copied) = one.made { file = copied }
            switch CommandRunner.finishOptimize(old: one.id, made: one.made, group: GroupID(uuid: UUID()), source: one.source, state: model.state,
                                                context: projectionContext(frame: frame, source: one.source), history: history, now: variables.timestamp()) {
            case .failure(let ended):
                if let file { mediaWorker?.discard(file) }
                notOptimized(job: one.job, file: one.file, ended.reason, ended.message)
            case .success(let outcome):
                model.state = outcome.state
                kept = outcome.kept
                if let file, let worker = mediaWorker { fileArrived(file, worker: worker) }
                absorb(outcome, client: nil, frame: frame, now: now)
                switch one.made {
                case .file(let copied): done(job: one.job, file: one.file, op: "optimize", .imported(copied.file.id), reasons: copied.optimized?.reasons)
                case .item(let new): done(job: one.job, file: one.file, op: "optimize", .known(new))
                }
            }
        }
    }

    /// Spec 13 §7 — "the job ends and keeps nothing, and its row says why".
    private func notOptimized(job: String, file: String, _ reason: MediaImportRefusal, _ why: String?) {
        if let why { log.info("media optimize of \(file): \(why)") }
        done(job: job, file: file, op: "optimize", .refused(reason, nil))
    }

    // MARK: - Giving way (Spec 13 §6)

    /// Spec 13 §6 — "The engine tells the helper to pause at the first of
    /// these, and to go on after five seconds without one ... The control thread
    /// reads these from the counters the engine already keeps. The render
    /// thread knows nothing of the helper." Every tick while a file converts.
    private func tendConversion(_ worker: MediaWorker, now: MonotonicTime) {
        guard worker.isConverting else { return givingWay.rest() }
        let paused = givingWay.look(strain?() ?? ShowStrain(), at: now)
        worker.tendConversion(paused: paused, why: givingWay.signs.joined(separator: ", "), now: now)
    }

    /// Spec 8 §5 — posters the worker made join their entries ("The entry's
    /// `poster` holds that path ...; it's null until extracted, and when
    /// extraction fails, which is reported"), as index changes with cause
    /// `media`; the poster files follow.
    func applyPosters(_ made: [MediaPosters.Made], removed: [MediaLocation], pictures: [MediaLocation] = [], now: MonotonicTime) {
        let before = (library: library, machine: machine)
        var index = library.mediaIndex
        var local = machine.mediaLocal
        let changes = MediaPosters.apply(made, library: &index, machine: &local, libraryWritable: libraryWritable)
        library.mediaIndex = index
        machine.mediaLocal = local
        indexesChanged(changes, before: before, now: now)
        var posters = posterFiles.subtracting(removed)
        for m in made {
            if let path = m.path, let location = MediaLocation(MediaPosters.folder(of: m.tier), path) { posters.insert(location) }
        }
        // Spec 4 §10 as corrected 2026-12-08 (Area 26) — a thumbnail frame's PNG counts from the moment it is written, so
        // the cues that use its item change version and the thumbnail job draws them again.
        posters.formUnion(pictures)
        if posters != posterFiles {
            posterFiles = posters
            posterFilesChanged = true
        }
    }

    /// Spec 8 §2 — an index change that isn't a command: the revision, the
    /// `library` event with cause `media`, the writer, and the engine log.
    func indexesChanged(_ changes: [MediaIndexChange], before: (library: Library, machine: Machine), now: MonotonicTime) {
        guard !changes.isEmpty else { return }
        lastRootsChanged = true
        documents?.noteEdits(before: before, library: library, machine: machine, executed: [], now: now)
        revision += 1
        lastLibraryEvents.append(LibraryEvent(rev: revision, cause: .media, changed: LibraryChange.merged(changes.flatMap(\.libraryChanges)),
                                              seq: commandLog.lastSeq))
        // Spec 9 §2 — the engine log's `media` line: "an index change, with its operation and ids".
        for change in changes { log.info(change.logText, record: "media", change.record) }
        // Spec 5 §8 — "The media walk drops the steps that name an entry it maps to another file or brings back (Spec 8 §4)."
        dropSteps(history.drop(naming: Set(changes.compactMap(\.remapped))), cause: "media")
    }

    // MARK: - The media topic (Spec 8 §7)

    /// Spec 8 §7 — one `media` event: "an event carries the `seq` of the log
    /// line that caused it, or of the last line logged before it" (Spec 2 §9).
    func mediaEvent(_ fields: [String: JSONValue]) {
        var members = fields
        members["type"] = .string("event")
        members["topic"] = .string("media")
        members["seq"] = .number(Double(commandLog.lastSeq))
        lastMediaEvents.append(.object(members))
        // Spec 13 §9 — what the set a folder makes waits for.
        if let job = fields["job"]?.stringValue, let file = fields["file"]?.stringValue, setImports[job]?.files.contains(file) == true {
            switch fields["state"]?.stringValue {
            case "waiting": setImports[job]?.converting.insert(file)
            case "done": setImports[job]?.came[file] = fields["id"]?.stringValue
            default: break
            }
            setImports[job]?.heard = nil
        }
        // Spec 13 §8 — "`jobs`, the events of the jobs under way, so an app that connects in the middle shows them".
        if let job = fields["job"]?.stringValue, let file = fields["file"]?.stringValue {
            let place = mediaJobs.firstIndex { $0.job == job && $0.file == file }
            if fields["state"]?.stringValue == "done" {
                if let place { mediaJobs.remove(at: place) }
            } else if let place {
                mediaJobs[place].event = .object(members)
            } else {
                mediaJobs.append((job, file, .object(members)))
            }
        }
    }

    /// Spec 8 §7 — "a final outcome per file": `imported`, `known` or
    /// `refused`, a refusal with its `reason`. Spec 13 §8 — "on `done`, `for`
    /// and any `note`": what a converted file was converted for, and
    /// `notConverted` on "an import that fell back to its original".
    func done(job: String, file: String, op: String = "import", _ outcome: MediaImportOutcome, reasons: [String]? = nil, note: String? = nil) {
        var fields: [String: JSONValue] = ["job": .string(job), "op": .string(op), "file": .string(file),
                                           "state": .string("done"), "outcome": .string(outcome.word)]
        if let reasons { fields["for"] = .array(reasons.map(JSONValue.string)) }
        if let note { fields["note"] = .string(note) }
        switch outcome {
        case .imported(let id), .known(let id):
            fields["id"] = .string(id)
        case .refused(let reason, let detail):
            fields["reason"] = .string(reason.rawValue)
            if let detail { fields["format"] = .string(detail) }
            log.info("media \(op) of \(file) refused: \(reason.rawValue)" + (detail.map { " (\($0))" } ?? ""))
        }
        mediaEvent(fields)
    }

    // MARK: - Commands (Spec 8 §2)

    /// Spec 8 §2 and §3 — the engine's say on a media command it runs: "A
    /// `media import` sent from elsewhere names its own PATH; one the engine
    /// can't read is rejected with `unreadable`", and a PATH where media may
    /// not live (Spec 8 §2) is never touched; "The result is `ok` with a
    /// `job` id once PATH is readable". `media rebuild` always runs.
    func prepareMedia(_ command: MediaCommand, source: CommandSource) -> Result<String?, Rejection> {
        // Spec 8 §6 — "An item on air is refused with `onAir`", checked before its files move and again after.
        if case .delete(let id, _) = command {
            return onAirIDs().contains(id) ? .failure(Rejection(reason: .onAir, message: "\(id) is on air")) : .success(nil)
        }
        switch command {
        case .optimize(let id):
            // Spec 13 §7 — "answered `ok` with a `job` once the item is a present video that was neither converted nor
            // replaced already".
            if mediaWorker?.isOptimizing(id) == true || optimizesReady.contains(where: { $0.id == id }) {
                return .failure(Rejection(reason: .badValue, message: "\(id) is being converted already"))
            }
            return checkOptimize(id).map { _ in Self.newJob() }
        case .original(let job, let file):
            return conversions(job: job, file: file).flatMap { items in
                items.contains(where: \.playable) ? .success(nil)
                    : .failure(Rejection(reason: .badValue, message: "\(file ?? job) can't come in as it is: the engine can't play it"))
            }
        case .cancel(let job, let file):
            return conversions(job: job, file: file).map { _ in nil }
        default:
            break
        }
        guard case .importFile(let path, let kind) = command else { return .success(nil) }
        if let places = media.places, let problem = places.problem(with: URL(fileURLWithPath: path).standardizedFileURL.path) {
            return .failure(Rejection(reason: .unreadable, message: "\"\(path)\" \(problem.description), where the engine doesn't read"))
        }
        guard FileManager.default.isReadableFile(atPath: path) else {
            return .failure(Rejection(reason: .unreadable, message: "the engine can't read \"\(path)\""))
        }
        if kind == .set {
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue else {
                return .failure(Rejection(reason: .badValue, message: "a set is made of a folder's songs, and \"\(path)\" is a file"))
            }
        }
        return .success(Self.newJob())
    }

    private func checkOptimize(_ id: String) -> Result<MediaOptimizing.Start, Rejection> {
        let files = mediaFiles
        return MediaOptimizing.check(id, library: library, machine: machine) { [library, machine] id in
            MediaResolver.ownPresence(of: id, library: library.mediaIndex, machine: machine.mediaLocal, state: { files[$0] ?? .absent }) == .ok
        }
    }

    /// Spec 13 §8 — "FILE is one file of a folder's job, as the topic names
    /// it; without it, every file of the job still waiting or converting. One
    /// that isn't is `unknownObject`".
    private func conversions(job: String, file: String?) -> Result<[ConversionItem], Rejection> {
        let items = mediaWorker?.conversions(job: job, file: file) ?? []
        guard items.isEmpty else { return .success(items) }
        return .failure(Rejection(reason: .unknownObject, message: "\(file.map { "\"\($0)\" of " } ?? "")\(job) isn't waiting or converting"))
    }

    /// Spec 8 §7 — a job id, `j-` and eight hex characters, as `"j-3c1d9a20"`.
    static func newJob() -> String {
        let hex = String(UInt32.random(in: .min ... .max), radix: 16)
        return "j-" + String(repeating: "0", count: 8 - hex.count) + hex
    }

    /// Spec 8 §3 and §4 — an applied `media import` starts its job, and an
    /// applied `media rebuild` walks the media folders now.
    /// Spec 13 §7 and §8 — `media optimize` joins the line, or only replaces
    /// where an earlier conversion's item is there; `media original` and `media
    /// cancel` act on the line.
    func startMediaWork(_ command: MediaCommand, job: String?, source: CommandSource) {
        switch command {
        case .importFile(let path, let kind):
            guard let job else { return }
            guard let worker = mediaWorker else {
                log.warning("media import \(job): no media worker runs here, so nothing is imported")
                return
            }
            worker.importPath(job: job, path: path, original: kind == .original, asSet: kind == .set)
        case .optimize(let id):
            guard let job else { return }
            let name = MediaResolver.entry(for: id, library: library.mediaIndex, machine: machine.mediaLocal)
                .flatMap { MediaLocation($0.tier == .library ? .mediaRoot : .machineMedia, $0.entry.path)?.name } ?? id
            switch checkOptimize(id) {
            case .success(.replace(with: let new)): optimizesReady.append(OptimizeReady(job: job, file: name, id: id, source: source, made: .item(new)))
            case .success(.convert):
                guard let worker = mediaWorker else { return notOptimized(job: job, file: name, .convertFailed, "no media worker runs here") }
                worker.optimize(job: job, id: id, source: source)
            // Changed by a later command of its own group.
            case .failure(let rejection): notOptimized(job: job, file: name, .changed, rejection.message)
            }
        case .original(let job, let file):
            mediaWorker?.useOriginal(job: job, file: file)
        case .cancel(let job, let file):
            mediaWorker?.cancel(job: job, file: file)
        case .rebuild:
            mediaWorker?.requestWalk()
        default:
            break
        }
    }

    // MARK: - Missing state (Spec 8 §2, §7, §9)

    /// Spec 8 §2 — "Missing state is worked out this way per location, again
    /// after every walk and whenever either index reloads"; Spec 8 §7 — the
    /// `media` topic "carries changes in an item's missing state, which
    /// aren't index changes", one event per item. The worker then reads what
    /// was applied.
    func refreshMedia() {
        guard lastRootsChanged || mediaFilesChanged || posterFilesChanged else { return }
        let files = mediaFiles
        let next = MediaResolver.missingIds(library: library, machine: machine, state: { files[$0] ?? .absent })
        if next != missing {
            var items = Set(library.mediaIndex.entries.map(\.id))
            items.formUnion(machine.mediaLocal.entries.map(\.id))
            for id in next.symmetricDifference(missing).intersection(items).sorted() {
                mediaEvent(["op": .string("missing"), "id": .string(id), "missing": .bool(next.contains(id))])
            }
            missing = next
            mediaFilesChanged = true
        }
        // Spec 8 §5 — "a change under `.posters/` makes it look again", and so does a change in the media,
        // an image being its own poster.
        if posterFilesChanged || mediaFilesChanged { posters.postersChanged() }
        mediaWorker?.adopt(mediaSnapshot)
        // Spec 8 §5 — posters "by the walk when one is missing, and after an edit changes
        // `defaults.trimInMs`", and tiles "made again when missing": a pass over what was just adopted.
        mediaWorker?.requestPosters()
    }
}
