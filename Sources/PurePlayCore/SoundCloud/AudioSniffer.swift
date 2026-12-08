import Foundation

/// An audio container, as identified from a file's first bytes.
public enum AudioFormat: Equatable, Sendable {
    case flac, wav, aiff, mp3, m4a, ogg

    public var fileExtension: String {
        switch self {
        case .flac: return "flac"
        case .wav: return "wav"
        case .aiff: return "aiff"
        case .mp3: return "mp3"
        case .m4a: return "m4a"
        case .ogg: return "ogg"
        }
    }

    /// True for containers that only hold lossless audio here. An M4A may be ALAC or AAC,
    /// so the caller decides from the decoded codec.
    public var isLosslessContainer: Bool {
        switch self {
        case .flac, .wav, .aiff: return true
        case .mp3, .m4a, .ogg: return false
        }
    }
}

/// Identifies an audio file by its magic number, never by its name or a server's claim.
public enum AudioSniffer {
    public static func sniff(_ header: Data) -> AudioFormat? {
        let b = [UInt8](header.prefix(12))
        guard b.count >= 4 else { return nil }
        func ascii(_ range: Range<Int>) -> String? {
            guard b.count >= range.upperBound else { return nil }
            return String(bytes: b[range], encoding: .ascii)
        }
        switch ascii(0..<4) {
        case "fLaC": return .flac
        case "OggS": return .ogg
        case "RIFF" where ascii(8..<12) == "WAVE": return .wav
        case "FORM" where ascii(8..<12) == "AIFF" || ascii(8..<12) == "AIFC": return .aiff
        default: break
        }
        if ascii(4..<8) == "ftyp" { return .m4a }
        if ascii(0..<3) == "ID3" { return .mp3 }
        if b[0] == 0xFF, b[1] & 0xE0 == 0xE0 { return .mp3 }
        return nil
    }

    public static func sniff(fileAt url: URL) -> AudioFormat? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 12) else { return nil }
        return sniff(data)
    }
}
