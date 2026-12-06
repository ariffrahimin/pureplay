import PurePlayCore
import SwiftUI

struct LibraryView: View {
    @EnvironmentObject private var library: LibraryModel

    var body: some View {
        if library.folders.isEmpty {
            ContentUnavailableView {
                Label("Add Your Music Folder", systemImage: "music.note.house")
            } description: {
                Text("Choose the folders that hold your music. PurePlay keeps them as a library of albums and notices new music by itself.")
            } actions: {
                Button("Choose Folder…") { library.addFolder() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            }
        } else if let album = library.openAlbum {
            AlbumDetailView(album: album)
        } else {
            VStack(spacing: 0) {
                LibraryHeader()
                Divider()
                switch library.mode {
                case .albums: AlbumGrid()
                case .songs: LibrarySongsTable()
                }
            }
        }
    }
}

struct LibraryHeader: View {
    @EnvironmentObject private var library: LibraryModel

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search albums, artists and songs", text: $library.searchText)
                    .textFieldStyle(.plain)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary))
            .frame(maxWidth: 320)

            Picker("Show", selection: $library.mode) {
                ForEach(LibraryModel.Mode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()

            Spacer()

            if library.isScanning {
                ProgressView().controlSize(.small)
                Text(library.scanTotal > 0 ? "Reading \(library.scanDone) of \(library.scanTotal)…" : "Checking folders…")
                    .foregroundStyle(.secondary)
            } else {
                Text(counted(library.albums.count, "album") + " · " + counted(library.tracks.count, "song"))
                    .foregroundStyle(.secondary)
            }
            Button { library.scan() } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.borderless)
                .disabled(library.isScanning)
                .help("Check your music folders for changes")
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

// MARK: - Albums

struct AlbumGrid: View {
    @EnvironmentObject private var library: LibraryModel
    @EnvironmentObject private var model: PlayerModel

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 210), spacing: 22)], spacing: 26) {
                ForEach(library.filteredAlbums) { album in
                    Button { library.openAlbum = album } label: {
                        AlbumCard(album: album).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu { AlbumMenu(album: album) }
                }
            }
            .padding(22)
        }
        .overlay {
            if library.albums.isEmpty && !library.isScanning {
                ContentUnavailableView {
                    Label("No Music Found", systemImage: "music.note")
                } description: {
                    Text("PurePlay looks for FLAC, ALAC, WAV, AIFF, MP3 and AAC files in your music folders.")
                }
            } else if !library.albums.isEmpty && library.filteredAlbums.isEmpty {
                ContentUnavailableView.search(text: library.searchText)
            }
        }
    }
}

struct AlbumCard: View {
    @EnvironmentObject private var library: LibraryModel
    @EnvironmentObject private var model: PlayerModel
    let album: LibraryAlbum

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ArtworkView(image: library.thumbnail(for: album))
                .aspectRatio(1, contentMode: .fit)
                .overlay(alignment: .bottomTrailing) {
                    if isPlaying {
                        Image(systemName: "speaker.wave.2.fill")
                            .font(.caption)
                            .padding(6)
                            .background(Circle().fill(.regularMaterial))
                            .padding(8)
                    }
                }
            Text(album.title)
                .font(.callout.weight(.medium))
                .lineLimit(1)
            Text(album.artist.isEmpty ? "Unknown Artist" : album.artist)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .help("\(album.title) — \(album.artist)")
    }

    private var isPlaying: Bool {
        guard let current = model.currentTrack else { return false }
        return album.tracks.contains { $0.url == current.url }
    }
}

struct AlbumMenu: View {
    @EnvironmentObject private var library: LibraryModel
    @EnvironmentObject private var model: PlayerModel
    let album: LibraryAlbum

    var body: some View {
        Button("Play") { model.play(tracks: album.tracks, startingAt: album.tracks[0]) }
        Button("Play Next") { model.playNext(album.tracks) }
        Button("Add to Queue") { model.enqueue(album.tracks) }
        Divider()
        PlaylistMenuItems(tracks: album.tracks)
        Divider()
        Button("Show in Finder") { library.showInFinder(album.tracks) }
    }
}

struct AlbumDetailView: View {
    @EnvironmentObject private var library: LibraryModel
    @EnvironmentObject private var model: PlayerModel
    let album: LibraryAlbum

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .bottom, spacing: 20) {
                ArtworkView(image: library.thumbnail(for: album))
                    .frame(width: 150, height: 150)
                VStack(alignment: .leading, spacing: 6) {
                    Button { library.openAlbum = nil } label: {
                        Label("Library", systemImage: "chevron.left")
                    }
                    .buttonStyle(.link)
                    .keyboardShortcut(.cancelAction)
                    Spacer(minLength: 0)
                    Text(album.title)
                        .font(.title.weight(.bold))
                        .lineLimit(2)
                    Text(album.artist)
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text(details)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    HStack {
                        Button { model.play(tracks: album.tracks, startingAt: album.tracks[0]) } label: {
                            Label("Play", systemImage: "play.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        Button("Play Next") { model.playNext(album.tracks) }
                        Button("Add to Queue") { model.enqueue(album.tracks) }
                        Menu {
                            PlaylistMenuItems(tracks: album.tracks)
                        } label: {
                            Image(systemName: "ellipsis")
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                    }
                    .padding(.top, 4)
                }
                Spacer()
            }
            .frame(height: 150)
            .padding(20)
            Divider()
            Table(album.tracks, selection: $library.albumSelection) {
                TableColumn("") { track in
                    if track.url == model.currentTrack?.url {
                        Image(systemName: model.isPlaying ? "speaker.wave.2.fill" : "speaker.fill")
                            .foregroundStyle(Color.accentColor)
                    }
                }
                .width(18)
                TableColumn("") { track in HeartButton(tracks: [track]) }
                    .width(20)
                TableColumn("#") { track in
                    Text(track.trackNumber.map(String.init) ?? "").foregroundStyle(.secondary)
                }
                .width(28)
                TableColumn("Title", value: \.title)
                TableColumn("Artist", value: \.artist)
                TableColumn("Format") { track in
                    Text(track.shortFormat)
                        .foregroundStyle(track.isLossless ? Color.primary : Color.secondary)
                }
                .width(min: 80, ideal: 100)
                TableColumn("Time") { track in
                    Text(track.duration > 0 ? formatTime(track.duration) : "").monospacedDigit()
                }
                .width(52)
            }
            .contextMenu(forSelectionType: Track.ID.self) { ids in
                let tracks = album.tracks.filter { ids.contains($0.id) }
                TrackMenu(tracks: tracks, playAction: { if let first = tracks.first { model.play(tracks: album.tracks, startingAt: first) } })
            } primaryAction: { ids in
                if let track = album.tracks.first(where: { ids.contains($0.id) }) {
                    model.play(tracks: album.tracks, startingAt: track)
                }
            }
        }
    }

    private var details: String {
        let songs = counted(album.tracks.count, "song")
        let minutes = "\(Int((album.duration / 60).rounded())) min"
        return [album.year.map(String.init), songs, minutes, album.formatSummary]
            .compactMap { $0 }
            .joined(separator: " · ")
    }
}

// MARK: - Songs

struct LibrarySongsTable: View {
    @EnvironmentObject private var library: LibraryModel
    @EnvironmentObject private var model: PlayerModel

    var body: some View {
        Table(library.filteredTracks, selection: $library.songSelection) {
            TableColumn("") { track in
                if track.url == model.currentTrack?.url {
                    Image(systemName: model.isPlaying ? "speaker.wave.2.fill" : "speaker.fill")
                        .foregroundStyle(Color.accentColor)
                }
            }
            .width(18)
            TableColumn("") { track in HeartButton(tracks: [track]) }
                .width(20)
            TableColumn("Title", value: \.title)
            TableColumn("Artist", value: \.artist)
            TableColumn("Album", value: \.album)
            TableColumn("Year") { track in
                Text(track.year.map(String.init) ?? "").foregroundStyle(.secondary)
            }
            .width(44)
            TableColumn("Format") { track in
                Text(track.shortFormat)
                    .foregroundStyle(track.isLossless ? Color.primary : Color.secondary)
            }
            .width(min: 80, ideal: 100)
            TableColumn("Time") { track in
                Text(track.duration > 0 ? formatTime(track.duration) : "").monospacedDigit()
            }
            .width(52)
        }
        .contextMenu(forSelectionType: Track.ID.self) { ids in
            let tracks = library.tracks.filter { ids.contains($0.id) }
            TrackMenu(tracks: tracks, playAction: { if let first = tracks.first { playWithAlbum(first) } })
            if let first = tracks.first, let album = library.album(containing: first) {
                Button("Go to Album") { library.openAlbum = album }
            }
        } primaryAction: { ids in
            if let track = library.tracks.first(where: { ids.contains($0.id) }) { playWithAlbum(track) }
        }
        .overlay {
            if library.tracks.isEmpty && !library.isScanning {
                ContentUnavailableView {
                    Label("No Music Found", systemImage: "music.note")
                } description: {
                    Text("PurePlay looks for FLAC, ALAC, WAV, AIFF, MP3 and AAC files in your music folders.")
                }
            } else if !library.tracks.isEmpty && library.filteredTracks.isEmpty {
                ContentUnavailableView.search(text: library.searchText)
            }
        }
    }

    /// Plays a song with the rest of its album queued around it.
    private func playWithAlbum(_ track: Track) {
        let tracks = library.album(containing: track)?.tracks ?? [track]
        model.play(tracks: tracks, startingAt: track)
    }
}

struct TrackMenu: View {
    @EnvironmentObject private var library: LibraryModel
    @EnvironmentObject private var model: PlayerModel
    let tracks: [Track]
    let playAction: () -> Void

    var body: some View {
        Button("Play", action: playAction)
        Button("Play Next") { model.playNext(tracks) }
        Button("Add to Queue") { model.enqueue(tracks) }
        Divider()
        PlaylistMenuItems(tracks: tracks)
        Divider()
        Button("Show in Finder") { library.showInFinder(tracks) }
    }
}

/// "1 song", "12 songs".
func counted(_ count: Int, _ noun: String) -> String {
    "\(count) \(noun)\(count == 1 ? "" : "s")"
}
