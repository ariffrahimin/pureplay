import PurePlayCore
import SwiftUI

// MARK: - Library

struct DriveLibraryView: View {
    @EnvironmentObject private var drive: DriveModel

    var body: some View {
        if !drive.isConfigured {
            ContentUnavailableView {
                Label("Set Up Google Drive", systemImage: "externaldrive.badge.icloud")
            } description: {
                Text("PurePlay needs your own Google OAuth client to read your Drive.\nAdd its client ID and secret in Settings — the setup guide is in docs/GOOGLE_DRIVE_SETUP.md.")
            } actions: {
                SettingsLink { Text("Open Settings…") }
            }
        } else if !drive.isSignedIn {
            DriveSignInView()
        } else {
            VStack(spacing: 0) {
                DriveLibraryHeader()
                Divider()
                DriveLibraryTable()
            }
        }
    }
}

struct DriveSignInView: View {
    @EnvironmentObject private var drive: DriveModel

    var body: some View {
        ContentUnavailableView {
            Label("Connect Google Drive", systemImage: "externaldrive.badge.icloud")
        } description: {
            Text("Play FLAC and other music stored in your Google Drive.\nPurePlay asks for read-only access and never changes your files.")
        } actions: {
            VStack(spacing: 10) {
                if drive.isSigningIn {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Finish signing in in your browser…")
                        Button("Cancel") { drive.cancelSignIn() }
                    }
                } else {
                    Button("Sign in with Google") { drive.signIn() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                }
                if let error = drive.errorMessage {
                    Text(error).foregroundStyle(.red).font(.callout).multilineTextAlignment(.center)
                }
            }
        }
    }
}

struct DriveLibraryHeader: View {
    @EnvironmentObject private var drive: DriveModel

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search title, artist or album", text: $drive.searchText)
                    .textFieldStyle(.plain)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary))
            .frame(maxWidth: 320)

            Spacer()

            if let error = drive.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .lineLimit(1)
                    .help(error)
            } else if drive.isSyncing {
                ProgressView().controlSize(.small)
                Text(drive.syncTotal > 0
                     ? "Reading tags \(drive.syncDone) of \(drive.syncTotal)…"
                     : "Checking Google Drive…")
                    .foregroundStyle(.secondary)
            } else {
                Text(statusText).foregroundStyle(.secondary)
            }

            Button { drive.sync() } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.borderless)
                .disabled(drive.isSyncing)
                .help("Check Google Drive for new and changed music")
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var statusText: String {
        let count = "\(drive.library.count) track\(drive.library.count == 1 ? "" : "s")"
        guard let date = drive.lastSynced else { return count }
        let relative = RelativeDateTimeFormatter().localizedString(for: date, relativeTo: Date())
        return "\(count) · updated \(relative)"
    }
}

struct DriveLibraryTable: View {
    @EnvironmentObject private var model: PlayerModel
    @EnvironmentObject private var drive: DriveModel

    var body: some View {
        Table(drive.filteredLibrary, selection: $drive.selection) {
            TableColumn("") { track in CloudStatusIcon(track: track) }
                .width(18)
            TableColumn("") { track in HeartButton(tracks: [track]) }
                .width(20)
            TableColumn("#") { track in
                Text(track.trackNumber.map(String.init) ?? "").foregroundStyle(.secondary)
            }
            .width(28)
            TableColumn("Title", value: \.title)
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
        }
        .contextMenu(forSelectionType: Track.ID.self) { ids in
            let tracks = drive.library.filter { ids.contains($0.id) }
            Button("Play") { if let first = tracks.first { model.playFromLibrary(first) } }
            Button("Play Next") { model.playNext(tracks) }
            Button("Add to Queue") { model.enqueue(tracks) }
            Divider()
            PlaylistMenuItems(tracks: tracks)
            Divider()
            Button("Download for Offline") { tracks.forEach(drive.prefetch) }
            Button("Open in Google Drive") { tracks.first.map(drive.openInDrive) }
        } primaryAction: { ids in
            if let track = drive.library.first(where: { ids.contains($0.id) }) {
                model.playFromLibrary(track)
            }
        }
        .overlay {
            if drive.library.isEmpty && !drive.isSyncing {
                ContentUnavailableView {
                    Label("No Music Found", systemImage: "music.note")
                } description: {
                    Text("PurePlay looks for FLAC, ALAC, WAV, AIFF, MP3 and AAC files anywhere in your Drive.")
                }
            } else if !drive.library.isEmpty && drive.filteredLibrary.isEmpty {
                ContentUnavailableView.search(text: drive.searchText)
            }
        }
    }
}

/// Cloud (not downloaded), progress ring (downloading) or checkmark (available offline).
struct CloudStatusIcon: View {
    @EnvironmentObject private var drive: DriveModel
    let track: Track

    var body: some View {
        if let id = track.driveFileID, let fraction = drive.downloadProgress[id] {
            ProgressView(value: fraction)
                .progressViewStyle(.circular)
                .controlSize(.mini)
                .help("Downloading \(Int(fraction * 100))%")
        } else if drive.isCached(track) {
            Image(systemName: "checkmark.icloud")
                .foregroundStyle(.secondary)
                .help("Downloaded — plays instantly")
        } else {
            Image(systemName: "icloud")
                .foregroundStyle(.tertiary)
                .help("In Google Drive — downloads when played")
        }
    }
}

// MARK: - Settings

struct SettingsView: View {
    @EnvironmentObject private var drive: DriveModel

    var body: some View {
        Form {
            LibrarySettingsSection()

            PlaybackSettingsSection()

            UpdatesSettingsSection()

            Section {
                TextField("Client ID", text: $drive.clientID, prompt: Text("1234…apps.googleusercontent.com"))
                SecureField("Client secret", text: $drive.clientSecret, prompt: Text("GOCSPX-…"))
                LabeledContent("Account") {
                    if drive.isSignedIn {
                        HStack {
                            Text(drive.account ?? "Signed in").foregroundStyle(.secondary)
                            Button("Sign Out") { drive.signOut() }
                        }
                    } else if drive.isSigningIn {
                        HStack {
                            ProgressView().controlSize(.small)
                            Button("Cancel") { drive.cancelSignIn() }
                        }
                    } else {
                        Button("Sign in with Google") { drive.signIn() }
                            .disabled(!drive.isConfigured)
                    }
                }
                if let error = drive.errorMessage {
                    Text(error).foregroundStyle(.red).font(.caption)
                }
            } header: {
                Text("Google Drive")
            } footer: {
                Text("Use a “Desktop app” OAuth client from your own Google Cloud project. Step-by-step guide: docs/GOOGLE_DRIVE_SETUP.md in the PurePlay repo.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            SoundCloudSettingsSection()

            DiscordSettingsSection()

            Section("Offline Cache") {
                Picker("Keep up to", selection: $drive.cacheLimitGB) {
                    ForEach(DriveModel.cacheLimitChoices, id: \.self) { Text("\($0) GB").tag($0) }
                }
                LabeledContent("In use") {
                    HStack {
                        Text(ByteCountFormatter.string(fromByteCount: drive.cacheSize, countStyle: .file))
                            .foregroundStyle(.secondary)
                        Button("Clear Cache") { drive.clearCache() }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .onAppear { drive.refreshCacheState() }
    }
}

struct DiscordSettingsSection: View {
    @EnvironmentObject private var discord: DiscordPresence

    var body: some View {
        Section {
            Toggle("Show what’s playing on Discord", isOn: $discord.isEnabled)
            TextField("Application ID", text: $discord.applicationID, prompt: Text("123456789012345678"))
            Toggle("Look up album covers online", isOn: $discord.lookUpCovers)
            LabeledContent("Status") {
                Text(discord.status.description)
                    .foregroundStyle(statusColor)
                    .multilineTextAlignment(.trailing)
            }
        } header: {
            Text("Discord")
        } footer: {
            Text("Shows “Listening to” with the song, artist and a progress bar on your Discord profile while music plays. Needs the Discord app running and your own free Discord application. Setup guide: docs/DISCORD_SETUP.md in the PurePlay repo. Cover lookup sends the artist and album name to Apple’s iTunes Search.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var statusColor: Color {
        switch discord.status {
        case .connected: .green
        case .failed: .red
        default: .secondary
        }
    }
}

struct LibrarySettingsSection: View {
    @EnvironmentObject private var library: LibraryModel

    var body: some View {
        Section {
            ForEach(library.folders, id: \.self) { folder in
                HStack {
                    Image(systemName: "folder").foregroundStyle(.secondary)
                    Text(folder.path)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button { library.removeFolder(folder) } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .help("Remove from the library (the files stay where they are)")
                }
            }
            HStack {
                Button("Add Folder…") { library.addFolder() }
                Spacer()
                Button("Rescan") { library.scan() }
                    .disabled(library.folders.isEmpty || library.isScanning)
            }
        } header: {
            Text("Library")
        } footer: {
            Text("PurePlay watches these folders and updates the library when music is added, changed or removed.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

struct PlaybackSettingsSection: View {
    @EnvironmentObject private var model: PlayerModel

    var body: some View {
        Section {
            Picker("ReplayGain", selection: $model.replayGainMode) {
                Text("Off").tag(PlayerModel.ReplayGainMode.off)
                Text("Track — every song at the same loudness").tag(PlayerModel.ReplayGainMode.track)
                Text("Album — keeps an album's own dynamics").tag(PlayerModel.ReplayGainMode.album)
            }
            if model.replayGainMode != .off {
                LabeledContent("Pre-amp") {
                    HStack {
                        Slider(value: $model.replayGainPreamp, in: -12...12, step: 0.5)
                            .frame(width: 180)
                        Text(String(format: "%+.1f dB", model.replayGainPreamp))
                            .monospacedDigit()
                            .frame(width: 60, alignment: .trailing)
                    }
                }
                Toggle("Prevent clipping", isOn: $model.preventClipping)
                Toggle("Measure files without ReplayGain tags", isOn: $model.analyzeLoudness)
            }
            Toggle(isOn: $model.exclusiveMode) {
                Text("Exclusive mode")
                Text("Takes the output device for PurePlay alone (hog mode) and switches it to an integer format that fits each file, like 24-bit. Other apps — calls, notifications — can't play through it until playback stops or you turn this off.")
            }
        } header: {
            Text("Playback")
        } footer: {
            Text("ReplayGain evens out loudness between songs, using the file's ReplayGain tags or PurePlay's own EBU R128 measurement (ReplayGain 2.0, −18 LUFS). It changes the samples, so playback isn't bit-perfect while it's on.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

struct UpdatesSettingsSection: View {
    @EnvironmentObject private var updater: Updater

    var body: some View {
        if updater.isAvailable {
            Section("Updates") {
                Toggle("Check for updates automatically", isOn: $updater.automaticallyChecks)
                LabeledContent("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?")") {
                    Button("Check Now") { updater.checkForUpdates() }
                        .disabled(!updater.canCheckForUpdates)
                }
            }
        }
    }
}
