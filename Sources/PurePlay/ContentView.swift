import AppKit
import PurePlayCore
import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var model: PlayerModel
    @EnvironmentObject private var playlists: PlaylistsModel
    @EnvironmentObject private var soundCloud: SoundCloudModel

    var body: some View {
        VStack(spacing: 0) {
            NowPlayingView()
                .padding(20)
            Divider()
            Group {
                switch model.pane {
                case .queue: QueueView()
                case .library: LibraryView()
                case .playlists: PlaylistsView()
                case .drive: DriveLibraryView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .dropDestination(for: URL.self) { urls, _ in
            model.pane = .queue
            model.add(urls: urls)
            return true
        } isTargeted: { model.isDropTargeted = $0 }
        .overlay {
            if model.isDropTargeted {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.accentColor, lineWidth: 3)
                    .padding(4)
                    .allowsHitTesting(false)
            }
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("View", selection: $model.pane) {
                    ForEach(PlayerModel.Pane.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .fixedSize()
            }
            ToolbarItemGroup {
                if model.isLoading { ProgressView().controlSize(.small) }
                Button { model.presentOpenPanel() } label: {
                    Label("Add Music", systemImage: "plus")
                }
                .help("Add files or folders (⌘O)")
                Toggle(isOn: $model.matchSampleRate) {
                    Label("Match Sample Rate", systemImage: "waveform.badge.checkmark")
                }
                .help("Switch the output device to each file's native sample rate (no resampling)")
            }
        }
        .sheet(isPresented: $soundCloud.isSheetPresented) {
            SoundCloudDownloadSheet()
                .environmentObject(soundCloud)
        }
        .alert(playlists.namingTitle, isPresented: $playlists.isNaming) {
            TextField("Name", text: $playlists.draftName)
            Button(playlists.namingButton) { playlists.finishNaming() }
                .keyboardShortcut(.defaultAction)
            Button("Cancel", role: .cancel) {}
        }
        .alert("Playback problem", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }
}

// MARK: - Now playing

struct NowPlayingView: View {
    @EnvironmentObject private var model: PlayerModel

    var body: some View {
        HStack(alignment: .center, spacing: 20) {
            ArtworkView(image: model.currentArtwork)
                .frame(width: 150, height: 150)

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(model.currentTrack?.title ?? "Not Playing")
                        .font(.title2.weight(.semibold))
                        .lineLimit(1)
                    if let track = model.currentTrack {
                        HeartButton(tracks: [track], size: 16)
                    }
                }
                Text(subtitle)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                HStack(spacing: 8) {
                    if let track = model.currentTrack {
                        FormatBadge(track: track)
                    }
                    if model.isMeasuringLoudness {
                        Label("Measuring loudness…", systemImage: "dial.medium")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if model.pendingID != nil {
                        DownloadStatus()
                    } else {
                        OutputLabel()
                        GainLabel()
                    }
                }

                Spacer(minLength: 4)
                SeekBar()
                HStack {
                    TransportControls()
                    Spacer()
                    VolumeControl()
                }
            }
        }
        .frame(height: 150)
    }

    private var subtitle: String {
        guard let track = model.currentTrack else { return "Drop FLAC, ALAC, WAV or AIFF files to start" }
        return [track.artist, track.album].filter { !$0.isEmpty }.joined(separator: " — ")
    }
}

struct DownloadStatus: View {
    @EnvironmentObject private var model: PlayerModel
    @EnvironmentObject private var drive: DriveModel

    var body: some View {
        let fraction = model.currentTrack?.driveFileID.flatMap { drive.downloadProgress[$0] } ?? 0
        HStack(spacing: 6) {
            Image(systemName: "icloud.and.arrow.down")
            Text("Downloading from Google Drive…")
            ProgressView(value: fraction).frame(width: 80)
            Text("\(Int(fraction * 100))%").monospacedDigit()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

struct ArtworkView: View {
    let image: NSImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8).fill(.quaternary)
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: 48))
                    .foregroundStyle(.tertiary)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
    }
}

struct FormatBadge: View {
    let track: Track

    var body: some View {
        HStack(spacing: 4) {
            if track.isLossless { Image(systemName: "waveform") }
            Text(track.formatDescription)
        }
        .font(.caption.weight(.medium))
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
            Capsule().fill(track.isLossless ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.15))
        )
        .foregroundStyle(track.isLossless ? Color.accentColor : Color.secondary)
    }
}

struct OutputLabel: View {
    @EnvironmentObject private var model: PlayerModel

    var body: some View {
        if model.currentTrack != nil, model.outputSampleRate > 0 {
            let rate = "\(Track.kHz(model.outputSampleRate)) kHz"
            Group {
                if model.isResampling {
                    Label("\(model.outputDeviceName) @ \(rate) — resampled", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                        .help("Core Audio is converting the sample rate. Turn on Match Sample Rate, or the device doesn't support this rate.")
                } else if model.isExclusive {
                    Label(
                        ["\(model.outputDeviceName) @ \(rate)", model.outputFormat, "exclusive"]
                            .compactMap { $0 }.joined(separator: " · "),
                        systemImage: "lock.fill"
                    )
                    .foregroundStyle(.secondary)
                    .help("PurePlay has this device to itself, at the file's native sample rate and an integer sample format")
                } else {
                    Label("\(model.outputDeviceName) @ \(rate)", systemImage: "hifispeaker")
                        .foregroundStyle(.secondary)
                        .help("Output device is running at the file's native sample rate")
                }
            }
            .font(.caption)
            .lineLimit(1)
        }
    }
}

struct GainLabel: View {
    @EnvironmentObject private var model: PlayerModel

    var body: some View {
        if model.currentTrack != nil, model.appliedGain != 0 {
            Label(String(format: "%+.1f dB", model.appliedGain), systemImage: "dial.medium")
                .font(.caption)
                .foregroundStyle(.secondary)
                .help("ReplayGain (\(model.replayGainMode.rawValue.lowercased())) is changing the volume of this track. Turn it off in Settings or the Playback menu for unaltered samples.")
        }
    }
}

struct SeekBar: View {
    @EnvironmentObject private var model: PlayerModel

    var body: some View {
        HStack(spacing: 8) {
            Text(formatTime(model.currentTime))
                .frame(width: 48, alignment: .trailing)
            Slider(
                value: $model.currentTime,
                in: 0...max(model.duration, 0.1),
                onEditingChanged: { editing in
                    model.isScrubbing = editing
                    if !editing { model.seek(to: model.currentTime) }
                }
            )
            .controlSize(.small)
            .disabled(model.currentTrack == nil)
            Text("-" + formatTime(max(0, model.duration - model.currentTime)))
                .frame(width: 48, alignment: .leading)
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
    }
}

struct TransportControls: View {
    @EnvironmentObject private var model: PlayerModel

    var body: some View {
        HStack(spacing: 18) {
            Button { model.previous() } label: { Image(systemName: "backward.fill") }
            Button { model.togglePlayPause() } label: {
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 22))
                    .frame(width: 28)
            }
            Button { model.next() } label: { Image(systemName: "forward.fill") }
            Button { cycleRepeat() } label: {
                Image(systemName: model.repeatMode == .one ? "repeat.1" : "repeat")
                    .foregroundStyle(model.repeatMode == .off ? Color.secondary : Color.accentColor)
            }
            .help("Repeat: \(model.repeatMode.rawValue)")
        }
        .buttonStyle(.plain)
        .font(.system(size: 15))
        .disabled(model.queue.isEmpty)
    }

    private func cycleRepeat() {
        let all = PlayerModel.RepeatMode.allCases
        model.repeatMode = all[(all.firstIndex(of: model.repeatMode)! + 1) % all.count]
    }
}

struct VolumeControl: View {
    @EnvironmentObject private var model: PlayerModel

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "speaker.fill").foregroundStyle(.secondary)
            Slider(value: $model.volume, in: 0...1)
                .controlSize(.small)
                .frame(width: 110)
            Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary)
        }
        .help("App volume. Leave at maximum and use the system/DAC volume for unaltered samples.")
    }
}

// MARK: - Queue

struct QueueView: View {
    @EnvironmentObject private var model: PlayerModel

    var body: some View {
        Table(model.queue, selection: $model.selection) {
            TableColumn("") { track in
                if track.id == model.currentID {
                    Image(systemName: model.isPlaying ? "speaker.wave.2.fill" : "speaker.fill")
                        .foregroundStyle(Color.accentColor)
                } else if track.isRemote {
                    CloudStatusIcon(track: track)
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
            Button("Play") { if let id = ids.first { model.play(id) } }
            Divider()
            PlaylistMenuItems(tracks: model.queue.filter { ids.contains($0.id) })
            Button("Show in Finder") {
                let urls = model.queue.filter { ids.contains($0.id) && !$0.isRemote }.map(\.url)
                NSWorkspace.shared.activateFileViewerSelecting(urls)
            }
            .disabled(!model.queue.contains { ids.contains($0.id) && !$0.isRemote })
            Divider()
            Button("Remove from Queue") { model.remove(ids) }
        } primaryAction: { ids in
            if let id = ids.first { model.play(id) }
        }
        .onDeleteCommand { model.remove(model.selection) }
        .overlay {
            if model.queue.isEmpty {
                ContentUnavailableView {
                    Label("Drop Music Here", systemImage: "music.note.list")
                } description: {
                    Text("FLAC, ALAC, WAV and AIFF files or whole folders.\nOr press ⌘O to choose.")
                }
            }
        }
    }
}

func formatTime(_ seconds: TimeInterval) -> String {
    guard seconds.isFinite else { return "0:00" }
    let total = Int(seconds.rounded(.down))
    let (h, m, s) = (total / 3600, (total % 3600) / 60, total % 60)
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
}
