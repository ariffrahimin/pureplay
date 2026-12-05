import AVFoundation
import Foundation

public struct Track: Identifiable, Hashable, Sendable, Codable {
    public let id: UUID
    public let url: URL
    public var title: String
    public var artist: String
    public var album: String
    public var albumArtist: String?
    public var trackNumber: Int?
    public var discNumber: Int?
    public var year: Int?
    public var duration: TimeInterval
    public var sampleRate: Double
    public var bitDepth: Int?
    public var channels: Int
    public var codec: String
    public var isLossless: Bool
    public var artwork: Data?
    /// ReplayGain values from the file's tags, if it has them.
    public var replayGain: ReplayGainTags?
    /// Set for tracks that live in Google Drive; `url` is then where the file is cached.
    public var driveFileID: String?
    /// Drive's checksum or modified time, to notice when the file changes.
    public var driveRevision: String?

    public var isRemote: Bool { driveFileID != nil }

    public init(url: URL) {
        self.init(id: UUID(), url: url)
    }

    public init(id: UUID, url: URL) {
        self.id = id
        self.url = url
        self.title = url.deletingPathExtension().lastPathComponent
        self.artist = ""
        self.album = ""
        self.duration = 0
        self.sampleRate = 0
        self.channels = 0
        self.codec = url.pathExtension.uppercased()
        self.isLossless = false
    }

    /// The same track under a fresh identity, so it can appear in a list more than once.
    public func copyWithNewID() -> Track {
        Track(copying: self, id: UUID())
    }

    /// A copy of `other` (tags, format, artwork, Drive info) with the given identity.
    public init(copying other: Track, id: UUID) {
        self.init(id: id, url: other.url)
        adoptDetails(from: other, includeArtwork: true)
        driveFileID = other.driveFileID
        driveRevision = other.driveRevision
    }

    /// Takes tags and format details from `other` (e.g. read from the downloaded file),
    /// keeping this track's identity, location and Drive info.
    public mutating func adoptDetails(from other: Track, includeArtwork: Bool) {
        title = other.title
        artist = other.artist
        album = other.album
        albumArtist = other.albumArtist
        trackNumber = other.trackNumber
        discNumber = other.discNumber
        year = other.year
        duration = other.duration
        sampleRate = other.sampleRate
        bitDepth = other.bitDepth
        channels = other.channels
        codec = other.codec
        isLossless = other.isLossless
        replayGain = other.replayGain
        if includeArtwork { artwork = other.artwork }
    }

    public static func == (lhs: Track, rhs: Track) -> Bool { lhs.id == rhs.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }

    /// "96" for 96000, "44.1" for 44100.
    public static func kHz(_ rate: Double) -> String { String(format: "%g", rate / 1000) }

    /// Compact label for lists, e.g. "FLAC 24/96".
    public var shortFormat: String {
        guard sampleRate > 0 else { return codec }
        guard let bitDepth else { return "\(codec) \(Track.kHz(sampleRate))k" }
        return "\(codec) \(bitDepth)/\(Track.kHz(sampleRate))"
    }

    /// Long label, e.g. "FLAC · 24-bit · 96 kHz · Stereo".
    public var formatDescription: String {
        guard sampleRate > 0 else { return codec }
        let channelText: String
        switch channels {
        case 1: channelText = "Mono"
        case 2: channelText = "Stereo"
        default: channelText = "\(channels) ch"
        }
        return [codec, bitDepth.map { "\($0)-bit" }, "\(Track.kHz(sampleRate)) kHz", channelText]
            .compactMap { $0 }
            .joined(separator: " · ")
    }
}

public enum TrackLoader {
    public static let supportedExtensions: Set<String> = [
        "flac", "m4a", "alac", "caf", "wav", "wave", "aif", "aiff", "aifc", "mp3", "aac", "m4b",
    ]

    public static func isSupported(_ url: URL) -> Bool {
        supportedExtensions.contains(url.pathExtension.lowercased())
    }

    /// Reads format details and tags. Returns nil if Core Audio can't open the file.
    public static func load(url: URL) async -> Track? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let format = file.fileFormat
        let asbd = format.streamDescription.pointee
        let ext = url.pathExtension.lowercased()

        var track = Track(url: url)
        track.sampleRate = format.sampleRate
        track.channels = Int(format.channelCount)
        track.duration = format.sampleRate > 0 ? Double(file.length) / format.sampleRate : 0

        switch asbd.mFormatID {
        case kAudioFormatFLAC:
            track.codec = "FLAC"
            track.isLossless = true
        case kAudioFormatAppleLossless:
            track.codec = "ALAC"
            track.isLossless = true
            // kAppleLosslessFormatFlag_{16,20,24,32}BitSourceData
            track.bitDepth = [1: 16, 2: 20, 3: 24, 4: 32][asbd.mFormatFlags]
        case kAudioFormatLinearPCM:
            track.codec = ext.hasPrefix("wav") ? "WAV" : ext.hasPrefix("aif") ? "AIFF" : "PCM"
            track.isLossless = true
            track.bitDepth = Int(asbd.mBitsPerChannel)
        case kAudioFormatMPEGLayer3:
            track.codec = "MP3"
        case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2:
            track.codec = "AAC"
        default:
            break
        }

        if track.codec == "FLAC", let info = try? await FLACParser.parse(url: url) {
            apply(info, to: &track)
        } else {
            await applyAVMetadata(url: url, to: &track)
        }
        return track
    }

    /// Copies FLAC tags onto a track. `includeStreamInfo` also takes the format and
    /// duration from STREAMINFO, for when there's no decoded file to read them from.
    public static func apply(_ info: FLACInfo, to track: inout Track, includeStreamInfo: Bool = false) {
        if includeStreamInfo {
            track.codec = "FLAC"
            track.isLossless = true
            track.sampleRate = Double(info.sampleRate)
            track.channels = info.channels
            track.duration = info.duration
        }
        track.bitDepth = info.bitsPerSample
        if let v = info.tag("TITLE") { track.title = v }
        if let v = info.tag("ARTIST") { track.artist = v }
        if let v = info.tag("ALBUM") { track.album = v }
        track.albumArtist = info.tag("ALBUMARTIST") ?? info.tag("ALBUM ARTIST")
        track.trackNumber = leadingInt(info.tag("TRACKNUMBER"))
        track.discNumber = leadingInt(info.tag("DISCNUMBER"))
        track.year = year(from: info.tag("DATE") ?? info.tag("YEAR") ?? info.tag("ORIGINALDATE"))
        track.replayGain = ReplayGainTags(values: info.tags.compactMapValues(\.first))
        if info.picture != nil { track.artwork = info.picture }
    }

    private static func applyAVMetadata(url: URL, to track: inout Track) async {
        let asset = AVURLAsset(url: url)
        guard let items = try? await asset.load(.metadata) else { return }
        var replayGainValues: [String: String] = [:]
        defer { track.replayGain = ReplayGainTags(values: replayGainValues) }
        for item in items {
            // ReplayGain lives in ID3 TXXX frames (named by their description) or iTunes
            // "----:com.apple.iTunes:replaygain_…" atoms.
            let description = item.extraAttributes?[.info] as? String
            let name = description ?? (item.key as? String) ?? item.identifier?.rawValue ?? ""
            if let range = name.range(of: "replaygain_", options: .caseInsensitive) {
                if let value = try? await item.load(.stringValue) {
                    replayGainValues["REPLAYGAIN_" + name[range.upperBound...].uppercased()] = value
                }
                continue
            }
            if let key = item.commonKey {
                switch key {
                case .commonKeyTitle:
                    if let v = try? await item.load(.stringValue) { track.title = v }
                case .commonKeyArtist:
                    if let v = try? await item.load(.stringValue) { track.artist = v }
                case .commonKeyAlbumName:
                    if let v = try? await item.load(.stringValue) { track.album = v }
                case .commonKeyCreationDate:
                    if track.year == nil { track.year = year(from: try? await item.load(.stringValue)) }
                case .commonKeyArtwork:
                    if track.artwork == nil { track.artwork = try? await item.load(.dataValue) }
                default:
                    break
                }
            }
            switch item.identifier {
            case .iTunesMetadataTrackNumber:
                // Binary: 2 bytes padding, 2 bytes track number (big-endian), 2 bytes total.
                if let d = try? await item.load(.dataValue), d.count >= 4 {
                    let b = [UInt8](d)
                    track.trackNumber = Int(b[2]) << 8 | Int(b[3])
                }
            case .id3MetadataTrackNumber:
                track.trackNumber = leadingInt(try? await item.load(.stringValue))
            default:
                break
            }
        }
    }

    /// "2021-05-14", "2021" -> 2021
    private static func year(from s: String?) -> Int? {
        guard let s, let value = Int(s.trimmingCharacters(in: .whitespaces).prefix(4)), (1000...3000).contains(value) else { return nil }
        return value
    }

    /// "3/12" -> 3
    private static func leadingInt(_ s: String?) -> Int? {
        guard let s else { return nil }
        return Int(s.prefix { $0.isNumber })
    }
}
