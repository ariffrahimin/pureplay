import CryptoKit
import Foundation

/// Downloaded Drive files, kept under ~/Library/Caches and trimmed oldest-played first.
public final class AudioCache: Sendable {
    public static let shared = AudioCache()
    public let directory: URL

    private init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        directory = caches.appending(path: "app.pureplay.player/Drive", directoryHint: .isDirectory)
    }

    /// Where a Drive file is (or will be) cached. The name includes the revision,
    /// so an edited file on Drive gets downloaded again.
    public func url(for file: DriveFile) -> URL {
        let revision = String(file.revision.filter { $0.isLetter || $0.isNumber }.prefix(12))
        let ext = file.fileExtension.isEmpty ? "audio" : file.fileExtension
        return directory.appending(path: "\(file.id)-\(revision).\(ext)")
    }

    public func contains(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    /// Marks a file as recently used so it's evicted last.
    public func markUsed(_ url: URL) {
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
    }

    public var fileNames: Set<String> { Set(entries().map(\.url.lastPathComponent)) }
    public var totalSize: Int64 { entries().reduce(0) { $0 + $1.size } }

    /// Deletes least-recently-used files until the cache fits in `limit` bytes.
    public func evict(toFit limit: Int64, keeping kept: Set<String>) {
        let all = entries().sorted { $0.date < $1.date }
        var total = all.reduce(0) { $0 + $1.size }
        for entry in all where total > limit && !kept.contains(entry.url.lastPathComponent) {
            try? FileManager.default.removeItem(at: entry.url)
            total -= entry.size
        }
    }

    public func removeAll(keeping kept: Set<String>) {
        for entry in entries() where !kept.contains(entry.url.lastPathComponent) {
            try? FileManager.default.removeItem(at: entry.url)
        }
    }

    private func entries() -> [(url: URL, size: Int64, date: Date)] {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]
        )) ?? []
        return urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return (url, Int64(values.fileSize ?? 0), values.contentModificationDate ?? .distantPast)
        }
    }
}

/// The Drive music library: listed from the API, tags read from each file's header,
/// and saved to disk so it shows instantly on the next launch.
public enum DriveLibrary {
    public static var storeURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appending(path: "PurePlay/drive-library.json")
    }

    public static func loadSaved() -> [Track] {
        guard let data = try? Data(contentsOf: storeURL) else { return [] }
        return (try? JSONDecoder().decode([Track].self, from: data)) ?? []
    }

    public static func save(_ tracks: [Track]) {
        let url = storeURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Artwork is loaded from the cached file when a track plays; don't bloat the index.
        let stripped = tracks.map { track -> Track in
            var copy = track
            copy.artwork = nil
            return copy
        }
        try? JSONEncoder().encode(stripped).write(to: url, options: .atomic)
    }

    /// Lists Drive and returns the updated library. Unchanged files keep their known
    /// details; new or edited ones have their tags read with a few small range requests.
    public static func sync(
        client: DriveClient,
        existing: [Track],
        progress: @escaping @Sendable (_ done: Int, _ total: Int) -> Void
    ) async throws -> [Track] {
        let files = try await client.listAudioFiles()
        var known: [String: Track] = [:]
        for track in existing { if let id = track.driveFileID { known[id] = track } }

        var result: [Track] = []
        var toRead: [DriveFile] = []
        for file in files {
            if let track = known[file.id], track.driveRevision == file.revision {
                result.append(track)
            } else {
                toRead.append(file)
            }
        }

        progress(0, toRead.count)
        var done = 0
        await withTaskGroup(of: Track.self) { group in
            var pending = toRead.makeIterator()
            for _ in 0..<8 {
                guard let file = pending.next() else { break }
                group.addTask { await makeTrack(file, client: client) }
            }
            while let track = await group.next() {
                result.append(track)
                done += 1
                progress(done, toRead.count)
                if !Task.isCancelled, let file = pending.next() {
                    group.addTask { await makeTrack(file, client: client) }
                }
            }
        }
        try Task.checkCancellation()
        return result.sorted(by: libraryOrder)
    }

    /// Artist, album, disc, track number, title.
    public static func libraryOrder(_ a: Track, _ b: Track) -> Bool {
        func compare(_ x: String, _ y: String) -> ComparisonResult? {
            let r = x.localizedStandardCompare(y)
            return r == .orderedSame ? nil : r
        }
        if let r = compare(a.albumArtist ?? a.artist, b.albumArtist ?? b.artist) { return r == .orderedAscending }
        if let r = compare(a.album, b.album) { return r == .orderedAscending }
        if (a.discNumber ?? 1) != (b.discNumber ?? 1) { return (a.discNumber ?? 1) < (b.discNumber ?? 1) }
        if (a.trackNumber ?? 0) != (b.trackNumber ?? 0) { return (a.trackNumber ?? 0) < (b.trackNumber ?? 0) }
        return a.title.localizedStandardCompare(b.title) == .orderedAscending
    }

    static func makeTrack(_ file: DriveFile, client: DriveClient) async -> Track {
        var track = Track(id: stableID(for: file.id), url: AudioCache.shared.url(for: file))
        track.driveFileID = file.id
        track.driveRevision = file.revision
        track.title = (file.name as NSString).deletingPathExtension

        switch file.fileExtension {
        case "flac":
            track.codec = "FLAC"
            track.isLossless = true
            if let info = try? await FLACParser.parse(
                reader: DriveByteReader(client: client, fileID: file.id), includePicture: false
            ) {
                TrackLoader.apply(info, to: &track, includeStreamInfo: true)
            }
        case "wav", "wave":
            track.codec = "WAV"
            track.isLossless = true
        case "aif", "aiff", "aifc":
            track.codec = "AIFF"
            track.isLossless = true
        case "mp3":
            track.codec = "MP3"
        case "aac":
            track.codec = "AAC"
        default:
            // .m4a can be ALAC or AAC; known once the file is downloaded.
            track.codec = file.fileExtension.uppercased()
        }
        return track
    }

    /// The same Drive file always gets the same track ID.
    static func stableID(for fileID: String) -> UUID {
        let b = Array(SHA256.hash(data: Data(fileID.utf8)))
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
                           b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }
}
