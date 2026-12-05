import AppKit
import PurePlayCore
import MediaPlayer
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class PlayerModel: ObservableObject {
    static let shared = PlayerModel()

    enum Pane: String, CaseIterable, Identifiable {
        case queue = "Queue", drive = "Google Drive"
        var id: String { rawValue }
    }

    enum RepeatMode: String, CaseIterable, Identifiable {
        case off = "Off", all = "All", one = "One"
        var id: String { rawValue }
    }

    @Published var queue: [Track] = []
    @Published var selection: Set<Track.ID> = []
    @Published private(set) var currentID: Track.ID?
    @Published private(set) var currentArtwork: NSImage?
    @Published private(set) var isPlaying = false
    @Published var currentTime: TimeInterval = 0
    @Published var isScrubbing = false
    @Published private(set) var isLoading = false
    @Published private(set) var outputDeviceName = ""
    @Published private(set) var outputSampleRate: Double = 0
    @Published var errorMessage: String?
    @Published var isDropTargeted = false
    @Published var pane: Pane = .queue
    /// A Drive track waiting for its download before it can start.
    @Published private(set) var pendingID: Track.ID?

    @Published var volume: Double {
        didSet {
            engine.volume = Float(volume)
            UserDefaults.standard.set(volume, forKey: "volume")
        }
    }

    @Published var matchSampleRate: Bool {
        didSet {
            engine.matchSampleRate = matchSampleRate
            UserDefaults.standard.set(matchSampleRate, forKey: "matchSampleRate")
        }
    }

    @Published var repeatMode: RepeatMode {
        didSet {
            UserDefaults.standard.set(repeatMode.rawValue, forKey: "repeatMode")
            engine.refreshNext()
        }
    }

    @Published var gapless: Bool {
        didSet {
            engine.gapless = gapless
            UserDefaults.standard.set(gapless, forKey: "gapless")
            engine.refreshNext()
        }
    }

    let drive = DriveModel()
    let discord = DiscordPresence()
    private let engine = PlaybackEngine()
    private var timer: Timer?

    private init() {
        let defaults = UserDefaults.standard
        volume = defaults.object(forKey: "volume") as? Double ?? 1.0
        matchSampleRate = defaults.object(forKey: "matchSampleRate") as? Bool ?? true
        repeatMode = RepeatMode(rawValue: defaults.string(forKey: "repeatMode") ?? "") ?? .off
        gapless = defaults.object(forKey: "gapless") as? Bool ?? true

        engine.volume = Float(volume)
        engine.matchSampleRate = matchSampleRate
        engine.gapless = gapless
        engine.onFinished = { [weak self] in self?.trackFinished() }
        engine.onAdvance = { [weak self] track in self?.didAdvance(to: track) }
        // Only offer a Drive track for gapless scheduling once its file is on disk.
        engine.nextTrackProvider = { [weak self] in
            guard let next = self?.upcomingTrack else { return nil }
            return next.isRemote && !AudioCache.shared.contains(next.url) ? nil : next
        }
        drive.protectedFiles = { [weak self] in
            Set([self?.currentTrack, self?.upcomingTrack].compactMap { $0?.url.lastPathComponent })
        }

        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        setUpRemoteCommands()
        refreshOutputInfo()
    }

    var currentTrack: Track? { queue.first { $0.id == currentID } }
    var currentIndex: Int? { queue.firstIndex { $0.id == currentID } }
    var duration: TimeInterval { currentTrack?.duration ?? 0 }

    /// What plays after the current track, honouring the repeat mode.
    var upcomingTrack: Track? {
        guard let index = currentIndex else { return nil }
        if repeatMode == .one { return queue[index] }
        if index + 1 < queue.count { return queue[index + 1] }
        return repeatMode == .all ? queue.first : nil
    }

    /// True when the hardware runs at a different rate than the file, i.e. Core Audio is resampling.
    var isResampling: Bool {
        guard let track = currentTrack, outputSampleRate > 0 else { return false }
        return track.sampleRate != outputSampleRate
    }

    // MARK: - Queue

    func presentOpenPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.audio]
        panel.message = "Choose music files or folders"
        if panel.runModal() == .OK { add(urls: panel.urls) }
    }

    /// Adds files (folders are scanned recursively). Starts playback if nothing is playing.
    func add(urls: [URL], playFirst: Bool = false) {
        Task {
            isLoading = true
            defer { isLoading = false }
            let files = await Task.detached { Self.expand(urls) }.value
            var loaded: [Track] = []
            for file in files {
                if let track = await TrackLoader.load(url: file) { loaded.append(track) }
            }
            loaded.sort(by: Self.albumOrder)
            if loaded.isEmpty {
                errorMessage = "No playable audio files found."
                return
            }
            queue.append(contentsOf: loaded)
            engine.refreshNext()
            if playFirst || !isPlaying, let first = loaded.first {
                if playFirst || currentID == nil { play(first.id) }
            }
        }
    }

    func remove(_ ids: Set<Track.ID>) {
        if let currentID, ids.contains(currentID) { stop() }
        queue.removeAll { ids.contains($0.id) }
        selection.subtract(ids)
        engine.refreshNext()
    }

    func clear() {
        stop()
        queue.removeAll()
        selection.removeAll()
    }

    nonisolated private static func expand(_ urls: [URL]) -> [URL] {
        var result: [URL] = []
        let fm = FileManager.default
        for url in urls {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                let walker = fm.enumerator(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
                while let file = walker?.nextObject() as? URL {
                    if TrackLoader.isSupported(file) { result.append(file) }
                }
            } else if TrackLoader.isSupported(url) {
                result.append(url)
            }
        }
        return result
    }

    /// Folder, then disc, then track number, then filename.
    nonisolated private static func albumOrder(_ a: Track, _ b: Track) -> Bool {
        let dirA = a.url.deletingLastPathComponent().path, dirB = b.url.deletingLastPathComponent().path
        if dirA != dirB { return dirA.localizedStandardCompare(dirB) == .orderedAscending }
        if (a.discNumber ?? 1) != (b.discNumber ?? 1) { return (a.discNumber ?? 1) < (b.discNumber ?? 1) }
        if let ta = a.trackNumber, let tb = b.trackNumber, ta != tb { return ta < tb }
        return a.url.lastPathComponent.localizedStandardCompare(b.url.lastPathComponent) == .orderedAscending
    }

    // MARK: - Transport

    func play(_ id: Track.ID) {
        guard let track = queue.first(where: { $0.id == id }) else { return }
        guard track.isRemote, !AudioCache.shared.contains(track.url) else {
            pendingID = nil
            start(track)
            return
        }
        // Drive track not downloaded yet: show it as current, fetch, then start.
        engine.stop()
        isPlaying = false
        setCurrent(track)
        pendingID = id
        updateNowPlaying()
        Task {
            do {
                try await drive.ensureCached(track)
            } catch {
                if pendingID == id {
                    pendingID = nil
                    if !(error is CancellationError) {
                        errorMessage = "Couldn’t download “\(track.title)” from Google Drive: \(error.localizedDescription)"
                    }
                }
                return
            }
            guard pendingID == id else { return } // the user picked something else meanwhile
            pendingID = nil
            start(track)
        }
    }

    private func start(_ track: Track) {
        do {
            try engine.load(track)
            engine.play()
            setCurrent(track)
            isPlaying = engine.state == .playing
        } catch {
            errorMessage = "Couldn’t play “\(track.url.lastPathComponent)”: \(error.localizedDescription)"
        }
        refreshOutputInfo()
        updateNowPlaying()
        trackDidStart(track)
    }

    /// Housekeeping whenever a track starts, by any route.
    private func trackDidStart(_ track: Track) {
        if track.isRemote {
            AudioCache.shared.markUsed(track.url)
            loadRemoteDetails(track)
        }
        if let next = upcomingTrack { drive.prefetch(next) }
    }

    /// Reads cover art and exact format from a downloaded Drive file.
    private func loadRemoteDetails(_ track: Track) {
        Task {
            guard let full = await TrackLoader.load(url: track.url) else { return }
            for index in queue.indices where queue[index].driveFileID == track.driveFileID {
                queue[index].adoptDetails(from: full, includeArtwork: true)
            }
            if currentTrack?.driveFileID == track.driveFileID {
                currentArtwork = full.artwork.flatMap(NSImage.init(data:))
                updateNowPlaying()
            }
            if let fileID = track.driveFileID { drive.updateDetails(fileID: fileID, from: full) }
        }
    }

    // MARK: - Drive library actions

    /// Plays a Drive track with the rest of its album queued around it.
    func playFromLibrary(_ track: Track) {
        let album = track.album.isEmpty ? [] : drive.library.filter {
            $0.album == track.album && ($0.albumArtist ?? $0.artist) == (track.albumArtist ?? track.artist)
        }
        let tracks = album.isEmpty ? [track] : album
        let startIndex = tracks.firstIndex { $0.id == track.id } ?? 0
        let copies = tracks.map { $0.copyWithNewID() }
        queue = copies
        selection = []
        play(copies[startIndex].id)
    }

    func enqueue(_ tracks: [Track]) {
        queue.append(contentsOf: tracks.map { $0.copyWithNewID() })
        engine.refreshNext()
    }

    func playNext(_ tracks: [Track]) {
        let at = currentIndex.map { $0 + 1 } ?? queue.count
        queue.insert(contentsOf: tracks.map { $0.copyWithNewID() }, at: at)
        engine.refreshNext()
        if let first = queue[safe: at] { drive.prefetch(first) }
    }

    func togglePlayPause() {
        if currentID == nil {
            if let id = queue.first(where: { selection.contains($0.id) })?.id ?? queue.first?.id { play(id) }
            return
        }
        switch engine.state {
        case .playing: engine.pause()
        case .paused: engine.play()
        case .stopped:
            if let currentID { play(currentID) }
            return
        }
        isPlaying = engine.state == .playing
        updateNowPlaying()
    }

    func next() {
        guard let index = currentIndex else { return }
        if index + 1 < queue.count {
            play(queue[index + 1].id)
        } else if repeatMode == .all, let first = queue.first {
            play(first.id)
        }
    }

    func previous() {
        guard let index = currentIndex else { return }
        if currentTime > 3 || index == 0 {
            seek(to: 0)
        } else {
            play(queue[index - 1].id)
        }
    }

    func seek(to time: TimeInterval) {
        engine.seek(to: time)
        currentTime = time
        updateNowPlaying()
    }

    func stop() {
        pendingID = nil
        engine.stop()
        currentID = nil
        currentArtwork = nil
        currentTime = 0
        isPlaying = false
        updateNowPlaying()
    }

    private func setCurrent(_ track: Track) {
        currentID = track.id
        currentArtwork = track.artwork.flatMap(NSImage.init(data:))
        currentTime = 0
    }

    /// The engine ran straight on into the next track without stopping.
    private func didAdvance(to track: Track) {
        setCurrent(track)
        refreshOutputInfo()
        updateNowPlaying()
        trackDidStart(track)
    }

    /// The engine stopped at the end of a track (nothing scheduled after it, or the next
    /// file has a different format and needs a fresh start, e.g. to change sample rate).
    private func trackFinished() {
        if let next = upcomingTrack {
            play(next.id)
        } else {
            isPlaying = false
            currentTime = duration
            updateNowPlaying()
        }
    }

    private func tick() {
        guard !isScrubbing, currentID != nil, pendingID == nil else { return }
        currentTime = engine.currentTime
        // Keep the device/rate label honest if something else changes the hardware rate.
        if engine.outputSampleRate != outputSampleRate { refreshOutputInfo() }
    }

    private func refreshOutputInfo() {
        outputDeviceName = OutputDevice.systemDefault()?.name ?? ""
        outputSampleRate = engine.outputSampleRate > 0
            ? engine.outputSampleRate
            : OutputDevice.systemDefault()?.nominalSampleRate ?? 0
    }

    // MARK: - Now Playing & media keys

    private func setUpRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ action: @escaping @MainActor () -> Void) {
            command.addTarget { _ in
                Task { @MainActor in action() }
                return .success
            }
        }
        on(center.togglePlayPauseCommand) { [weak self] in self?.togglePlayPause() }
        on(center.playCommand) { [weak self] in if self?.isPlaying == false { self?.togglePlayPause() } }
        on(center.pauseCommand) { [weak self] in if self?.isPlaying == true { self?.togglePlayPause() } }
        on(center.nextTrackCommand) { [weak self] in self?.next() }
        on(center.previousTrackCommand) { [weak self] in self?.previous() }
        center.changePlaybackPositionCommand.addTarget { event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let position = event.positionTime
            Task { @MainActor in PlayerModel.shared.seek(to: position) }
            return .success
        }
    }

    private func updateNowPlaying() {
        discord.update(track: currentTrack, isPlaying: isPlaying, elapsed: currentTime)
        let center = MPNowPlayingInfoCenter.default()
        guard let track = currentTrack else {
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyAlbumTitle: track.album,
            MPMediaItemPropertyPlaybackDuration: track.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
        ]
        if let image = currentArtwork {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        }
        center.nowPlayingInfo = info
        center.playbackState = isPlaying ? .playing : .paused
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
