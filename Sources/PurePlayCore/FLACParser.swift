import Foundation

/// Stream info and tags read straight from a FLAC file's metadata blocks.
///
/// AVFoundation decodes FLAC fine on macOS, but its metadata support for
/// Vorbis comments and embedded pictures is patchy, so we read those ourselves.
public struct FLACInfo: Sendable {
    public var sampleRate: Int = 0
    public var channels: Int = 0
    public var bitsPerSample: Int = 0
    public var totalSamples: UInt64 = 0
    public var vendor: String?
    /// Vorbis comment fields, keys upper-cased. A key may repeat (e.g. several ARTIST entries).
    public var tags: [String: [String]] = [:]
    public var picture: Data?

    public var duration: TimeInterval {
        sampleRate > 0 ? Double(totalSamples) / Double(sampleRate) : 0
    }

    public func tag(_ key: String) -> String? {
        guard let values = tags[key.uppercased()], !values.isEmpty else { return nil }
        return values.joined(separator: ", ")
    }
}

public enum FLACParserError: Error {
    case notFLAC
    case truncated
}

/// Random access to a file's bytes: a local file, or a remote one fetched with HTTP range requests.
public protocol ByteReader: Sendable {
    /// Up to `length` bytes starting at `offset`; fewer (or none) past the end of the file.
    func read(offset: UInt64, length: Int) async throws -> Data
}

public struct FileByteReader: ByteReader {
    public let url: URL
    public init(url: URL) { self.url = url }

    public func read(offset: UInt64, length: Int) async throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: offset)
        return try handle.read(upToCount: length) ?? Data()
    }
}

public enum FLACParser {
    public static func parse(url: URL, includePicture: Bool = true) async throws -> FLACInfo {
        try await parse(reader: FileByteReader(url: url), includePicture: includePicture)
    }

    /// Reads only the metadata blocks at the start of the file. With `includePicture` off,
    /// embedded artwork is skipped without being fetched — useful over the network, where
    /// cover art is often most of the metadata's size.
    public static func parse(reader: ByteReader, includePicture: Bool = true) async throws -> FLACInfo {
        var stream = BufferedStream(reader: reader)
        var offset: UInt64 = 0
        var magic = try await stream.bytes(at: offset, count: 4)
        offset += 4
        // Some taggers prepend an ID3v2 tag to FLAC files; skip it.
        if magic.starts(with: [0x49, 0x44, 0x33]) { // "ID3"
            let rest = try await stream.bytes(at: offset, count: 6) // minor version, flags, syncsafe size
            let size = UInt64(rest[2]) << 21 | UInt64(rest[3]) << 14 | UInt64(rest[4]) << 7 | UInt64(rest[5])
            let hasFooter = rest[1] & 0x10 != 0
            offset = 10 + size + (hasFooter ? 10 : 0)
            magic = try await stream.bytes(at: offset, count: 4)
            offset += 4
        }
        guard magic == [0x66, 0x4C, 0x61, 0x43] else { throw FLACParserError.notFLAC } // "fLaC"

        var info = FLACInfo()
        var pictureType: UInt32?
        var isLast = false
        while !isLast {
            let header = try await stream.bytes(at: offset, count: 4)
            offset += 4
            isLast = header[0] & 0x80 != 0
            let type = header[0] & 0x7F
            let length = Int(header[1]) << 16 | Int(header[2]) << 8 | Int(header[3])

            switch type {
            case 0: // STREAMINFO
                parseStreamInfo(try await stream.bytes(at: offset, count: length), into: &info)
            case 4: // VORBIS_COMMENT
                parseVorbisComment(try await stream.bytes(at: offset, count: length), into: &info)
            case 6 where includePicture: // PICTURE
                if let (type, data) = parsePicture(try await stream.bytes(at: offset, count: length)) {
                    // Prefer the front cover (type 3); otherwise keep the first picture.
                    if info.picture == nil || (type == 3 && pictureType != 3) {
                        info.picture = data
                        pictureType = type
                    }
                }
            default:
                break
            }
            offset += UInt64(length)
        }
        return info
    }

    // MARK: - Blocks

    private static func parseStreamInfo(_ b: [UInt8], into info: inout FLACInfo) {
        guard b.count >= 18 else { return }
        // Bytes 10...17: sample rate (20 bits), channels-1 (3), bps-1 (5), total samples (36).
        var packed: UInt64 = 0
        for byte in b[10..<18] { packed = packed << 8 | UInt64(byte) }
        info.sampleRate = Int(packed >> 44)
        info.channels = Int((packed >> 41) & 0x7) + 1
        info.bitsPerSample = Int((packed >> 36) & 0x1F) + 1
        info.totalSamples = packed & 0xF_FFFF_FFFF
    }

    private static func parseVorbisComment(_ b: [UInt8], into info: inout FLACInfo) {
        var c = Cursor(bytes: b)
        guard let vendorLength = c.u32LE(), let vendor = c.string(Int(vendorLength)) else { return }
        info.vendor = vendor
        guard let count = c.u32LE() else { return }
        for _ in 0..<count {
            guard let length = c.u32LE(), let entry = c.string(Int(length)) else { return }
            guard let eq = entry.firstIndex(of: "=") else { continue }
            let key = entry[..<eq].uppercased()
            let value = String(entry[entry.index(after: eq)...])
            info.tags[key, default: []].append(value)
        }
    }

    private static func parsePicture(_ b: [UInt8]) -> (UInt32, Data)? {
        var c = Cursor(bytes: b)
        guard let type = c.u32BE(),
              let mimeLength = c.u32BE(), c.skip(Int(mimeLength)),
              let descLength = c.u32BE(), c.skip(Int(descLength)),
              c.skip(16), // width, height, depth, colours
              let dataLength = c.u32BE(),
              let data = c.bytes(Int(dataLength))
        else { return nil }
        return (type, Data(data))
    }

    /// Serves reads from 64 KB chunks so walking the metadata blocks costs few round trips.
    private struct BufferedStream {
        let reader: ByteReader
        var buffer = Data()
        var start: UInt64 = 0
        static let chunkSize = 64 * 1024

        mutating func bytes(at offset: UInt64, count: Int) async throws -> [UInt8] {
            guard count > 0 else { return [] }
            if offset < start || offset + UInt64(count) > start + UInt64(buffer.count) {
                buffer = try await reader.read(offset: offset, length: max(count, Self.chunkSize))
                start = offset
                guard buffer.count >= count else { throw FLACParserError.truncated }
            }
            let lower = buffer.startIndex + Int(offset - start)
            return [UInt8](buffer[lower..<lower + count])
        }
    }

    private struct Cursor {
        let bytes: [UInt8]
        var pos = 0

        mutating func bytes(_ n: Int) -> ArraySlice<UInt8>? {
            guard n >= 0, pos + n <= bytes.count else { return nil }
            defer { pos += n }
            return bytes[pos..<pos + n]
        }

        mutating func skip(_ n: Int) -> Bool { bytes(n) != nil }

        mutating func u32LE() -> UInt32? {
            guard let s = bytes(4) else { return nil }
            return s.reversed().reduce(0) { $0 << 8 | UInt32($1) }
        }

        mutating func u32BE() -> UInt32? {
            guard let s = bytes(4) else { return nil }
            return s.reduce(0) { $0 << 8 | UInt32($1) }
        }

        mutating func string(_ n: Int) -> String? {
            guard let s = bytes(n) else { return nil }
            return String(decoding: s, as: UTF8.self)
        }
    }
}
