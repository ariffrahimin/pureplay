import AppKit
import PurePlayCore
import SwiftUI

/// Google Drive state for the UI: sign-in, the synced library, downloads and the cache.
@MainActor
final class DriveModel: ObservableObject {
    @Published var clientID: String {
        didSet { saveConfig() }
    }
    @Published var clientSecret: String {
        didSet { saveConfig() }
    }
    @Published private(set) var isSignedIn = false
    @Published private(set) var isSigningIn = false
    @Published private(set) var account: String?
    @Published private(set) var library: [Track] = []
    @Published private(set) var isSyncing = false
    @Published private(set) var syncDone = 0
    @Published private(set) var syncTotal = 0
    @Published private(set) var lastSynced: Date?
    @Published private(set) var cachedFiles: Set<String> = []
    @Published private(set) var cacheSize: Int64 = 0
    /// Drive file ID -> download progress (0...1) for files being fetched.
    @Published private(set) var downloadProgress: [String: Double] = [:]
    @Published var errorMessage: String?
    @Published var searchText = ""
    @Published var selection: Set<Track.ID> = []
    @Published var cacheLimitGB: Int {
        didSet {
            UserDefaults.standard.set(cacheLimitGB, forKey: "driveCacheLimitGB")
            enforceCacheLimit()
        }
    }

    static let cacheLimitChoices = [1, 2, 5, 10, 20, 50]
    /// How often the library is re-listed while the app is open.
    static let syncInterval: TimeInterval = 10 * 60

    let auth = GoogleAuth()
    let client: DriveClient
    /// Cache files that must survive eviction (the playing and the next track).
    var protectedFiles: () -> Set<String> = { [] }

    private var signInTask: Task<Void, Never>?
    private var syncTask: Task<Void, Never>?
    private var downloads: [String: Task<Void, Error>] = [:]
    private var timer: Timer?

    init() {
        let defaults = UserDefaults.standard
        clientID = defaults.string(forKey: "googleClientID") ?? ""
        clientSecret = defaults.string(forKey: "googleClientSecret") ?? ""
        cacheLimitGB = defaults.object(forKey: "driveCacheLimitGB") as? Int ?? 5
        client = DriveClient(auth: auth)
        library = DriveLibrary.loadSaved()
        refreshCacheState()

        let config = self.config
        Task {
            await auth.configure(config)
            isSignedIn = await auth.isSignedIn
            if isSignedIn {
                await loadAccount()
                sync()
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval: Self.syncInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sync() }
        }
    }

    var config: GoogleOAuthConfig { GoogleOAuthConfig(clientID: clientID, clientSecret: clientSecret) }
    var isConfigured: Bool { config.isComplete }

    var filteredLibrary: [Track] {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return library }
        return library.filter {
            $0.title.localizedCaseInsensitiveContains(query)
                || $0.artist.localizedCaseInsensitiveContains(query)
                || $0.album.localizedCaseInsensitiveContains(query)
        }
    }

    func isCached(_ track: Track) -> Bool { cachedFiles.contains(track.url.lastPathComponent) }

    // MARK: - Account

    func signIn() {
        guard signInTask == nil else { return }
        errorMessage = nil
        let config = self.config
        signInTask = Task {
            isSigningIn = true
            defer {
                isSigningIn = false
                signInTask = nil
            }
            do {
                await auth.configure(config)
                try await auth.signIn { url in
                    DispatchQueue.main.async { NSWorkspace.shared.open(url) }
                }
                isSignedIn = true
                NSApp.activate(ignoringOtherApps: true)
                await loadAccount()
                sync()
            } catch GoogleAuthError.cancelled {
                // User cancelled; nothing to report.
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func cancelSignIn() {
        signInTask?.cancel()
    }

    func signOut() {
        syncTask?.cancel()
        Task {
            await auth.signOut()
            isSignedIn = false
            account = nil
            library = []
            selection = []
            lastSynced = nil
            DriveLibrary.save([])
            clearCache()
        }
    }

    private func loadAccount() async {
        guard let info = try? await client.account() else { return }
        account = info.email.isEmpty ? info.name : info.email
    }

    private func saveConfig() {
        UserDefaults.standard.set(clientID, forKey: "googleClientID")
        UserDefaults.standard.set(clientSecret, forKey: "googleClientSecret")
        let config = self.config
        Task { await auth.configure(config) }
    }

    // MARK: - Library

    /// Re-lists Drive; only new or changed files are read.
    func sync() {
        guard isSignedIn, syncTask == nil else { return }
        syncTask = Task {
            isSyncing = true
            syncDone = 0
            syncTotal = 0
            defer {
                isSyncing = false
                syncTask = nil
            }
            do {
                let tracks = try await DriveLibrary.sync(client: client, existing: library) { done, total in
                    Task { @MainActor in
                        self.syncDone = done
                        self.syncTotal = total
                    }
                }
                library = tracks
                DriveLibrary.save(tracks)
                lastSynced = Date()
                errorMessage = nil
            } catch is CancellationError {
            } catch GoogleAuthError.notSignedIn {
                isSignedIn = false
                errorMessage = GoogleAuthError.notSignedIn.localizedDescription
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    /// Stores full details read from a downloaded file (exact format, tags of non-FLAC files).
    func updateDetails(fileID: String, from full: Track) {
        guard let index = library.firstIndex(where: { $0.driveFileID == fileID }) else { return }
        library[index].adoptDetails(from: full, includeArtwork: false)
        DriveLibrary.save(library)
    }

    // MARK: - Downloads & cache

    /// Downloads a track's file unless it's already cached. Concurrent calls share one download.
    func ensureCached(_ track: Track) async throws {
        guard let fileID = track.driveFileID else { return }
        if AudioCache.shared.contains(track.url) {
            AudioCache.shared.markUsed(track.url)
            return
        }
        if let running = downloads[fileID] { return try await running.value }

        let client = self.client
        let task = Task<Void, Error> {
            try await client.download(fileID: fileID, to: track.url) { fraction in
                Task { @MainActor in
                    guard self.downloads[fileID] != nil else { return }
                    self.downloadProgress[fileID] = fraction
                }
            }
        }
        downloads[fileID] = task
        downloadProgress[fileID] = 0
        defer {
            downloads[fileID] = nil
            downloadProgress[fileID] = nil
        }
        try await task.value
        cachedFiles.insert(track.url.lastPathComponent)
        enforceCacheLimit()
    }

    /// Starts a download in the background (e.g. the next track in the queue).
    func prefetch(_ track: Track) {
        guard track.isRemote, !isCached(track) else { return }
        Task { try? await ensureCached(track) }
    }

    func enforceCacheLimit() {
        AudioCache.shared.evict(toFit: Int64(cacheLimitGB) * 1_000_000_000, keeping: protectedFiles())
        refreshCacheState()
    }

    func clearCache() {
        AudioCache.shared.removeAll(keeping: protectedFiles())
        refreshCacheState()
    }

    func refreshCacheState() {
        cachedFiles = AudioCache.shared.fileNames
        cacheSize = AudioCache.shared.totalSize
    }

    func openInDrive(_ track: Track) {
        guard let id = track.driveFileID,
              let url = URL(string: "https://drive.google.com/file/d/\(id)/view")
        else { return }
        NSWorkspace.shared.open(url)
    }
}
