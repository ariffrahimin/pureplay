import Foundation

/// A user playlist, or the built-in Liked Music playlist.
public struct Playlist: Identifiable, Codable, Sendable, Hashable {
    /// The Liked Music playlist always has this id.
    public static let likedID = UUID(uuidString: "00000000-0000-0000-0000-0000000011ED")!

    public let id: UUID
    public var name: String
    public var items: [PlaylistItem]
    public var created: Date

    public init(id: UUID = UUID(), name: String, items: [PlaylistItem] = [], created: Date = Date()) {
        self.id = id
        self.name = name
        self.items = items
        self.created = created
    }

    public static func liked() -> Playlist { Playlist(id: likedID, name: "Liked Music") }

    public var isLiked: Bool { id == Self.likedID }

    public var duration: TimeInterval { items.reduce(0) { $0 + $1.track.duration } }

    public func contains(_ track: Track) -> Bool {
        let key = track.songKey
        return items.contains { $0.track.songKey == key }
    }
}

/// One entry in a playlist. Keeps a copy of the track's details so the playlist still
/// reads right when the file is missing or the library hasn't loaded yet.
public struct PlaylistItem: Identifiable, Codable, Sendable, Hashable {
    public let id: UUID
    public var track: Track
    public var added: Date

    public init(track: Track, added: Date = Date()) {
        var snapshot = Track(copying: track, id: UUID())
        snapshot.artwork = nil
        self.id = UUID()
        self.track = snapshot
        self.added = added
    }

    public static func == (lhs: PlaylistItem, rhs: PlaylistItem) -> Bool { lhs.id == rhs.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

extension Track {
    /// Identifies the song itself rather than one entry of it in a list: the Drive file,
    /// or the file's path.
    public var songKey: String {
        if let driveFileID { return "drive:" + driveFileID }
        return "file:" + url.standardizedFileURL.path
    }
}

/// Saves playlists to Application Support/PurePlay/playlists.json.
public enum PlaylistStore {
    public static var storeURL: URL {
        AppPaths.support.appending(path: "playlists.json")
    }

    /// The saved playlists, with Liked Music first (created if missing).
    public static func load() -> [Playlist] {
        var playlists: [Playlist] = []
        if let data = try? Data(contentsOf: storeURL),
           let saved = try? JSONDecoder().decode([Playlist].self, from: data) {
            playlists = saved
        }
        if let index = playlists.firstIndex(where: \.isLiked) {
            let liked = playlists.remove(at: index)
            playlists.insert(liked, at: 0)
        } else {
            playlists.insert(.liked(), at: 0)
        }
        return playlists
    }

    public static func save(_ playlists: [Playlist]) {
        try? FileManager.default.createDirectory(at: storeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(playlists) else { return }
        try? data.write(to: storeURL, options: .atomic)
    }
}
