import AppKit
import CoreServices
import CryptoKit
import Foundation

/// One file in the music library, with what's needed to notice when it changes.
public struct LibraryEntry: Codable, Sendable {
    public var track: Track
    public var fileSize: Int64
    public var modified: Date
    public var added: Date
}

/// An album in the library: tracks grouped by album artist and album title, or by folder
/// for files without an album tag.
public struct LibraryAlbum: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let artist: String
    public let year: Int?
    public let tracks: [Track]
    public let added: Date

    public var duration: TimeInterval { tracks.reduce(0) { $0 + $1.duration } }

    /// "FLAC 24/96", or "Mixed formats".
    public var formatSummary: String {
        let formats = Set(tracks.map(\.shortFormat))
        return formats.count == 1 ? formats.first! : "Mixed formats"
    }

    public static func == (lhs: LibraryAlbum, rhs: LibraryAlbum) -> Bool { lhs.id == rhs.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// Scans music folders into a saved index and builds albums from it. Rescans only read
/// files that are new or whose size or modification date changed.
public enum LocalLibrary {
    public static var storeURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appending(path: "PurePlay/library.json")
    }

    public static var artworkDirectory: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches.appending(path: "app.pureplay.player/Artwork", directoryHint: .isDirectory)
    }

    public static func loadSaved() -> [LibraryEntry] {
        guard let data = try? Data(contentsOf: storeURL) else { return [] }
        return (try? JSONDecoder().decode([LibraryEntry].self, from: data)) ?? []
    }

    public static func save(_ items: [LibraryEntry]) {
        try? FileManager.default.createDirectory(at: storeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: storeURL, options: .atomic)
    }

    /// Re-reads the folders. Unchanged files keep their entry; new and changed files are
    /// read (up to 8 at a time); files that are gone are dropped. Cover thumbnails are made
    /// for albums that don't have one yet.
    public static func scan(
        folders: [URL],
        existing: [LibraryEntry],
        progress: @escaping @Sendable (_ done: Int, _ total: Int) -> Void
    ) async -> [LibraryEntry] {
        let files = await Task.detached(priority: .utility) { audioFiles(in: folders) }.value
        let byPath = Dictionary(existing.map { ($0.track.url.path, $0) }, uniquingKeysWith: { a, _ in a })

        var kept: [LibraryEntry] = []
        var toRead: [(url: URL, size: Int64, modified: Date, added: Date)] = []
        for file in files {
            if let old = byPath[file.url.path], old.fileSize == file.size, old.modified == file.modified {
                kept.append(old)
            } else {
                toRead.append((file.url, file.size, file.modified, byPath[file.url.path]?.added ?? Date()))
            }
        }

        progress(0, toRead.count)
        var read: [LibraryEntry] = []
        var artworkSources: [String: Data] = [:]
        await withTaskGroup(of: (LibraryEntry, Data?)?.self) { group in
            var next = 0
            func addTask() {
                guard next < toRead.count else { return }
                let file = toRead[next]
                next += 1
                group.addTask {
                    guard var track = await TrackLoader.load(url: file.url) else { return nil }
                    let artwork = track.artwork
                    track = Track(copying: track, id: stableID(for: file.url.path))
                    track.artwork = nil
                    return (LibraryEntry(track: track, fileSize: file.size, modified: file.modified, added: file.added), artwork)
                }
            }
            for _ in 0..<8 { addTask() }
            var done = 0
            for await result in group {
                done += 1
                if let (item, artwork) = result {
                    read.append(item)
                    let key = albumKey(for: item.track)
                    if let artwork, artworkSources[key] == nil, !hasArtwork(forAlbum: key) {
                        artworkSources[key] = artwork
                    }
                }
                if done % 10 == 0 || done == toRead.count { progress(done, toRead.count) }
                addTask()
            }
        }

        let items = kept + read
        await Task.detached(priority: .utility) {
            makeThumbnails(for: items, embedded: artworkSources)
        }.value
        return items
    }

    /// Groups tracks into albums, sorted by artist, then year, then title.
    public static func albums(from items: [LibraryEntry]) -> [LibraryAlbum] {
        let groups = Dictionary(grouping: items) { albumKey(for: $0.track) }
        return groups.map { key, members in
            let tracks = members.map(\.track).sorted(by: trackOrder)
            let first = tracks[0]
            let title = first.album.isEmpty ? first.url.deletingLastPathComponent().lastPathComponent : first.album
            let artists = Set(tracks.map { $0.albumArtist ?? $0.artist }.filter { !$0.isEmpty })
            let artist = first.albumArtist ?? (artists.count > 1 ? "Various Artists" : artists.first ?? "")
            return LibraryAlbum(
                id: key, title: title, artist: artist,
                year: tracks.compactMap(\.year).min(), tracks: tracks,
                added: members.map(\.added).max() ?? .distantPast
            )
        }
        .sorted {
            let a = ($0.artist.isEmpty ? "\u{FFFF}" : $0.artist, $0.year ?? 0, $0.title)
            let b = ($1.artist.isEmpty ? "\u{FFFF}" : $1.artist, $1.year ?? 0, $1.title)
            if a.0.localizedStandardCompare(b.0) != .orderedSame { return a.0.localizedStandardCompare(b.0) == .orderedAscending }
            if a.1 != b.1 { return a.1 < b.1 }
            return a.2.localizedStandardCompare(b.2) == .orderedAscending
        }
    }

    /// Album artist + album title; files without an album tag are grouped by folder.
    public static func albumKey(for track: Track) -> String {
        if track.album.isEmpty { return "folder:" + track.url.deletingLastPathComponent().path }
        return "album:" + (track.albumArtist ?? track.artist).lowercased() + "|" + track.album.lowercased()
    }

    /// Disc, then track number, then file name.
    public static func trackOrder(_ a: Track, _ b: Track) -> Bool {
        if (a.discNumber ?? 1) != (b.discNumber ?? 1) { return (a.discNumber ?? 1) < (b.discNumber ?? 1) }
        if let ta = a.trackNumber, let tb = b.trackNumber, ta != tb { return ta < tb }
        return a.url.lastPathComponent.localizedStandardCompare(b.url.lastPathComponent) == .orderedAscending
    }

    // MARK: - Artwork

    /// The cover thumbnail for an album (a 512 px JPEG), if there is one.
    public static func artworkURL(forAlbum key: String) -> URL {
        artworkDirectory.appending(path: hash(key) + ".jpg")
    }

    public static func hasArtwork(forAlbum key: String) -> Bool {
        FileManager.default.fileExists(atPath: artworkURL(forAlbum: key).path)
    }

    /// Makes missing thumbnails from embedded art, or from a cover image in the album's folder.
    static func makeThumbnails(for items: [LibraryEntry], embedded: [String: Data]) {
        try? FileManager.default.createDirectory(at: artworkDirectory, withIntermediateDirectories: true)
        let folders = Dictionary(grouping: items) { albumKey(for: $0.track) }
            .mapValues { $0.map { $0.track.url.deletingLastPathComponent() } }
        for (key, dirs) in folders where !hasArtwork(forAlbum: key) {
            let data = embedded[key] ?? Set(dirs).lazy.compactMap(folderImage).first
            guard let data, let jpeg = thumbnail(from: data, size: 512) else { continue }
            try? jpeg.write(to: artworkURL(forAlbum: key), options: .atomic)
        }
    }

    private static let coverNames = ["cover", "folder", "front", "album", "artwork"]

    private static func folderImage(in dir: URL) -> Data? {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        let images = files.filter { ["jpg", "jpeg", "png"].contains($0.pathExtension.lowercased()) }
        let preferred = images.first { coverNames.contains($0.deletingPathExtension().lastPathComponent.lowercased()) }
        return (preferred ?? images.first).flatMap { try? Data(contentsOf: $0) }
    }

    static func thumbnail(from data: Data, size: Int) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: size,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let rep = NSBitmapImageRep(cgImage: image)
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85])
    }

    // MARK: - Files

    private static func audioFiles(in folders: [URL]) -> [(url: URL, size: Int64, modified: Date)] {
        var result: [(URL, Int64, Date)] = []
        var seen = Set<String>()
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        for folder in folders {
            let walker = FileManager.default.enumerator(
                at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants]
            )
            while let url = walker?.nextObject() as? URL {
                guard TrackLoader.isSupported(url),
                      let values = try? url.resourceValues(forKeys: Set(keys)),
                      values.isRegularFile == true,
                      seen.insert(url.standardizedFileURL.path).inserted
                else { continue }
                result.append((url, Int64(values.fileSize ?? 0), values.contentModificationDate ?? .distantPast))
            }
        }
        return result
    }

    static func stableID(for path: String) -> UUID {
        let b = Array(SHA256.hash(data: Data(path.utf8)))
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
                           b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }

    private static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

/// Calls back (on the main queue, debounced) when anything changes inside some folders.
public final class FolderWatcher {
    private var stream: FSEventStreamRef?
    private let onChange: () -> Void

    public init(folders: [URL], latency: TimeInterval = 2, onChange: @escaping () -> Void) {
        self.onChange = onChange
        guard !folders.isEmpty else { return }
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue().onChange()
        }
        stream = FSEventStreamCreate(
            nil, callback, &context, folders.map(\.path) as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagNoDefer)
        )
        guard let stream else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
