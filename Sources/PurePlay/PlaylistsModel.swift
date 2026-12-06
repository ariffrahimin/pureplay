import AppKit
import PurePlayCore
import SwiftUI

/// The user's playlists and Liked Music.
@MainActor
final class PlaylistsModel: ObservableObject {
    @Published private(set) var playlists: [Playlist] {
        didSet {
            PlaylistStore.save(playlists)
            likedKeys = Set(liked.items.map(\.track.songKey))
        }
    }
    /// Song keys of everything in Liked Music, for quick heart lookups.
    @Published private(set) var likedKeys: Set<String> = []
    /// The playlist open in the Playlists pane.
    @Published var selectedID: Playlist.ID? = Playlist.likedID
    @Published var itemSelection: Set<PlaylistItem.ID> = []

    // Naming sheet (new playlist or rename).
    @Published var isNaming = false
    @Published var draftName = ""
    private var naming: Naming?
    private enum Naming {
        case create(adding: [Track])
        case rename(Playlist.ID)
    }

    private unowned let library: LibraryModel
    private unowned let drive: DriveModel

    init(library: LibraryModel, drive: DriveModel) {
        self.library = library
        self.drive = drive
        playlists = PlaylistStore.load()
        likedKeys = Set(liked.items.map(\.track.songKey))
    }

    var liked: Playlist { playlists.first(where: \.isLiked) ?? .liked() }
    /// Playlists the user made (everything except Liked Music).
    var userPlaylists: [Playlist] { playlists.filter { !$0.isLiked } }
    var selected: Playlist? { playlists.first { $0.id == selectedID } }

    func playlist(_ id: Playlist.ID) -> Playlist? { playlists.first { $0.id == id } }

    // MARK: - Likes

    func isLiked(_ track: Track) -> Bool { likedKeys.contains(track.songKey) }

    /// Likes the tracks, or unlikes them if they're all liked already.
    func toggleLike(_ tracks: [Track]) {
        guard !tracks.isEmpty else { return }
        if tracks.allSatisfy(isLiked) {
            let keys = Set(tracks.map(\.songKey))
            update(Playlist.likedID) { $0.items.removeAll { keys.contains($0.track.songKey) } }
        } else {
            // Newest likes first, like other music apps.
            let new = unique(tracks).filter { !isLiked($0) }.map { PlaylistItem(track: $0) }
            update(Playlist.likedID) { $0.items.insert(contentsOf: new, at: 0) }
        }
    }

    // MARK: - Playlists

    /// Asks for a name, then creates the playlist with `tracks` in it.
    func beginNewPlaylist(adding tracks: [Track] = []) {
        naming = .create(adding: tracks)
        draftName = "New Playlist"
        isNaming = true
    }

    func beginRename(_ id: Playlist.ID) {
        guard let playlist = playlist(id), !playlist.isLiked else { return }
        naming = .rename(id)
        draftName = playlist.name
        isNaming = true
    }

    var namingTitle: String {
        if case .rename = naming { return "Rename Playlist" }
        return "New Playlist"
    }

    var namingButton: String {
        if case .rename = naming { return "Rename" }
        return "Create"
    }

    func finishNaming() {
        let name = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        defer { naming = nil }
        guard !name.isEmpty else { return }
        switch naming {
        case .create(let tracks):
            let playlist = Playlist(name: name, items: unique(tracks).map { PlaylistItem(track: $0) })
            playlists.append(playlist)
            selectedID = playlist.id
        case .rename(let id):
            update(id) { $0.name = name }
        case nil:
            break
        }
    }

    func delete(_ id: Playlist.ID) {
        guard id != Playlist.likedID else { return }
        if selectedID == id { selectedID = Playlist.likedID }
        playlists.removeAll { $0.id == id }
    }

    /// Adds tracks to the end of a playlist, skipping ones it already has.
    func add(_ tracks: [Track], to id: Playlist.ID) {
        if id == Playlist.likedID {
            toggleLike(tracks.filter { !isLiked($0) })
            return
        }
        update(id) { playlist in
            let new = unique(tracks).filter { !playlist.contains($0) }
            playlist.items.append(contentsOf: new.map { PlaylistItem(track: $0) })
        }
    }

    func remove(_ itemIDs: Set<PlaylistItem.ID>, from id: Playlist.ID) {
        update(id) { $0.items.removeAll { itemIDs.contains($0.id) } }
        itemSelection.subtract(itemIDs)
    }

    func move(in id: Playlist.ID, from source: IndexSet, to destination: Int) {
        update(id) { $0.items.move(fromOffsets: source, toOffset: destination) }
    }

    // MARK: - Tracks

    /// A playlist's entries as playable tracks, identified by their entry ids. Library
    /// and Drive tracks are preferred over the saved copies, so edits to tags show up.
    func tracks(of playlist: Playlist) -> [Track] {
        let local = Dictionary(library.tracks.map { ($0.songKey, $0) }, uniquingKeysWith: { a, _ in a })
        let remote = Dictionary(drive.library.map { ($0.songKey, $0) }, uniquingKeysWith: { a, _ in a })
        return playlist.items.map { item in
            let key = item.track.songKey
            let source = local[key] ?? remote[key] ?? item.track
            return Track(copying: source, id: item.id)
        }
    }

    /// False for a local file that has been moved or deleted.
    func isAvailable(_ track: Track) -> Bool {
        track.isRemote || FileManager.default.fileExists(atPath: track.url.path)
    }

    // MARK: - Helpers

    private func update(_ id: Playlist.ID, _ change: (inout Playlist) -> Void) {
        guard let index = playlists.firstIndex(where: { $0.id == id }) else { return }
        var playlist = playlists[index]
        change(&playlist)
        playlists[index] = playlist
    }

    /// Drops repeats of the same song, keeping the first.
    private func unique(_ tracks: [Track]) -> [Track] {
        var seen = Set<String>()
        return tracks.filter { seen.insert($0.songKey).inserted }
    }
}
