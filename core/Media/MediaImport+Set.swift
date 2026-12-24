// OCore — Spec 13 §9, a folder of songs imported as an audio set.

extension MediaImport {
    /// Spec 13 §9, From a folder — "The songs come in as any import does; then
    /// the set is made with the folder's name and the songs in the order the
    /// Finder lists them, looping. A file that is refused is left out ... The
    /// command takes a mixed folder too: the set is made from its songs, and its
    /// other files come in as files."
    ///
    /// `files` is what each of the folder's files resolved to, in that order,
    /// nil for one that was refused. "A new set goes into the library index on a
    /// machine that may write it, and into the machine index when any of its
    /// songs is only on this machine."
    ///
    /// The same folder again finds its set: one of that name with those songs,
    /// already there, is `known`. A folder with no song makes none.
    public static func makeSet(name: String, folder: String, files: [String?], library: inout MediaIndex, machine: inout MediaLocalIndex,
                               libraryWritable: Bool, id: String, now: String) -> (MediaImportOutcome, [MediaIndexChange]) {
        let songs = files.compactMap { $0 }.filter { MediaResolver.resolve($0, library: library, machine: machine)?.entry.kind == .audio }
        guard !songs.isEmpty else { return (.refused(.unsupported, "a folder with no songs"), []) }
        let trimmed = Playlist.trimmedTitle(name)
        let title = trimmed.isEmpty ? "Audio Set" : trimmed
        if let there = (library.entries + machine.entries).first(where: { $0.kind == .audioSet && !$0.isDeleted && $0.name == title && $0.tracks == songs }) {
            return (.known(there.id), [])
        }
        let shared = songs.allSatisfy { MediaResolver.resolve($0, library: library, machine: nil) != nil }
        let entry = MediaEntry(id: id, path: "", kind: .audioSet, size: 0, hasAudio: true, defaults: MediaDefaults(loop: true), addedAt: now,
                               folder: folder, name: title, tracks: songs, crossfadeMs: AudioSet.defaultCrossfadeMs)
        let tier: MediaTier = libraryWritable && shared ? .library : .machine
        if tier == .library { library.add(entry) } else { machine.add(entry) }
        return (.imported(id), [.madeSet(id: id, tier: tier, songs: songs.count)])
    }
}
