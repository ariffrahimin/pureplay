import AppKit
import PurePlayCore
import MediaPlayer
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class PlayerModel: ObservableObject {
    static let shared = PlayerModel()

    enum Pane: String, CaseIterable, Identifiable {
        case queue = "Queue", library = "Library", playlists = "Playlists", drive = "Google Drive"
        var id: String { rawValue }
    }

    enum RepeatMode: String, CaseIterable, Identifiable {
        case off = "Off", all = "All", one = "One"
        var id: String { rawValue }
    }

    enum ReplayGainMode: String, CaseIterable, Identifiable {
        case off = "Off", track = "Track", album = "Album"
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
    /// True while PurePlay has the output device to itself (exclusive mode).
    @Published private(set) var isExclusive = false
    /// The device's physical format while exclusive, e.g. "24-bit integer".
    @Published private(set) var outputFormat: String?
    @Published var errorMessage: String?
    @Published var isDropTargeted = false
    @Published var pane: Pane = .queue
    /// A track waiting for its download (Drive) or loudness measurement before it can start.
    @Published private(set) var pendingID: Track.ID?
    @Published private(set) var isMeasuringLoudness = false
    /// ReplayGain applied to the playing track, in dB.
    @Published private(set) var appliedGain: Float = 0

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

    /// Hog mode with an integer output format; see `PlaybackEngine.exclusiveMode`.
    @Published var exclusiveMode: Bool {
        didSet {
            engine.exclusiveMode = exclusiveMode
            UserDefaults.standard.set(exclusiveMode, forKey: "exclusiveMode")
            refreshOutputInfo()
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

    @Published var replayGainMode: ReplayGainMode {
        didSet {
            UserDefaults.standard.set(replayGainMode.rawValue, forKey: "replayGainMode")
            replayGainSettingsChanged()
        }
    }
    /// Extra gain added on top of ReplayGain, in dB.
    @Published var replayGainPreamp: Double {
        didSet {
            UserDefaults.standard.set(replayGainPreamp, forKey: "replayGainPreamp")
            replayGainSettingsChanged()
        }
    }
    /// Lowers the gain if it would push the track's peak past full scale.
    @Published var preventClipping: Bool {
        didSet {
            UserDefaults.standard.set(preventClipping, forKey: "replayGainPreventClipping")
            replayGainSettingsChanged()
        }
    }
    /// Measures the loudness of files that have no ReplayGain tags.
    @Published var analyzeLoudness: Bool {
        didSet {
            UserDefaults.standard.set(analyzeLoudness, forKey: "replayGainAnalyze")
            replayGainSettingsChanged()
        }
    }

    let drive = DriveModel()
    let library = LibraryModel()
    private(set) lazy var playlists = PlaylistsModel(library: library, drive: drive)
    let discord = DiscordPresence()
    private(set) lazy var soundCloud = SoundCloudModel(library: library)
    private let engine = PlaybackEngine()
    private var timer: Timer?
    /// Loudness measurements for files in the queue, by file URL.
    private var loudness: [URL: LoudnessAnalysis] = [:]
    private var measureTask: Task<Void, Never>?
    /// The current track started before its loudness was known; apply it when it is.
    private var gainIsProvisional = false

    private init() {
        let defaults = UserDefaults.standard
        volume = defaults.object(forKey: "volume") as? Double ?? 1.0
        matchSampleRate = defaults.object(forKey: "matchSampleRate") as? Bool ?? true
        repeatMode = RepeatMode(rawValue: defaults.string(forKey: "repeatMode") ?? "") ?? .off
        gapless = defaults.object(forKey: "gapless") as? Bool ?? true
        exclusiveMode = defaults.bool(forKey: "exclusiveMode")
        replayGainMode = ReplayGainMode(rawValue: defaults.string(forKey: "replayGainMode") ?? "") ?? .off
        replayGainPreamp = defaults.object(forKey: "replayGainPreamp") as? Double ?? 0
        preventClipping = defaults.object(forKey: "replayGainPreventClipping") as? Bool ?? true
        analyzeLoudness = defaults.object(forKey: "replayGainAnalyze") as? Bool ?? true

        engine.volume = Float(volume)
        engine.matchSampleRate = matchSampleRate
        engine.gapless = gapless
        engine.exclusiveMode = exclusiveMode
        engine.onFinished = { [weak self] in self?.trackFinished() }
        engine.onAdvance = { [weak self] track in self?.didAdvance(to: track) }
        engine.gainProvider = { [weak self] track in self?.replayGain(for: track) ?? 0 }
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
            startWhenMeasured(track)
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
            startWhenMeasured(track)
        }
    }

    /// Starts a track, first measuring its loudness if ReplayGain needs it (a fraction of a
    /// second per file; measurements are remembered).
    private func startWhenMeasured(_ track: Track) {
        guard needsMeasurement(track), !hasMeasurement(for: track) else {
            start(track)
            return
        }
        let id = track.id
        if currentID != id {
            engine.stop()
            isPlaying = false
            setCurrent(track)
            updateNowPlaying()
        }
        pendingID = id
        isMeasuringLoudness = true
        Task {
            // Don't hold playback up for long if a file is slow to decode.
            let measured = Task { await measure(albumOf: track, priority: .userInitiated) }
            let timeout = Task { try? await Task.sleep(for: .seconds(5)) }
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await measured.value }
                group.addTask { await timeout.value }
                await group.next()
                group.cancelAll()
            }
            timeout.cancel()
            isMeasuringLoudness = false
            guard pendingID == id else { return }
            pendingID = nil
            start(track)
        }
    }

    private func start(_ track: Track) {
        do {
            gainIsProvisional = needsMeasurement(track) && !hasMeasurement(for: track)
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
        measureQueueInBackground()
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
        play(tracks: album.isEmpty ? [track] : album, startingAt: track)
    }

    /// Replaces the queue with `tracks` and plays from `start`.
    func play(tracks: [Track], startingAt start: Track) {
        guard !tracks.isEmpty else { return }
        let startIndex = tracks.firstIndex { $0.id == start.id } ?? 0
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

    /// Gives an exclusively held output device back (on quit).
    func releaseOutput() {
        engine.releaseDevice()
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

    // MARK: - ReplayGain

    /// The gain for a track under the current settings: tags first, then measured loudness.
    func replayGain(for track: Track) -> Float {
        guard replayGainMode != .off else { return 0 }
        var gain: Double?
        var peak: Double?
        let tags = track.replayGain
        if replayGainMode == .album {
            if let albumGain = tags?.albumGain {
                gain = albumGain
                peak = tags?.albumPeak ?? tags?.trackPeak
            } else if analyzeLoudness, let album = albumMeasurement(for: track) {
                gain = album.gain
                peak = album.peak
            }
        }
        if gain == nil {
            if let trackGain = tags?.trackGain {
                gain = trackGain
                peak = tags?.trackPeak
            } else if analyzeLoudness, let measured = loudness[track.url], let measuredGain = measured.gain {
                gain = measuredGain
                peak = measured.peak
            }
        }
        guard var value = gain else { return 0 }
        value += replayGainPreamp
        if preventClipping, let peak, peak > 0 {
            value = min(value, -20 * log10(peak))
        }
        return Float((value * 100).rounded() / 100)
    }

    private func needsMeasurement(_ track: Track) -> Bool {
        guard replayGainMode != .off, analyzeLoudness else { return false }
        let tags = track.replayGain
        return replayGainMode == .album ? tags?.albumGain == nil && tags?.trackGain == nil : tags?.trackGain == nil
    }

    private func hasMeasurement(for track: Track) -> Bool {
        if replayGainMode == .album, let key = albumKey(track) {
            return albumSiblings(key).allSatisfy { loudness[$0] != nil || !FileManager.default.fileExists(atPath: $0.path) }
        }
        return loudness[track.url] != nil
    }

    private func albumKey(_ track: Track) -> String? {
        track.album.isEmpty ? nil : "\(track.albumArtist ?? track.artist)|\(track.album)"
    }

    /// Files in the queue from the same album (each once).
    private func albumSiblings(_ key: String) -> [URL] {
        var seen = Set<URL>()
        return queue.filter { albumKey($0) == key }.map(\.url).filter { seen.insert($0).inserted }
    }

    private func albumMeasurement(for track: Track) -> (gain: Double, peak: Double)? {
        let files = albumKey(track).map(albumSiblings) ?? [track.url]
        let measured = files.compactMap { loudness[$0] }
        guard !measured.isEmpty, let lufs = LoudnessAnalysis.integratedLoudness(of: measured) else { return nil }
        return (LoudnessAnalysis.referenceLoudness - lufs, measured.map(\.peak).max() ?? 1)
    }

    /// Measures a track, plus the rest of its album in the queue when album gain is on.
    private func measure(albumOf track: Track, priority: TaskPriority) async {
        var files = [track.url]
        if replayGainMode == .album, let key = albumKey(track) { files = albumSiblings(key) }
        let missing = files.filter { loudness[$0] == nil && FileManager.default.fileExists(atPath: $0.path) }
        await withTaskGroup(of: (URL, LoudnessAnalysis?).self) { group in
            for url in missing {
                group.addTask { (url, await LoudnessStore.shared.analysis(for: url, priority: priority)) }
            }
            for await (url, analysis) in group {
                if let analysis { loudness[url] = analysis }
            }
        }
    }

    /// Measures everything in the queue that isn't measured yet, one file at a time, so the
    /// next track's gain is ready before it plays.
    private func measureQueueInBackground() {
        guard replayGainMode != .off, analyzeLoudness, measureTask == nil else { return }
        measureTask = Task {
            defer { measureTask = nil }
            var index = 0
            while index < queue.count {
                let track = queue[index]
                index += 1
                guard track.replayGain?.trackGain == nil || replayGainMode == .album,
                      loudness[track.url] == nil,
                      FileManager.default.fileExists(atPath: track.url.path),
                      let analysis = await LoudnessStore.shared.analysis(for: track.url)
                else { continue }
                loudness[track.url] = analysis
                if gainIsProvisional, track.url == currentTrack?.url {
                    gainIsProvisional = false
                    refreshGain()
                }
                if Task.isCancelled { return }
            }
        }
    }

    private func replayGainSettingsChanged() {
        refreshGain()
        measureQueueInBackground()
    }

    private func refreshGain() {
        engine.refreshGain()
        appliedGain = engine.appliedGain
    }

    private func setCurrent(_ track: Track) {
        currentID = track.id
        currentArtwork = track.artwork.flatMap(NSImage.init(data:))
        currentTime = 0
        if currentArtwork == nil, !track.isRemote { loadArtwork(for: track) }
    }

    /// Library tracks don't carry their artwork: use the album's cover thumbnail, or read
    /// the picture from the file.
    private func loadArtwork(for track: Track) {
        let cover = LocalLibrary.artworkURL(forAlbum: LocalLibrary.albumKey(for: track))
        if let image = NSImage(contentsOf: cover) {
            currentArtwork = image
            return
        }
        let id = track.id
        Task {
            guard let full = await TrackLoader.load(url: track.url), let data = full.artwork,
                  currentID == id
            else { return }
            currentArtwork = NSImage(data: data)
            updateNowPlaying()
        }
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
            // Nothing left to play: let other apps use the device again.
            engine.releaseDevice()
            refreshOutputInfo()
            updateNowPlaying()
        }
    }

    private func tick() {
        guard !isScrubbing, currentID != nil, pendingID == nil else { return }
        currentTime = engine.currentTime
        // Keep the device/rate label honest if something else changes the hardware rate.
        if engine.outputSampleRate != outputSampleRate || engine.isExclusive != isExclusive { refreshOutputInfo() }
    }

    private func refreshOutputInfo() {
        outputDeviceName = OutputDevice.systemDefault()?.name ?? ""
        outputSampleRate = engine.outputSampleRate > 0
            ? engine.outputSampleRate
            : OutputDevice.systemDefault()?.nominalSampleRate ?? 0
        isExclusive = engine.isExclusive
        outputFormat = engine.exclusiveFormat?.sampleDescription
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
        appliedGain = currentID == nil ? 0 : engine.appliedGain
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
