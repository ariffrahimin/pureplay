import Foundation
import PurePlayCore

/// Shows the playing track on the user's Discord profile ("Listening to PurePlay"),
/// using Discord Rich Presence through the local Discord app.
@MainActor
final class DiscordPresence: ObservableObject {
    enum Status: Equatable {
        case off
        case needsApplicationID
        case connecting
        case connected(user: String)
        case failed(String)

        var description: String {
            switch self {
            case .off: "Off"
            case .needsApplicationID: "Add your Discord Application ID to turn this on."
            case .connecting: "Connecting…"
            case .connected(let user): user.isEmpty ? "Connected to Discord" : "Connected as \(user)"
            case .failed(let message): message
            }
        }
    }

    @Published var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: "discordEnabled")
            settingsChanged()
        }
    }
    @Published var applicationID: String {
        didSet {
            let trimmed = applicationID.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed != applicationID { applicationID = trimmed; return }
            UserDefaults.standard.set(applicationID, forKey: "discordApplicationID")
            settingsChanged()
        }
    }
    @Published var lookUpCovers: Bool {
        didSet {
            UserDefaults.standard.set(lookUpCovers, forKey: "discordLookUpCovers")
            settingsChanged()
        }
    }
    @Published private(set) var status: Status = .off

    /// Name of the image uploaded under Rich Presence → Art Assets in the Discord application.
    static let logoAsset = "pureplay"
    /// Discord allows about 5 activity updates per 20 seconds.
    private static let minimumSpacing: TimeInterval = 4
    private static let retryDelay: TimeInterval = 20

    private let rpc = DiscordRPC()
    /// What should be on Discord now; nil clears it.
    private var desired: DiscordActivity?
    private var desiredTrackKey: String?
    /// What Discord was last told: `.some(nil)` means cleared, nil means unknown.
    private var sent: DiscordActivity??
    private var lastSendTime = Date.distantPast
    private var sendTask: Task<Void, Never>?
    private var retryTimer: Timer?
    private var coverURLs: [String: URL] = [:]
    private var lastInput: (track: Track?, isPlaying: Bool, elapsed: TimeInterval) = (nil, false, 0)

    private var isActive: Bool { isEnabled && isValidApplicationID }
    private var isValidApplicationID: Bool {
        applicationID.count >= 15 && applicationID.allSatisfy(\.isNumber)
    }

    init() {
        let defaults = UserDefaults.standard
        isEnabled = defaults.bool(forKey: "discordEnabled")
        applicationID = defaults.string(forKey: "discordApplicationID") ?? ""
        lookUpCovers = defaults.object(forKey: "discordLookUpCovers") as? Bool ?? true
        refreshStatus()
        // Connect at launch so Settings can show the status before anything plays.
        if isActive { scheduleSend() }
    }

    /// Called whenever playback changes (track, play/pause, seek, stop).
    func update(track: Track?, isPlaying: Bool, elapsed: TimeInterval) {
        lastInput = (track, isPlaying, elapsed)
        guard isActive else { return }

        // Like Spotify, only show the activity while music is actually playing.
        guard let track, isPlaying else {
            setDesired(nil, trackKey: nil)
            return
        }
        let key = Self.trackKey(track)
        let start = Date().addingTimeInterval(-elapsed)
        var activity = DiscordActivity(
            details: track.title,
            state: track.artist.isEmpty ? nil : track.artist,
            largeImage: Self.logoAsset,
            largeText: track.album.isEmpty ? "PurePlay" : track.album,
            start: start,
            end: track.duration > 0 ? start.addingTimeInterval(track.duration) : nil
        )
        if let cover = coverURLs[key] {
            activity.largeImage = cover.absoluteString
            activity.smallImage = Self.logoAsset
            activity.smallText = Self.formatText(track)
        } else {
            activity.largeText = [track.album, Self.formatText(track)].filter { !$0.isEmpty }.joined(separator: " · ")
            if lookUpCovers { findCover(for: track, key: key) }
        }
        setDesired(activity, trackKey: key)
    }

    // MARK: - Private

    private func settingsChanged() {
        refreshStatus()
        sent = nil
        if isActive {
            update(track: lastInput.track, isPlaying: lastInput.isPlaying, elapsed: currentElapsed())
        } else {
            // A running send loop sees `isActive` turn false and stops by itself.
            retryTimer?.invalidate()
            desired = nil
            Task { await rpc.disconnect() }
        }
    }

    /// Elapsed time of the last input, moved forward if it's still playing.
    private func currentElapsed() -> TimeInterval {
        guard let start = desired?.start else { return lastInput.elapsed }
        return Date().timeIntervalSince(start)
    }

    private func refreshStatus() {
        if !isEnabled {
            status = .off
        } else if !isValidApplicationID {
            status = .needsApplicationID
        } else if case .off = status {
            status = .connecting
        } else if case .needsApplicationID = status {
            status = .connecting
        }
    }

    private func setDesired(_ activity: DiscordActivity?, trackKey: String?) {
        desired = activity
        desiredTrackKey = trackKey
        if case .some(let current) = sent {
            switch (current, activity) {
            case (nil, nil): return
            case let (a?, b?) where a.isClose(to: b): return
            default: break
            }
        }
        scheduleSend()
    }

    private func scheduleSend() {
        guard sendTask == nil else { return } // the running loop picks up the latest `desired`
        sendTask = Task { [weak self] in
            await self?.sendLoop()
        }
    }

    private func sendLoop() async {
        defer { sendTask = nil }
        // Let quick changes (skipping through tracks, seeking) settle first.
        try? await Task.sleep(for: .milliseconds(600))
        while isActive {
            let wait = Self.minimumSpacing - Date().timeIntervalSince(lastSendTime)
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            guard isActive else { return }

            let activity = desired
            if case .some(let current) = sent {
                switch (current, activity) {
                case (nil, nil): return
                case let (a?, b?) where a.isClose(to: b): return
                default: break
                }
            }
            lastSendTime = Date()
            do {
                let user = try await rpc.setActivity(activity, clientID: applicationID)
                sent = .some(activity)
                retryTimer?.invalidate()
                if isActive { status = .connected(user: user) }
            } catch {
                sent = nil
                if isActive { status = .failed(error.localizedDescription) }
                // Discord may not be running yet; try again later unless the ID is wrong.
                if (error as? DiscordRPCError) != .invalidApplicationID { scheduleRetry() }
                return
            }
        }
    }

    private func scheduleRetry() {
        retryTimer?.invalidate()
        retryTimer = Timer.scheduledTimer(withTimeInterval: Self.retryDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isActive else { return }
                self.update(track: self.lastInput.track, isPlaying: self.lastInput.isPlaying, elapsed: self.currentElapsed())
                self.scheduleSend()
            }
        }
    }

    private func findCover(for track: Track, key: String) {
        let artist = track.albumArtist ?? track.artist
        let album = track.album
        Task {
            guard let url = await CoverArtLookup.shared.coverURL(artist: artist, album: album) else { return }
            coverURLs[key] = url
            // Still the same track? Re-send with the cover.
            if desiredTrackKey == key {
                update(track: lastInput.track, isPlaying: lastInput.isPlaying, elapsed: currentElapsed())
            }
        }
    }

    private static func trackKey(_ track: Track) -> String {
        "\(track.albumArtist ?? track.artist)|\(track.album)"
    }

    /// e.g. "FLAC · 24-bit · 96 kHz".
    private static func formatText(_ track: Track) -> String {
        var parts = [track.codec]
        if let bits = track.bitDepth, bits > 0 { parts.append("\(bits)-bit") }
        if track.sampleRate > 0 {
            let khz = track.sampleRate / 1000
            parts.append(khz.rounded() == khz ? "\(Int(khz)) kHz" : String(format: "%.1f kHz", khz))
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
