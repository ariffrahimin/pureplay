import PurePlayCore
import SwiftUI

/// The Playlists pane: Liked Music and the user's playlists on the left, the open one on the right.
struct PlaylistsView: View {
    @EnvironmentObject private var playlists: PlaylistsModel

    var body: some View {
        HStack(spacing: 0) {
            PlaylistSidebar()
                .frame(width: 210)
            Divider()
            if let playlist = playlists.selected {
                PlaylistDetailView(playlist: playlist)
            } else {
                ContentUnavailableView("No Playlist Selected", systemImage: "music.note.list")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

struct PlaylistSidebar: View {
    @EnvironmentObject private var playlists: PlaylistsModel

    var body: some View {
        VStack(spacing: 0) {
            List(selection: $playlists.selectedID) {
                ForEach(playlists.playlists) { playlist in
                    PlaylistRow(playlist: playlist)
                        .tag(playlist.id)
                        .contextMenu {
                            if !playlist.isLiked {
                                Button("Rename…") { playlists.beginRename(playlist.id) }
                                Button("Delete Playlist") { playlists.delete(playlist.id) }
                            }
                        }
                }
            }
            .listStyle(.sidebar)
            Divider()
            Button { playlists.beginNewPlaylist() } label: {
                Label("New Playlist", systemImage: "plus")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.borderless)
            .padding(10)
        }
    }
}

struct PlaylistRow: View {
    let playlist: Playlist

    var body: some View {
        HStack {
            Label {
                Text(playlist.name).lineLimit(1)
            } icon: {
                Image(systemName: playlist.isLiked ? "heart.fill" : "music.note.list")
                    .foregroundStyle(playlist.isLiked ? Color.pink : Color.secondary)
            }
            Spacer()
            Text("\(playlist.items.count)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }
}

struct PlaylistDetailView: View {
    @EnvironmentObject private var playlists: PlaylistsModel
    @EnvironmentObject private var model: PlayerModel
    let playlist: Playlist

    var body: some View {
        let tracks = playlists.tracks(of: playlist)
        let playable = tracks.filter(playlists.isAvailable)
        VStack(spacing: 0) {
            HStack(alignment: .bottom, spacing: 20) {
                PlaylistArtwork(playlist: playlist, tracks: tracks)
                    .frame(width: 120, height: 120)
                VStack(alignment: .leading, spacing: 6) {
                    Text(playlist.isLiked ? "Auto playlist" : "Playlist")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(playlist.name)
                        .font(.title.weight(.bold))
                        .lineLimit(1)
                    Text(details(tracks))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    HStack {
                        Button { play(playable, from: playable.first) } label: {
                            Label("Play", systemImage: "play.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        Button("Play Next") { model.playNext(playable) }
                        Button("Add to Queue") { model.enqueue(playable) }
                        if !playlist.isLiked {
                            Menu {
                                Button("Rename…") { playlists.beginRename(playlist.id) }
                                Button("Delete Playlist") { playlists.delete(playlist.id) }
                            } label: {
                                Image(systemName: "ellipsis")
                            }
                            .menuStyle(.borderlessButton)
                            .menuIndicator(.hidden)
                            .fixedSize()
                        }
                    }
                    .disabled(playable.isEmpty)
                    .padding(.top, 2)
                }
                Spacer()
            }
            .frame(height: 120)
            .padding(20)
            Divider()
            table(tracks, playable: playable)
        }
    }

    private func table(_ tracks: [Track], playable: [Track]) -> some View {
        Table(of: Track.self, selection: $playlists.itemSelection) {
            TableColumn("") { track in
                if track.url == model.currentTrack?.url {
                    Image(systemName: model.isPlaying ? "speaker.wave.2.fill" : "speaker.fill")
                        .foregroundStyle(Color.accentColor)
                } else if !playlists.isAvailable(track) {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                        .help("This file was moved or deleted")
                }
            }
            .width(18)
            TableColumn("") { track in HeartButton(tracks: [track]) }
                .width(20)
            TableColumn("Title") { track in
                Text(track.title).foregroundStyle(playlists.isAvailable(track) ? Color.primary : Color.secondary)
            }
            TableColumn("Artist", value: \.artist)
            TableColumn("Album", value: \.album)
            TableColumn("Format") { track in
                Text(track.shortFormat)
                    .foregroundStyle(track.isLossless ? Color.primary : Color.secondary)
            }
            .width(min: 80, ideal: 100)
            TableColumn("Time") { track in
                Text(track.duration > 0 ? formatTime(track.duration) : "").monospacedDigit()
            }
            .width(52)
        } rows: {
            // Drag rows onto another row to reorder: moving down lands after it, moving up before it.
            ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                TableRow(track)
                    .draggable(track.id.uuidString)
                    .dropDestination(for: String.self) { ids in
                        let moved = Set(ids.compactMap(UUID.init(uuidString:)))
                        let source = IndexSet(tracks.indices.filter { moved.contains(tracks[$0].id) })
                        guard let last = source.last, !source.contains(index) else { return }
                        playlists.move(in: playlist.id, from: source, to: last < index ? index + 1 : index)
                    }
            }
        }
        .contextMenu(forSelectionType: Track.ID.self) { ids in
            let chosen = tracks.filter { ids.contains($0.id) }
            Button("Play") { play(playable, from: chosen.first) }
            Button("Play Next") { model.playNext(chosen.filter(playlists.isAvailable)) }
            Button("Add to Queue") { model.enqueue(chosen.filter(playlists.isAvailable)) }
            Divider()
            PlaylistMenuItems(tracks: chosen, excluding: playlist.id)
            Button(playlist.isLiked ? "Remove from Liked Music" : "Remove from Playlist") {
                playlists.remove(ids, from: playlist.id)
            }
            Divider()
            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting(chosen.filter { !$0.isRemote }.map(\.url))
            }
            .disabled(!chosen.contains { !$0.isRemote && playlists.isAvailable($0) })
        } primaryAction: { ids in
            play(playable, from: tracks.first { ids.contains($0.id) })
        }
        .onDeleteCommand { playlists.remove(playlists.itemSelection, from: playlist.id) }
        .overlay {
            if tracks.isEmpty {
                ContentUnavailableView {
                    Label(
                        playlist.isLiked ? "No Liked Songs Yet" : "This Playlist Is Empty",
                        systemImage: playlist.isLiked ? "heart" : "music.note.list"
                    )
                } description: {
                    Text(playlist.isLiked
                        ? "Click the heart next to a song, or press ⌘L while it plays, to keep it here."
                        : "Right-click songs in your library, Google Drive or the queue and choose Add to Playlist.")
                }
            }
        }
    }

    private func play(_ playable: [Track], from start: Track?) {
        guard let start, let first = playable.first else { return }
        model.play(tracks: playable, startingAt: playable.contains(start) ? start : first)
    }

    private func details(_ tracks: [Track]) -> String {
        let minutes = Int((playlist.duration / 60).rounded())
        return counted(tracks.count, "song") + (tracks.isEmpty ? "" : " · \(minutes) min")
    }
}

/// A heart on a pink gradient for Liked Music; the first track's album cover for a playlist.
struct PlaylistArtwork: View {
    @EnvironmentObject private var library: LibraryModel
    let playlist: Playlist
    let tracks: [Track]

    var body: some View {
        if playlist.isLiked {
            RoundedRectangle(cornerRadius: 8)
                .fill(LinearGradient(colors: [.pink, .purple], startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay {
                    Image(systemName: "heart.fill")
                        .font(.system(size: 44))
                        .foregroundStyle(.white)
                }
                .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
        } else {
            ArtworkView(image: cover)
        }
    }

    private var cover: NSImage? {
        for track in tracks.prefix(10) {
            if let album = library.album(containing: track), let image = library.thumbnail(for: album) {
                return image
            }
        }
        return nil
    }
}

/// A heart that likes or unlikes songs.
struct HeartButton: View {
    @EnvironmentObject private var playlists: PlaylistsModel
    let tracks: [Track]
    var size: CGFloat = 12

    var body: some View {
        let liked = !tracks.isEmpty && tracks.allSatisfy(playlists.isLiked)
        Button { playlists.toggleLike(tracks) } label: {
            Image(systemName: liked ? "heart.fill" : "heart")
                .font(.system(size: size))
                .foregroundStyle(liked ? Color.pink : Color.secondary)
        }
        .buttonStyle(.borderless)
        .disabled(tracks.isEmpty)
        .help(liked ? "Remove from Liked Music" : "Add to Liked Music")
        .accessibilityLabel(liked ? "Unlike" : "Like")
    }
}

/// "Like" and "Add to Playlist ▸" for a context menu.
struct PlaylistMenuItems: View {
    @EnvironmentObject private var playlists: PlaylistsModel
    let tracks: [Track]
    /// The playlist the menu is shown in, left out of "Add to Playlist".
    var excluding: Playlist.ID?

    var body: some View {
        let allLiked = !tracks.isEmpty && tracks.allSatisfy(playlists.isLiked)
        Button(allLiked ? "Remove from Liked Music" : "Add to Liked Music") { playlists.toggleLike(tracks) }
            .disabled(tracks.isEmpty)
        Menu("Add to Playlist") {
            Button("New Playlist…") { playlists.beginNewPlaylist(adding: tracks) }
            let targets = playlists.userPlaylists.filter { $0.id != excluding }
            if !targets.isEmpty { Divider() }
            ForEach(targets) { playlist in
                Button(playlist.name) { playlists.add(tracks, to: playlist.id) }
            }
        }
        .disabled(tracks.isEmpty)
    }
}
