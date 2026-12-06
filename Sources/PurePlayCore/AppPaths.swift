import Foundation

/// Where PurePlay keeps its files. The app uses Application Support/PurePlay and
/// Caches/app.pureplay.player; a copy with another bundle id (a test build) gets
/// folders of its own, so it never touches the real app's library or playlists.
public enum AppPaths {
    static let defaultBundleID = "app.pureplay.player"

    static var bundleID: String { Bundle.main.bundleIdentifier ?? defaultBundleID }

    /// Application Support/PurePlay (or PurePlay-<bundle id> for other builds).
    public static var support: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let name = bundleID == defaultBundleID ? "PurePlay" : "PurePlay-\(bundleID)"
        return base.appending(path: name, directoryHint: .isDirectory)
    }

    /// Caches/<bundle id>.
    public static var caches: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return base.appending(path: bundleID, directoryHint: .isDirectory)
    }
}
