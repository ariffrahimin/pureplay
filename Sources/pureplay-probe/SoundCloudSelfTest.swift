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

func runSoundCloudSelfTest() async -> Int32 {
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

    // API response decoding
    let trackJSON = #"{"kind":"track","id":1,"title":"T","user":{"username":"U"},"downloadable":true,"artwork_url":"https://i1.sndcdn.com/artworks-x-large.jpg","permalink_url":"https://soundcloud.com/u/t"}"#
    if case .track(let t)? = try? SoundCloudItem.decode(Data(trackJSON.utf8)) {
        check("track decodes", t.id == 1 && t.displayTitle == "T" && t.artistName == "U")
        check("track downloadable", t.downloadable == true && !t.needsFullFetch)
        check("artwork 500", t.artwork(size: "t500x500")?.absoluteString == "https://i1.sndcdn.com/artworks-x-t500x500.jpg")
        check("permalink", t.permalinkURL?.absoluteString == "https://soundcloud.com/u/t")
    } else {
        check("track decodes", false)
    }

    let setJSON = #"{"kind":"playlist","title":"S","tracks":[{"id":1,"title":"T","user":{"username":"U"}},{"id":2}]}"#
    if case .set(let title, let tracks)? = try? SoundCloudItem.decode(Data(setJSON.utf8)) {
        check("set decodes", title == "S" && tracks.map(\.id) == [1, 2])
        check("partial track flagged", tracks[1].needsFullFetch && tracks[1].displayTitle == "Untitled" && tracks[1].artistName == "Unknown Artist")
        check("no artwork", tracks[0].artwork(size: "t500x500") == nil)
    } else {
        check("set decodes", false)
    }

    check("user page rejected", (try? SoundCloudItem.decode(Data(#"{"kind":"user","id":3}"#.utf8))) == nil)
    check("disabled message", SoundCloudError.downloadsDisabled.errorDescription == "The uploader hasn't made this track downloadable, so there's no original file to save.")

    // Honest labels for what was saved
    func track(_ codec: String, rate: Double = 0, bits: Int? = nil) -> Track {
        var t = Track(url: URL(fileURLWithPath: "/x.\(codec.lowercased())"))
        t.codec = codec
        t.isLossless = ["FLAC", "ALAC", "WAV", "AIFF"].contains(codec)
        t.sampleRate = rate
        t.bitDepth = bits
        t.channels = 2
        return t
    }
    let flac24 = SavedDownload.makeLabel(format: .flac, track: track("FLAC", rate: 48000, bits: 24))
    check("flac label", flac24.isLossless && flac24.label == "FLAC · 24-bit · 48 kHz · Stereo")
    let mp3 = SavedDownload.makeLabel(format: .mp3, track: track("MP3", rate: 44100))
    check("mp3 label", !mp3.isLossless && mp3.label == "MP3 — the uploader's original is lossy")
    check("aac in m4a lossy", !SavedDownload.makeLabel(format: .m4a, track: track("AAC", rate: 44100)).isLossless)
    check("alac in m4a lossless", SavedDownload.makeLabel(format: .m4a, track: track("ALAC", rate: 44100, bits: 16)).isLossless)
    let unreadable = SavedDownload.makeLabel(format: .ogg, track: nil)
    check("ogg without track", !unreadable.isLossless && unreadable.label == "OGG — the uploader's original is lossy")
    check("flac without track", SavedDownload.makeLabel(format: .flac, track: nil).label == "FLAC")

    // Review fixes
    let wavMP3 = SavedDownload.makeLabel(format: .wav, track: track("MP3", rate: 44100))
    check("mp3 inside wav is lossy", !wavMP3.isLossless && wavMP3.label == "MP3 — the uploader's original is lossy")

    let zalgo = String(repeating: "Z" + String(repeating: "\u{0336}", count: 60), count: 5)
    check("zalgo fits filesystem", !DownloadNaming.sanitize(zalgo).isEmpty && DownloadNaming.sanitize(zalgo).utf8.count <= DownloadNaming.maxBytes)
    let cjk = String(repeating: "音", count: 150)
    check("cjk fits filesystem", DownloadNaming.sanitize(cjk).utf8.count <= DownloadNaming.maxBytes && DownloadNaming.sanitize(cjk).hasPrefix("音音"))
    let flags = String(repeating: "🏳️‍🌈", count: 100)
    check("emoji fits filesystem", DownloadNaming.sanitize(flags).utf8.count <= DownloadNaming.maxBytes)

    let staging = SoundCloudDownloader.stagingURL(root: URL(fileURLWithPath: "/Volumes/Music"))
    check("staging on destination volume", staging.path.hasPrefix("/Volumes/Music/SoundCloud/") && staging.lastPathComponent.hasPrefix(".partial-"))

    let staged = dir.appending(path: ".partial-test")
    FileManager.default.createFile(atPath: staged.path, contents: Data("x".utf8))
    let placed = try? DownloadNaming.place(staged, at: target)
    check("place picks free name", placed?.lastPathComponent == "T (3).flac" && !FileManager.default.fileExists(atPath: staged.path))

    let capped = #"{"kind":"track","id":9,"title":"T","user":{"username":"U"},"downloadable":true,"has_downloads_left":false}"#
    if case .track(let t)? = try? SoundCloudItem.decode(Data(capped.utf8)) {
        check("downloads-left decodes", t.hasDownloadsLeft == false)
        let offline = SoundCloudDownloader(client: SoundCloudClient(auth: SoundCloudAuth()))
        do {
            _ = try await offline.download(t, into: dir) { _ in }
            check("limit fails fast", false)
        } catch {
            check("limit fails fast", (error as? SoundCloudError) == .downloadLimitReached)
        }
    } else {
        check("downloads-left decodes", false)
    }

    print(failures == 0 ? "All SoundCloud checks passed." : "\(failures) check(s) failed.")
    return failures == 0 ? 0 : 1
}

// MARK: - Live commands (need SOUNDCLOUD_CLIENT_ID / SOUNDCLOUD_CLIENT_SECRET)

func soundCloudClientFromEnvironment() async -> SoundCloudClient {
    let env = ProcessInfo.processInfo.environment
    let auth = SoundCloudAuth()
    await auth.configure(SoundCloudConfig(
        clientID: env["SOUNDCLOUD_CLIENT_ID"] ?? "", clientSecret: env["SOUNDCLOUD_CLIENT_SECRET"] ?? ""
    ))
    return SoundCloudClient(auth: auth)
}

func runSoundCloudResolve(_ input: String) async -> Int32 {
    guard let link = SoundCloudLink.normalize(input) else {
        print(SoundCloudError.badLink.localizedDescription)
        return 1
    }
    let client = await soundCloudClientFromEnvironment()
    do {
        let item = try await client.resolve(link)
        if case .set(let title, let tracks) = item { print("Set: \(title) (\(tracks.count) tracks)") }
        for track in item.tracks {
            print("\(track.id) · \(track.artistName) – \(track.displayTitle) · downloadable=\(track.downloadable.map(String.init) ?? "?")")
            guard track.downloadable != false else { continue }
            do {
                let url = try await client.originalFileURL(trackID: track.id)
                print("    original at \(url.host() ?? "?")")
            } catch {
                print("    \(error.localizedDescription)")
            }
        }
        return 0
    } catch {
        print(error.localizedDescription)
        return 1
    }
}

// Network check without SoundCloud credentials: a download that isn't audio, and one that's
// cancelled, must leave nothing under the download folder.
//   pureplay-probe --soundcloud-netcheck
func runSoundCloudNetCheck() async -> Int32 {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appending(path: "sc-netcheck-\(UUID().uuidString)")
    try? fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    /// Files (not folders) under root: a staging folder may stay, a partial file may not.
    func leftovers() -> [String] {
        (fm.subpaths(atPath: root.path) ?? []).filter { path in
            var isDir: ObjCBool = false
            return fm.fileExists(atPath: root.appending(path: path).path, isDirectory: &isDir) && !isDir.boolValue
        }
    }

    let downloader = SoundCloudDownloader(client: await soundCloudClientFromEnvironment())
    let page = URL(string: "https://example.com/")!
    let fake = try! JSONDecoder().decode(SoundCloudTrack.self, from: Data(#"{"id":1,"title":"T","user":{"username":"U"}}"#.utf8))

    do {
        _ = try await downloader.save(from: page, track: fake, into: root) { _ in }
        check("html rejected", false)
    } catch SoundCloudError.badResponse {
        check("html rejected", true)
    } catch {
        check("html rejected (got \(error))", false)
    }
    check("nothing left after html", leftovers().isEmpty)

    let task = Task { try await downloader.save(from: page, track: fake, into: root) { _ in } }
    task.cancel()
    check("cancel throws", (try? await task.value) == nil)
    check("nothing left after cancel", leftovers().isEmpty)

    print(failures == 0 ? "All SoundCloud network checks passed." : "\(failures) check(s) failed.")
    return failures == 0 ? 0 : 1
}

// Saves every downloadable original in a link into <folder>/SoundCloud/<Artist>/.
//   SOUNDCLOUD_CLIENT_ID=… SOUNDCLOUD_CLIENT_SECRET=… pureplay-probe --soundcloud-download <link> <folder>
func runSoundCloudDownload(_ input: String, folder: String) async -> Int32 {
    guard let link = SoundCloudLink.normalize(input) else {
        print(SoundCloudError.badLink.localizedDescription)
        return 1
    }
    let client = await soundCloudClientFromEnvironment()
    let downloader = SoundCloudDownloader(client: client)
    let root = URL(fileURLWithPath: folder, isDirectory: true)
    do {
        for track in try await client.resolve(link).tracks {
            print("\(track.artistName) – \(track.displayTitle)")
            do {
                let saved = try await downloader.download(track, into: root) { _ in }
                print("    ✓ \(saved.label)\n    \(saved.url.path)")
            } catch {
                print("    \(error.localizedDescription)")
            }
        }
        return 0
    } catch {
        print(error.localizedDescription)
        return 1
    }
}
