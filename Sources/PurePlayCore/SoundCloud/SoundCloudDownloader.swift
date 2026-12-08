import Foundation

/// A SoundCloud original saved into the library, with an honest description of what it is.
public struct SavedDownload: Sendable {
    public let url: URL
    public let track: Track?
    public let format: AudioFormat
    public let isLossless: Bool
    /// "FLAC · 24-bit · 48 kHz · Stereo", or "MP3 — the uploader's original is lossy".
    public let label: String

    /// Lossless when the file decodes as FLAC, ALAC or PCM; if it can't be decoded, only the
    /// FLAC/WAV/AIFF containers count.
    public static func makeLabel(format: AudioFormat, track: Track?) -> (isLossless: Bool, label: String) {
        // The decoded codec wins over the container: a WAV can hold MP3, an AIFF-C µ-law.
        let isLossless = track?.isLossless ?? format.isLosslessContainer
        let codec = track.map(\.codec).flatMap { $0.isEmpty ? nil : $0 } ?? format.fileExtension.uppercased()
        if isLossless {
            return (true, track?.formatDescription ?? codec)
        }
        return (false, "\(codec) — the uploader's original is lossy")
    }
}

/// Turns one SoundCloud track into a file under `<root>/SoundCloud/<Artist>/`.
public struct SoundCloudDownloader: Sendable {
    private let client: SoundCloudClient

    public init(client: SoundCloudClient) {
        self.client = client
    }

    /// A hidden file on the destination's own volume, so the final step is an atomic rename
    /// and the library never sees a half-copied file. The scanner skips hidden files.
    public static func stagingURL(root: URL) -> URL {
        root.appending(path: "SoundCloud", directoryHint: .isDirectory).appending(path: ".partial-\(UUID().uuidString)")
    }

    /// Downloads to a hidden staging file next to the library; only a complete, recognised
    /// audio file is renamed into place, so the library never sees a partial download.
    public func download(
        _ track: SoundCloudTrack, into root: URL, progress: @escaping @Sendable (Double) -> Void
    ) async throws -> SavedDownload {
        if track.downloadable == false { throw SoundCloudError.downloadsDisabled }
        if track.hasDownloadsLeft == false { throw SoundCloudError.downloadLimitReached }
        let source = try await client.originalFileURL(trackID: track.id)
        return try await save(from: source, track: track, into: root, progress: progress)
    }

    /// Fetches `source` (no Authorization header) and files it as `track`.
    public func save(
        from source: URL, track: SoundCloudTrack, into root: URL, progress: @escaping @Sendable (Double) -> Void
    ) async throws -> SavedDownload {
        try Task.checkCancellation()
        let fm = FileManager.default
        let staging = Self.stagingURL(root: root)
        defer { try? fm.removeItem(at: staging) }

        let status = try await DownloadOperation(
            request: URLRequest(url: source), destination: staging, progress: progress
        ).run()
        guard (200..<300).contains(status) else {
            throw status == 404 ? SoundCloudError.notFound : SoundCloudError.http(status)
        }
        guard let format = AudioSniffer.sniff(fileAt: staging) else {
            throw SoundCloudError.badResponse("the download isn't an audio file")
        }

        let desired = DownloadNaming.destination(root: root, artist: track.artistName, title: track.displayTitle, format: format)
        try fm.createDirectory(at: desired.deletingLastPathComponent(), withIntermediateDirectories: true)
        let target = try DownloadNaming.place(staging, at: desired)

        await saveCover(for: track, in: target.deletingLastPathComponent())

        let loaded = await TrackLoader.load(url: target)
        let (isLossless, label) = SavedDownload.makeLabel(format: format, track: loaded)
        return SavedDownload(url: target, track: loaded, format: format, isLossless: isLossless, label: label)
    }

    /// Best effort: the folder keeps the first cover it gets.
    private func saveCover(for track: SoundCloudTrack, in folder: URL) async {
        let cover = folder.appending(path: "cover.jpg")
        guard !FileManager.default.fileExists(atPath: cover.path),
              let url = track.artwork(size: "t500x500"),
              let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty
        else { return }
        try? data.write(to: cover, options: .withoutOverwriting)
    }
}
