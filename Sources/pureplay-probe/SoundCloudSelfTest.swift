// Offline checks for the SoundCloud download helpers. No account or network needed.
//   pureplay-probe --soundcloud-selftest
// Prints PASS/FAIL per check; exits 1 if any check fails.

import Foundation
import PurePlayCore

private var failures = 0

private func check(_ name: String, _ ok: Bool) {
    print("\(ok ? "PASS" : "FAIL") \(name)")
    if !ok { failures += 1 }
}

func runSoundCloudSelfTest() -> Int32 {
    // Links
    check("strip query", SoundCloudLink.normalize("https://soundcloud.com/a/b?si=x&utm_source=y")?.absoluteString == "https://soundcloud.com/a/b")
    check("mobile host", SoundCloudLink.normalize(" http://m.soundcloud.com/a/b/ ")?.absoluteString == "https://soundcloud.com/a/b")
    check("www host", SoundCloudLink.normalize("https://www.soundcloud.com/a/b")?.absoluteString == "https://soundcloud.com/a/b")
    check("set link", SoundCloudLink.normalize("https://soundcloud.com/a/sets/c")?.absoluteString == "https://soundcloud.com/a/sets/c")
    check("short link", SoundCloudLink.normalize("https://on.soundcloud.com/XyZ")?.absoluteString == "https://on.soundcloud.com/XyZ")
    check("no scheme", SoundCloudLink.normalize("soundcloud.com/a/b")?.absoluteString == "https://soundcloud.com/a/b")
    check("profile only rejected", SoundCloudLink.normalize("https://soundcloud.com/a") == nil)
    check("other host rejected", SoundCloudLink.normalize("https://evil.com/a/b") == nil)
    check("lookalike host rejected", SoundCloudLink.normalize("https://soundcloud.com.evil.com/a/b") == nil)
    check("empty rejected", SoundCloudLink.normalize("   ") == nil)

    // Formats
    check("flac", AudioSniffer.sniff(Data("fLaC".utf8) + Data(count: 8)) == .flac)
    check("wav", AudioSniffer.sniff(Data("RIFF\0\0\0\0WAVE".utf8)) == .wav)
    check("aiff", AudioSniffer.sniff(Data("FORM\0\0\0\0AIFF".utf8)) == .aiff)
    check("aifc", AudioSniffer.sniff(Data("FORM\0\0\0\0AIFC".utf8)) == .aiff)
    check("mp3 id3", AudioSniffer.sniff(Data("ID3".utf8) + Data(count: 9)) == .mp3)
    check("mp3 frame", AudioSniffer.sniff(Data([0xFF, 0xFB, 0x90, 0x00]) + Data(count: 8)) == .mp3)
    check("m4a", AudioSniffer.sniff(Data(count: 4) + Data("ftypM4A ".utf8)) == .m4a)
    check("ogg", AudioSniffer.sniff(Data("OggS".utf8) + Data(count: 8)) == .ogg)
    check("html is not audio", AudioSniffer.sniff(Data("<!DOCTYPE html>".utf8)) == nil)
    check("short data is not audio", AudioSniffer.sniff(Data([0xFF])) == nil)
    check("mp3 not lossless", !AudioFormat.mp3.isLosslessContainer)
    check("flac lossless", AudioFormat.flac.isLosslessContainer)
    check("extensions", [AudioFormat.flac, .wav, .aiff, .mp3, .m4a, .ogg].map(\.fileExtension) == ["flac", "wav", "aiff", "mp3", "m4a", "ogg"])

    // Naming
    check("slashes/colons", DownloadNaming.sanitize("AC/DC: Live?") == "AC-DC- Live?")
    check("dots only", DownloadNaming.sanitize("...") == "Untitled")
    check("control chars", DownloadNaming.sanitize("a\u{0}b\nc") == "abc")
    check("long title", DownloadNaming.sanitize(String(repeating: "a", count: 300)).count == 120)
    check("emoji kept", DownloadNaming.sanitize("Night 🌙") == "Night 🌙")
    check("layout", DownloadNaming.destination(root: URL(fileURLWithPath: "/M"), artist: "A/B", title: "T", format: .flac).path == "/M/SoundCloud/A-B/T.flac")

    let dir = FileManager.default.temporaryDirectory.appending(path: "sc-selftest-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let target = dir.appending(path: "T.flac")
    check("unique when free", DownloadNaming.uniqueURL(target).lastPathComponent == "T.flac")
    FileManager.default.createFile(atPath: target.path, contents: Data())
    FileManager.default.createFile(atPath: dir.appending(path: "T (2).flac").path, contents: Data())
    check("unique skips taken", DownloadNaming.uniqueURL(target).lastPathComponent == "T (3).flac")

    print(failures == 0 ? "All SoundCloud checks passed." : "\(failures) check(s) failed.")
    return failures == 0 ? 0 : 1
}
