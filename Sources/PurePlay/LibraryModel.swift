import AppKit
import PurePlayCore
import SwiftUI

/// The local music library: the folders the user picked, scanned into albums and kept up to
/// date as files change.
@MainActor
final class LibraryModel: ObservableObject {
    enum Mode: String, CaseIterable, Identifiable {
        case albums = "Albums", songs = "Songs"
        var id: String { rawValue }
    }

    @Published private(set) var folders: [URL]
    @Published private(set) var albums: [LibraryAlbum] = []
    /// All tracks, ordered by artist, album, disc and track.
    @Published private(set) var tracks: [Track] = []
    @Published private(set) var isScanning = false
    @Published private(set) var scanDone = 0
    @Published private(set) var scanTotal = 0
    @Published var searchText = ""
    @Published var mode: Mode {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: "libraryMode") }
    }
    /// The album whose page is open, if any.
    @Published var openAlbum: LibraryAlbum?
    @Published var songSelection: Set<Track.ID> = []
    @Published var albumSelection: Set<Track.ID> = []

    private var items: [LibraryEntry] = []
    private var scanTask: Task<Void, Never>?
    private var rescanRequested = false
    private var watcher: FolderWatcher?
    private let thumbnails = NSCache<NSString, NSImage>()

    init() {
        let defaults = UserDefaults.standard
        folders = (defaults.stringArray(forKey: "libraryFolders") ?? []).map { URL(fileURLWithPath: $0, isDirectory: true) }
        mode = Mode(rawValue: defaults.string(forKey: "libraryMode") ?? "") ?? .albums
        let prefixes = folders.map { $0.path.hasSuffix("/") ? $0.path : $0.path + "/" }
        items = LocalLibrary.loadSaved().filter { entry in prefixes.contains { entry.track.url.path.hasPrefix($0) } }
        rebuild()
        watchFolders()
        if !folders.isEmpty { scan() }
    }

    var filteredAlbums: [LibraryAlbum] {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return albums }
        return albums.filter {
            $0.title.localizedCaseInsensitiveContains(query)
                || $0.artist.localizedCaseInsensitiveContains(query)
                || $0.tracks.contains { $0.title.localizedCaseInsensitiveContains(query) }
        }
    }

    var filteredTracks: [Track] {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return tracks }
        return tracks.filter {
            $0.title.localizedCaseInsensitiveContains(query)
                || $0.artist.localizedCaseInsensitiveContains(query)
                || $0.album.localizedCaseInsensitiveContains(query)
        }
    }

    func album(containing track: Track) -> LibraryAlbum? {
        let key = LocalLibrary.albumKey(for: track)
        return albums.first { $0.id == key }
    }

    func thumbnail(for album: LibraryAlbum) -> NSImage? {
        if let cached = thumbnails.object(forKey: album.id as NSString) { return cached }
        let url = LocalLibrary.artworkURL(forAlbum: album.id)
        guard let image = NSImage(contentsOf: url) else { return nil }
        thumbnails.setObject(image, forKey: album.id as NSString)
        return image
    }

    // MARK: - Folders

    func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add to Library"
        panel.message = "Choose the folders that hold your music"
        guard panel.runModal() == .OK else { return }
        let new = panel.urls.filter { url in !folders.contains { $0.path == url.path } }
        guard !new.isEmpty else { return }
        folders.append(contentsOf: new)
        foldersChanged()
    }

    func removeFolder(_ folder: URL) {
        folders.removeAll { $0.path == folder.path }
        let prefix = folder.path.hasSuffix("/") ? folder.path : folder.path + "/"
        items.removeAll { $0.track.url.path.hasPrefix(prefix) }
        LocalLibrary.save(items)
        rebuild()
        foldersChanged()
    }

    func showInFinder(_ tracks: [Track]) {
        NSWorkspace.shared.activateFileViewerSelecting(tracks.map(\.url))
    }

    private func foldersChanged() {
        UserDefaults.standard.set(folders.map(\.path), forKey: "libraryFolders")
        watchFolders()
        scan()
    }

    private func watchFolders() {
        watcher = FolderWatcher(folders: folders) { [weak self] in
            MainActor.assumeIsolated { self?.scan() }
        }
    }

    // MARK: - Scanning

    /// Re-reads the folders; only new and changed files are opened. A scan requested while
    /// one is running happens right after it.
    func scan() {
        guard scanTask == nil else {
            rescanRequested = true
            return
        }
        scanTask = Task {
            isScanning = true
            defer {
                isScanning = false
                scanTask = nil
                if rescanRequested {
                    rescanRequested = false
                    scan()
                }
            }
            let result = await LocalLibrary.scan(folders: folders, existing: items) { done, total in
                Task { @MainActor in
                    self.scanDone = done
                    self.scanTotal = total
                }
            }
            items = result
            LocalLibrary.save(result)
            thumbnails.removeAllObjects()
            rebuild()
        }
    }

    private func rebuild() {
        albums = LocalLibrary.albums(from: items)
        tracks = albums.flatMap(\.tracks)
        if let open = openAlbum {
            openAlbum = albums.first { $0.id == open.id }
        }
    }
}
