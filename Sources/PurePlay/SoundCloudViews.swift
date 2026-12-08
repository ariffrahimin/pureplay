import PurePlayCore
import SwiftUI

// MARK: - Download sheet

struct SoundCloudDownloadSheet: View {
    @EnvironmentObject private var soundCloud: SoundCloudModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Download from SoundCloud").font(.headline)

            if !soundCloud.isConfigured {
                ContentUnavailableView {
                    Label("Set Up SoundCloud", systemImage: "arrow.down.circle")
                } description: {
                    Text("PurePlay needs your own SoundCloud app to download originals.\nAdd its client ID and secret in Settings — the setup guide is in docs/SOUNDCLOUD_SETUP.md.")
                } actions: {
                    SettingsLink { Text("Open Settings…") }
                }
                .frame(maxWidth: .infinity, minHeight: 180)
            } else {
                HStack {
                    TextField("Track or set link", text: $soundCloud.link, prompt: Text("https://soundcloud.com/artist/track"))
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { soundCloud.startDownload() }
                    if soundCloud.isResolving {
                        ProgressView().controlSize(.small)
                    }
                    Button("Download") { soundCloud.startDownload() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(soundCloud.link.trimmingCharacters(in: .whitespaces).isEmpty || soundCloud.isResolving)
                }

                HStack(spacing: 6) {
                    Image(systemName: "folder").foregroundStyle(.secondary)
                    Text(soundCloud.effectiveFolder.map { $0.appending(path: "SoundCloud").path } ?? "No folder chosen yet")
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.secondary)
                    Button("Change…") { soundCloud.chooseDownloadFolder() }
                        .buttonStyle(.link)
                }
                .font(.callout)

                if let error = soundCloud.errorMessage {
                    Text(error).foregroundStyle(.red).font(.callout)
                }

                Text("Only tracks whose uploader enabled downloads have an original file to save. SoundCloud's streams are never lossless, so PurePlay doesn't save them.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                List(soundCloud.jobs) { job in
                    SoundCloudJobRow(job: job)
                }
                .listStyle(.bordered(alternatesRowBackgrounds: true))
                .frame(minHeight: 160)
                .overlay {
                    if soundCloud.jobs.isEmpty {
                        Text("Downloads appear here").foregroundStyle(.tertiary)
                    }
                }
            }

            HStack {
                if soundCloud.isConfigured {
                    Button("Clear Finished") { soundCloud.clearFinished() }
                        .disabled(!soundCloud.hasFinishedJobs)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 560)
        .frame(minHeight: 300)
    }
}

struct SoundCloudJobRow: View {
    let job: SoundCloudModel.Job

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(job.title).lineLimit(1)
                Text(job.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 12)
            status
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder private var status: some View {
        switch job.state {
        case .waiting:
            Text("Waiting").foregroundStyle(.secondary).font(.callout)
        case .downloading(let fraction):
            ProgressView(value: fraction).frame(width: 120)
        case .saved(let saved):
            Label(saved.label, systemImage: saved.isLossless ? "checkmark.circle.fill" : "checkmark.circle")
                .foregroundStyle(saved.isLossless ? Color.primary : Color.secondary)
                .font(.callout)
                .lineLimit(1)
                .help(saved.url.path)
        case .unavailable(let message):
            Text(message).foregroundStyle(.secondary).font(.callout)
                .help(message == "Download limit reached"
                    ? SoundCloudError.downloadLimitReached.localizedDescription
                    : SoundCloudError.downloadsDisabled.localizedDescription)
        case .failed(let message):
            Text(message).foregroundStyle(.red).font(.callout).lineLimit(2)
        }
    }
}

// MARK: - Settings

struct SoundCloudSettingsSection: View {
    @EnvironmentObject private var soundCloud: SoundCloudModel

    var body: some View {
        Section {
            TextField("Client ID", text: $soundCloud.clientID)
            SecureField("Client secret", text: $soundCloud.clientSecret)
            LabeledContent("Download folder") {
                HStack {
                    Text(soundCloud.effectiveFolder?.path ?? "First library folder")
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.secondary)
                    Button("Change…") { soundCloud.chooseDownloadFolder() }
                }
            }
        } header: {
            Text("SoundCloud")
        } footer: {
            Text("Used by File → Download from SoundCloud… to save originals the uploader made downloadable. Register your own app — guide: docs/SOUNDCLOUD_SETUP.md in the PurePlay repo.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
