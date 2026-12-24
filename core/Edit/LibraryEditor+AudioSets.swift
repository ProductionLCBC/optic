// OCore — Spec 13 §9, audio sets as edits; Spec 5 §3, §4 and §6 as corrected for them.

import Foundation

extension Editor {
    /// Spec 13 §9 — the parts of a set's body `edit media create` takes: its
    /// name and songs, and "also ... the crossfade, the folder and the
    /// defaults, so a new set saves as one edit" (the plan's reading).
    /// `addedAt` is what the log records, for a redo.
    static let audioSetKeys: Set<String> = ["name", "tracks", "crossfadeMs", "folder", "defaults", "addedAt"]

    /// Spec 13 §9 — the defaults a set has: "the set's gain, end action and drop channel".
    static let audioSetDefaults: Set<String> = ["gain", "loop", "end", "defaultChannel"]

    // MARK: - Making and unmaking one

    /// Spec 13 §9 — "As an edit: `edit media create {"name": "Walk-in",
    /// "tracks": […]}`. The engine picks the UUID, the log keeps it, and the
    /// inverse removes the set."
    ///
    /// "A new set goes into the library index on a machine that may write it,
    /// and into the machine index when any of its songs is only on this
    /// machine." It loops unless its body says otherwise ("Loop, which a new
    /// set has (choice OP-10)"), crosses over 4 seconds, and sits in the
    /// import folder unless a folder is named.
    mutating func createAudioSet(_ given: String?, body: JSONValue?, makeUUID: () -> UUID) throws -> (EditCommand, EditCommand?) {
        if let given, !MediaID.isSet(given) { throw reject(.badValue, "only an audio set is created: a file is imported") }
        if let given, !MediaID.isValid(given) { throw reject(.badValue, "\(given) is not an audio set's id") }
        if let given, MediaResolver.entry(for: given, library: library.mediaIndex, machine: machine.mediaLocal) != nil {
            throw reject(.duplicate, "there is an audio set \(given)")
        }
        guard let object = body?.objectValue else { throw reject(.badValue, "a new set needs a name and at least one song") }
        if let unknown = object.keys.filter({ !Self.audioSetKeys.contains($0) }).min() { throw reject(.unknownPath, "an audio set has no \(unknown)") }

        let name = try audioSetName(object["name"] ?? .null)
        let machineWrites = machine.settings.libraryMode == .writable
        let tracks = try audioSetTracks(object["tracks"] ?? .null, tier: .machine, keeping: [])
        let shared = tracks.allSatisfy { MediaResolver.resolve($0, library: library.mediaIndex, machine: nil) != nil }
        var entry = MediaEntry(id: given ?? MediaID.set(makeUUID()), path: "", kind: .audioSet, size: 0, hasAudio: true,
                               defaults: MediaDefaults(loop: true), addedAt: context.timestamp.isEmpty ? nil : context.timestamp,
                               folder: machine.settings.defaultImportFolder, name: name, tracks: tracks, crossfadeMs: AudioSet.defaultCrossfadeMs)
        if let crossfade = object["crossfadeMs"] { entry.crossfadeMs = try audioSetCrossfade(crossfade) }
        if let folder = object["folder"], !folder.isNull { entry.folder = try string(folder, "folder") }
        if let addedAt = object["addedAt"], !addedAt.isNull { entry.addedAt = try string(addedAt, "addedAt") }
        if let defaults = object["defaults"], !defaults.isNull {
            guard let fields = defaults.objectValue else { throw reject(.badValue, "a set's defaults are an object") }
            for (key, value) in fields.sorted(by: { $0.key < $1.key }) {
                let field = try mediaField("defaults." + key)
                // A whole entry's defaults may say the ones a set doesn't have, as null.
                if !Self.audioSetDefaults.contains(field), value.isNull { continue }
                try setMediaDefault(field, value, in: &entry.defaults, of: entry)
            }
        }

        if machineWrites, shared { library.mediaIndex.add(entry) } else { machine.mediaLocal.add(entry) }
        changes.append(LibraryChange(object: "media", address: ["media": .string(entry.id)]))
        return (EditCommand(.media(entry.id), .create(body: Self.audioSetBody(entry), folder: nil, title: nil)), EditCommand(.media(entry.id), .delete))
    }

    /// A set as the body that makes it again.
    static func audioSetBody(_ entry: MediaEntry) -> JSONValue {
        var body: [String: JSONValue] = [
            "name": .string(entry.name ?? ""),
            "tracks": .array((entry.tracks ?? []).map(JSONValue.string)),
            "crossfadeMs": .number(Double(entry.crossfadeMs ?? AudioSet.defaultCrossfadeMs)),
            "defaults": (try? JSONCoding.encode(entry.defaults)) ?? .null,
        ]
        if let folder = entry.folder { body["folder"] = .string(folder) }
        if let addedAt = entry.addedAt { body["addedAt"] = .string(addedAt) }
        return .object(body)
    }

    /// Spec 13 §9 — "the inverse removes the set", whole. Only an undo takes
    /// it: a person deletes one with `media delete`, which keeps the entry, so
    /// what names it shows missing instead of nothing known. One on air stays
    /// (Spec 5 §6, check 7).
    mutating func removeAudioSet(_ entry: MediaEntry, tier: MediaTier) throws -> (EditCommand, EditCommand?) {
        guard context.restoring else { throw reject(.badValue, "an audio set is deleted with media delete \(entry.id)") }
        if let live, live.channels.values.contains(where: { $0.content.media?.ref == entry.id }) {
            throw reject(.onAir, "\"\(entry.fileTitle)\" is on air")
        }
        switch tier {
        case .library: library.mediaIndex.entries.removeAll { $0.id == entry.id }
        case .machine: machine.mediaLocal.entries.removeAll { $0.id == entry.id }
        }
        changes.append(LibraryChange(object: "media", address: ["media": .string(entry.id)]))
        return (EditCommand(.media(entry.id), .delete), EditCommand(.media(entry.id), .create(body: Self.audioSetBody(entry), folder: nil, title: nil)))
    }

    // MARK: - Editing one

    /// Spec 5 §3 as corrected 2026-12-23 — "Only their `defaults` can be
    /// edited, and an audio set's `name`, `tracks` and `crossfadeMs` (Spec 13
    /// §9)": the set with one of the three changed, and what it was before.
    /// Nil for a path that isn't one of them. An undo "puts back exactly what
    /// was there" (Spec 5 §6, check 5), what a hand edit left absent or out of
    /// range included.
    func settingAudioSet(_ entry: MediaEntry, tier: MediaTier, _ path: String, _ value: JSONValue) throws -> (entry: MediaEntry, previous: JSONValue)? {
        var updated = entry
        let previous: JSONValue
        switch path {
        case "name":
            previous = entry.name.map(JSONValue.string) ?? .null
            if context.restoring { updated.name = value.stringValue; break }
            updated.name = try audioSetName(value)
        case "tracks":
            previous = entry.tracks.map { .array($0.map(JSONValue.string)) } ?? .null
            if context.restoring, value.isNull { updated.tracks = nil; break }
            updated.tracks = try audioSetTracks(value, tier: tier, keeping: Set(entry.tracks ?? []))
        case "crossfadeMs":
            previous = entry.crossfadeMs.map { .number(Double($0)) } ?? .null
            if context.restoring { updated.crossfadeMs = value.intValue; break }
            updated.crossfadeMs = try audioSetCrossfade(value)
        default:
            return nil
        }
        return (updated, previous)
    }

    /// Spec 13 §9 — "Save waits for a name": never empty, the spaces around it dropped.
    private func audioSetName(_ value: JSONValue) throws -> String {
        let name = Playlist.trimmedTitle(value.stringValue ?? "")
        guard !name.isEmpty else { throw reject(.badValue, "an audio set needs a name") }
        return name
    }

    private func audioSetCrossfade(_ value: JSONValue) throws -> Int {
        guard let ms = value.intValue, AudioSet.crossfadeRange.contains(ms) else {
            throw reject(.badValue, "crossfadeMs is 0 to \(AudioSet.crossfadeRange.upperBound), not \(CommandPrinter.valueText(value))")
        }
        return ms
    }

    /// Spec 13 §9 — "`tracks` names audio items, the same one twice if wanted
    /// ... an empty list is `badValue`"; "A library set never names such a
    /// song [one only on this machine] ...: adding one is refused with
    /// `unknownReference`" (Spec 5 §6, step 5). A song already in the list
    /// (`keeping`) stays whatever has become of it, so a list with one that has
    /// gone can still be put in another order; and an undo "puts back exactly
    /// what was there".
    private func audioSetTracks(_ value: JSONValue, tier: MediaTier, keeping old: Set<String>) throws -> [String] {
        guard let items = value.arrayValue, !items.isEmpty || context.restoring else { throw reject(.badValue, "an audio set has at least one song") }
        return try items.map { item in
            guard let id = item.stringValue, MediaID.isValid(id) || context.restoring else {
                throw reject(.badValue, "tracks is a list of songs' ids, not \(CommandPrinter.valueText(item))")
            }
            if context.restoring || old.contains(id) { return id }
            guard let song = MediaResolver.resolve(id, library: library, machine: machine)?.entry else {
                throw reject(.unknownReference, "\(id) is in neither media index")
            }
            guard song.kind == .audio else { throw reject(.badValue, "\(song.fileTitle) is not a song: an audio set is made of sound") }
            if tier == .library, MediaResolver.resolve(id, library: library.mediaIndex, machine: nil) == nil {
                throw reject(.unknownReference, "\(song.fileTitle) is only on this machine, and the library's sets play at every campus")
            }
            return id
        }
    }
}
