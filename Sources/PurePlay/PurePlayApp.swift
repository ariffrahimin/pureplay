import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when launched as a bare executable (`swift run`) rather than from the .app bundle.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Files opened from Finder ("Open With", or dropped on the Dock icon).
    func application(_ application: NSApplication, open urls: [URL]) {
        Task { @MainActor in PlayerModel.shared.add(urls: urls, playFirst: true) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Gives an exclusively held device back with its original format.
    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { PlayerModel.shared.releaseOutput() }
    }
}

@main
struct PurePlayApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = PlayerModel.shared
    @StateObject private var updater = Updater.shared

    var body: some Scene {
        Window("PurePlay", id: "main") {
            ContentView()
                .environmentObject(model)
                .environmentObject(model.drive)
                .environmentObject(model.library)
                .environmentObject(model.playlists)
                .environmentObject(model.soundCloud)
                .frame(minWidth: 760, minHeight: 480)
        }
        .defaultSize(width: 980, height: 640)
        .commands {
            PlayerCommands(model: model, playlists: model.playlists, soundCloud: model.soundCloud)
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { updater.checkForUpdates() }
                    .disabled(!updater.canCheckForUpdates)
            }
        }

        Settings {
            SettingsView()
                .environmentObject(model)
                .environmentObject(model.drive)
                .environmentObject(model.discord)
                .environmentObject(model.library)
                .environmentObject(model.soundCloud)
                .environmentObject(updater)
        }
    }
}

struct PlayerCommands: Commands {
    @ObservedObject var model: PlayerModel
    @ObservedObject var playlists: PlaylistsModel
    @ObservedObject var soundCloud: SoundCloudModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Add Music…") { model.presentOpenPanel() }
                .keyboardShortcut("o")
            Button("Download from SoundCloud…") { soundCloud.isSheetPresented = true }
                .keyboardShortcut("d", modifiers: [.command, .shift])
        }
        CommandMenu("Playback") {
            Button(model.isPlaying ? "Pause" : "Play") { model.togglePlayPause() }
                .keyboardShortcut(.space, modifiers: [])
            Button("Next Track") { model.next() }
                .keyboardShortcut(.rightArrow)
            Button("Previous Track") { model.previous() }
                .keyboardShortcut(.leftArrow)
            Divider()
            Button(model.currentTrack.map(playlists.isLiked) == true ? "Remove from Liked Music" : "Like Song") {
                if let track = model.currentTrack { playlists.toggleLike([track]) }
            }
            .keyboardShortcut("l")
            .disabled(model.currentTrack == nil)
            Button("New Playlist…") { playlists.beginNewPlaylist() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Divider()
            Picker("Repeat", selection: $model.repeatMode) {
                ForEach(PlayerModel.RepeatMode.allCases) { Text($0.rawValue).tag($0) }
            }
            Picker("ReplayGain", selection: $model.replayGainMode) {
                ForEach(PlayerModel.ReplayGainMode.allCases) { Text($0.rawValue).tag($0) }
            }
            Toggle("Gapless Playback", isOn: $model.gapless)
            Toggle("Match Output Sample Rate", isOn: $model.matchSampleRate)
            Toggle("Exclusive Mode", isOn: $model.exclusiveMode)
            Divider()
            Button("Clear Queue") { model.clear() }
                .keyboardShortcut(.delete, modifiers: [.command, .shift])
        }
    }
}
