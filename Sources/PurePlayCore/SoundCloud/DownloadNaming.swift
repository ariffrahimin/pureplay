import Foundation

/// Where a downloaded original goes: `<root>/SoundCloud/<Artist>/<Title>.<ext>`.
public enum DownloadNaming {
    public static let maxLength = 120
    /// Filesystems cap names at 255 UTF-16 units (APFS, HFS+, exFAT) or 255 UTF-8 bytes (most
    /// NAS shares); 200 bytes fits all of them with room for " (NN)" and the extension.
    public static let maxBytes = 200

    /// A safe, non-empty file or folder name: `/` and `:` become `-`, control characters go,
    /// surrounding spaces and dots are trimmed, and it's cut to 120 characters and 200 UTF-8 bytes
    /// (on character boundaries).
    public static func sanitize(_ name: String) -> String {
        var text = String(String.UnicodeScalarView(name.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }))
        text = text.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        text = text.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ".")))
        if text.count > maxLength {
            text = String(text.prefix(maxLength))
        }
        while text.utf8.count > maxBytes {
            text.removeLast()
        }
        text = text.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? "Untitled" : text
    }

    public static func destination(root: URL, artist: String, title: String, format: AudioFormat) -> URL {
        root.appending(path: "SoundCloud", directoryHint: .isDirectory)
            .appending(path: sanitize(artist), directoryHint: .isDirectory)
            .appending(path: sanitize(title) + "." + format.fileExtension)
    }

    /// Moves `staged` to `desired`, or to the next free `Name (n).ext` if that's taken, even
    /// when another download claims the same name at the same moment.
    public static func place(_ staged: URL, at desired: URL, fileManager: FileManager = .default) throws -> URL {
        for _ in 0..<100 {
            let candidate = uniqueURL(desired, fileManager: fileManager)
            do {
                try fileManager.moveItem(at: staged, to: candidate)
                return candidate
            } catch CocoaError.fileWriteFileExists {
                continue
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    /// `url` if nothing is there yet, else the first free `Name (2).ext`, `Name (3).ext`, …
    public static func uniqueURL(_ url: URL, fileManager: FileManager = .default) -> URL {
        guard fileManager.fileExists(atPath: url.path) else { return url }
        let folder = url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        var n = 2
        while true {
            let candidate = folder.appending(path: "\(base) (\(n))" + (ext.isEmpty ? "" : ".\(ext)"))
            if !fileManager.fileExists(atPath: candidate.path) { return candidate }
            n += 1
        }
    }
}
