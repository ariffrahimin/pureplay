import AppKit
import PurePlayCore
import SwiftUI

/// SoundCloud downloads for the UI: settings, the pasted link, and one job per track.
@MainActor
final class SoundCloudModel: ObservableObject {
    struct Job: Identifiable {
        enum State {
            case waiting
            case downloading(Double)
            case saved(SavedDownload)
            case unavailable(String)
            case failed(String)

            var isActive: Bool {
                switch self {
                case .waiting, .downloading: return true
                default: return false
                }
            }
        }

        /// Unique per row: retrying a failed track adds a new row for the same track.
        let id = UUID()
        let trackID: Int
        let title: String
        let artist: String
        let track: SoundCloudTrack
        var state: State
    }

    @Published var clientID: String {
        didSet { saveConfig() }
    }
    @Published var clientSecret: String {
        didSet { saveConfig() }
    }
    /// Where `SoundCloud/<Artist>/…` goes; nil until a library folder exists or one is chosen.
    @Published private(set) var downloadFolder: URL?
    @Published var isSheetPresented = false
    @Published var link = ""
    @Published private(set) var isResolving = false
    @Published private(set) var jobs: [Job] = []
    @Published var errorMessage: String?

    static let maxConcurrent = 2

    private let library: LibraryModel
    private let auth = SoundCloudAuth()
    private let client: SoundCloudClient
    private let downloader: SoundCloudDownloader
    private var running = 0

    init(library: LibraryModel) {
        self.library = library
        let defaults = UserDefaults.standard
        clientID = defaults.string(forKey: "soundCloudClientID") ?? ""
        clientSecret = SoundCloudAuth.loadSecret() ?? ""
        downloadFolder = defaults.string(forKey: "soundCloudDownloadFolder").map { URL(fileURLWithPath: $0, isDirectory: true) }
        client = SoundCloudClient(auth: auth)
        downloader = SoundCloudDownloader(client: client)
        let config = self.config
        Task { await auth.configure(config) }
    }

    var config: SoundCloudConfig { SoundCloudConfig(clientID: clientID, clientSecret: clientSecret) }
    var isConfigured: Bool { config.isComplete }

    /// The chosen folder, else the first library folder.
    var effectiveFolder: URL? { downloadFolder ?? library.folders.first }

    var hasFinishedJobs: Bool { jobs.contains { !$0.state.isActive } }

    private func saveConfig() {
        UserDefaults.standard.set(clientID, forKey: "soundCloudClientID")
        SoundCloudAuth.saveSecret(config.clientSecret)
        let config = self.config
        Task { await auth.configure(config) }
    }

    // MARK: - Folder

    @discardableResult
    func chooseDownloadFolder() -> Bool {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.message = "Choose where SoundCloud downloads are saved"
        panel.directoryURL = effectiveFolder
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        downloadFolder = url
        UserDefaults.standard.set(url.path, forKey: "soundCloudDownloadFolder")
        return true
    }

    // MARK: - Downloads

    func startDownload() {
        errorMessage = nil
        guard isConfigured else {
            errorMessage = SoundCloudError.notConfigured.localizedDescription
            return
        }
        guard let url = SoundCloudLink.normalize(link) else {
            errorMessage = SoundCloudError.badLink.localizedDescription
            return
        }
        if effectiveFolder == nil, !chooseDownloadFolder() { return }

        isResolving = true
        Task {
            defer { isResolving = false }
            do {
                let tracks = try await client.resolve(url).tracks
                var seen = Set(jobs.filter(\.state.isActive).map(\.trackID))
                for track in tracks where seen.insert(track.id).inserted {
                    jobs.append(Job(trackID: track.id, title: track.displayTitle, artist: track.artistName, track: track, state: .waiting))
                }
                if tracks.isEmpty { errorMessage = "That set has no tracks." }
                link = ""
                pump()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func clearFinished() {
        jobs.removeAll { !$0.state.isActive }
    }

    /// Starts waiting jobs, at most `maxConcurrent` at a time.
    private func pump() {
        guard let root = effectiveFolder else { return }
        while running < Self.maxConcurrent, let index = jobs.firstIndex(where: { if case .waiting = $0.state { return true } else { return false } }) {
            let jobID = jobs[index].id
            let track = jobs[index].track
            update(jobID, .downloading(0))
            running += 1
            Task {
                let state: Job.State
                do {
                    let saved = try await downloader.download(track, into: root) { fraction in
                        Task { @MainActor in self.updateProgress(jobID, fraction) }
                    }
                    state = .saved(saved)
                } catch SoundCloudError.downloadsDisabled {
                    state = .unavailable("No original available")
                } catch SoundCloudError.downloadLimitReached {
                    state = .unavailable("Download limit reached")
                } catch {
                    state = .failed(error.localizedDescription)
                }
                running -= 1
                update(jobID, state)
                pump()
            }
        }
    }

    private func updateProgress(_ id: UUID, _ fraction: Double) {
        guard let index = jobs.firstIndex(where: { $0.id == id }), case .downloading = jobs[index].state else { return }
        jobs[index].state = .downloading(fraction)
    }

    private func update(_ id: UUID, _ state: Job.State) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[index].state = state
    }
}
