// Command-line companion: prints what the player sees in a file, and can
// play it headlessly to check decoding, timing and sample-rate switching.
//
//   pureplay-probe <file> [--play SECONDS] [--volume 0..1] [--seek SECONDS] [--no-match]
//                         [--next FILE] [--no-gapless]
//   pureplay-probe --formats   (output device's physical formats, read-only)
//
// --next queues a second file to test the transition: with gapless on and a
// matching format it should advance without the engine stopping.

import Foundation
import PurePlayCore

var args = Array(CommandLine.arguments.dropFirst())

/// Wraps a reader to count how much a parse actually fetched (what Drive range requests would cost).
final class CountingReader: ByteReader, @unchecked Sendable {
    let base: ByteReader
    private let lock = NSLock()
    private(set) var requests = 0
    private(set) var bytes = 0
    init(_ base: ByteReader) { self.base = base }
    func read(offset: UInt64, length: Int) async throws -> Data {
        let data = try await base.read(offset: offset, length: length)
        lock.withLock { requests += 1; bytes += data.count }
        return data
    }
}

if args.first == "--soundcloud-selftest" {
    exit(await runSoundCloudSelfTest())
}

// Looks up a SoundCloud link with your own app credentials and shows whether each track has
// a downloadable original.
//   SOUNDCLOUD_CLIENT_ID=… SOUNDCLOUD_CLIENT_SECRET=… pureplay-probe --soundcloud-resolve <link>
if args.first == "--soundcloud-download", args.count >= 3 {
    exit(await runSoundCloudDownload(args[1], folder: args[2]))
}

if args.first == "--soundcloud-netcheck" {
    exit(await runSoundCloudNetCheck())
}

if args.first == "--soundcloud-resolve", args.count >= 2 {
    exit(await runSoundCloudResolve(args[1]))
}

// Exercises the Google sign-in plumbing without an account: plays the browser's part by
// sending the redirect to PurePlay's loopback server, then lets the token exchange fail
// against Google with a dummy client.
if args.first == "--oauth-selftest" {
    let auth = GoogleAuth()
    await auth.configure(GoogleOAuthConfig(clientID: "selftest.apps.googleusercontent.com", clientSecret: "selftest"))
    do {
        try await auth.signIn { url in
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let q = Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
            print("Auth URL:   \(url.host() ?? "") scope=\(q["scope"] ?? "-") pkce=\(q["code_challenge_method"] ?? "-") access_type=\(q["access_type"] ?? "-")")
            print("Redirect:   \(q["redirect_uri"] ?? "-")")
            var redirect = URLComponents(string: q["redirect_uri"] ?? "")!
            redirect.queryItems = [URLQueryItem(name: "code", value: "fake-code"), URLQueryItem(name: "state", value: q["state"])]
            let target = redirect.url!
            _ = Task {
                let (data, response) = try await URLSession.shared.data(from: target)
                let html = String(decoding: data, as: UTF8.self)
                let title = html.range(of: "<h1>").flatMap { start in
                    html.range(of: "</h1>").map { String(html[start.upperBound..<$0.lowerBound]) }
                } ?? "?"
                print("Loopback:   HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0) \"\(title)\"")
            }
        }
        print("Token:      unexpected success")
    } catch {
        print("Token:      \(error.localizedDescription)")
    }
    exit(0)
}
// Measures loudness (EBU R128) and prints the ReplayGain 2.0 gain for each file, plus the
// album gain for all of them together.
//   pureplay-probe --loudness <file>...
if args.first == "--loudness", args.count >= 2 {
    var all: [LoudnessAnalysis] = []
    for path in args.dropFirst() {
        let url = URL(fileURLWithPath: path)
        let start = Date()
        do {
            let analysis = try LoudnessAnalyzer.analyze(url: url)
            all.append(analysis)
            let lufs = analysis.loudness.map { String(format: "%.2f LUFS", $0) } ?? "silent"
            let gain = analysis.gain.map { String(format: "%+.2f dB", $0) } ?? "-"
            print("\(url.lastPathComponent): \(lufs), gain \(gain), peak \(String(format: "%.4f", analysis.peak)) (\(String(format: "%.2f", Date().timeIntervalSince(start))) s)")
        } catch {
            print("\(url.lastPathComponent): can't analyse (\(error))")
        }
    }
    if all.count > 1, let album = LoudnessAnalysis.integratedLoudness(of: all) {
        print(String(format: "Album: %.2f LUFS, gain %+.2f dB", album, LoudnessAnalysis.referenceLoudness - album))
    }
    exit(0)
}

// Looks up the online album cover PurePlay would show on Discord.
//   pureplay-probe --cover "Artist" "Album"
if args.first == "--cover", args.count >= 3 {
    let url = await CoverArtLookup.shared.coverURL(artist: args[1], album: args[2])
    print(url?.absoluteString ?? "No matching cover found.")
    exit(0)
}

// Sets a test "Listening to" activity on Discord, holds it, then clears it.
//   pureplay-probe --discord <application-id> [seconds]
if args.first == "--discord", args.count >= 2 {
    let rpc = DiscordRPC()
    let seconds = args.count >= 3 ? Double(args[2]) ?? 15 : 15
    let start = Date()
    let activity = DiscordActivity(
        details: "Morning Light", state: "Aurora Lane",
        largeImage: "pureplay", largeText: "Sample Session · FLAC · 24-bit · 48 kHz",
        start: start, end: start.addingTimeInterval(204)
    )
    do {
        let user = try await rpc.setActivity(activity, clientID: args[1])
        print("Connected as \(user.isEmpty ? "?" : user); showing a test activity for \(Int(seconds)) s…")
        try await Task.sleep(for: .seconds(seconds))
        try await rpc.setActivity(nil, clientID: args[1])
        print("Cleared.")
    } catch {
        print("Discord: \(error.localizedDescription)")
    }
    exit(0)
}

// Read-only: lists the default output device's physical formats and which integer format
// exclusive mode would pick for each common bit depth. Doesn't take the device.
if args.first == "--formats" {
    guard let device = OutputDevice.systemDefault() else { print("No output device"); exit(1) }
    let rate = device.nominalSampleRate ?? 0
    print("\(device.name) @ \(rate) Hz, hog owner: \(device.hogModeOwner.map(String.init) ?? "none")")
    for stream in device.outputStreams {
        guard let current = OutputDevice.physicalFormat(of: stream) else { continue }
        print("stream \(stream): now \(current.sampleDescription), \(current.mChannelsPerFrame) ch @ \(current.mSampleRate)")
        let formats = OutputDevice.availablePhysicalFormats(of: stream)
        let lines = Set(formats.map {
            "  \($0.mFormat.sampleDescription), \($0.mFormat.mChannelsPerFrame) ch, \(Int($0.mSampleRateRange.mMinimum))–\(Int($0.mSampleRateRange.mMaximum)) Hz"
        })
        lines.sorted().forEach { print($0) }
        for depth in [16, 24, 32] {
            let pick = OutputDevice.integerFormat(for: stream, channels: current.mChannelsPerFrame, rate: rate, bitDepth: depth)
            print("  \(depth)-bit file -> \(pick?.sampleDescription ?? "no integer format")")
        }
    }
    exit(0)
}

guard let path = args.first, !path.hasPrefix("-") else {
    print("usage: pureplay-probe <file> [--play SECONDS] [--volume 0..1] [--seek SECONDS] [--no-match] [--next FILE] [--no-gapless]")
    exit(1)
}
args.removeFirst()

func option(_ name: String) -> Double? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return Double(args[i + 1])
}

let url = URL(fileURLWithPath: path)
guard let track = await TrackLoader.load(url: url) else {
    print("Cannot open \(path) — not a format Core Audio can decode.")
    exit(2)
}

print("File:     \(url.lastPathComponent)")
print("Title:    \(track.title)")
print("Artist:   \(track.artist)")
print("Album:    \(track.album)")
print("Track:    \(track.trackNumber.map(String.init) ?? "-")")
print("Format:   \(track.formatDescription)\(track.isLossless ? " (lossless)" : "")")
print(String(format: "Duration: %.2f s", track.duration))
print("Artwork:  \(track.artwork.map { "\($0.count) bytes" } ?? "none")")

let device = OutputDevice.systemDefault()
let originalRate = device?.nominalSampleRate
if let device {
    let ranges = device.availableSampleRateRanges.map { $0.lowerBound == $0.upperBound
        ? Track.kHz($0.lowerBound) : "\(Track.kHz($0.lowerBound))–\(Track.kHz($0.upperBound))" }
    print("Output:   \(device.name) @ \(Track.kHz(originalRate ?? 0)) kHz (supports \(ranges.joined(separator: ", ")) kHz)")
    if let best = device.bestRate(for: track.sampleRate) {
        print("Best rate for this file: \(Track.kHz(best)) kHz")
    }
}

if args.contains("--ranged"), track.codec == "FLAC" {
    let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
    for withArt in [false, true] {
        let counter = CountingReader(FileByteReader(url: url))
        let info = try await FLACParser.parse(reader: counter, includePicture: withArt)
        print("Range read \(withArt ? "with artwork   " : "without artwork"): \(counter.requests) request(s), "
              + "\(counter.bytes) of \(size) bytes; title \"\(info.tag("TITLE") ?? "-")\", "
              + "\(info.bitsPerSample)-bit/\(Track.kHz(Double(info.sampleRate))) kHz, art \(info.picture?.count ?? 0) bytes")
    }
}

if let seconds = option("--play") {
    let volume = Float(option("--volume") ?? 1)
    let seekTo = option("--seek")
    let match = !args.contains("--no-match")
    var nextTrack: Track?
    if let i = args.firstIndex(of: "--next"), i + 1 < args.count {
        nextTrack = await TrackLoader.load(url: URL(fileURLWithPath: args[i + 1]))
        if let nextTrack { print("Next:     \(nextTrack.title) (\(nextTrack.shortFormat))") }
    }
    let gapless = !args.contains("--no-gapless")

    let engine = await MainActor.run { () -> PlaybackEngine in
        let engine = PlaybackEngine()
        engine.matchSampleRate = match
        engine.gapless = gapless
        engine.volume = volume
        engine.onFinished = { print("-> finished (engine stopped)") }
        engine.onAdvance = { print("-> advanced gaplessly to \($0.title)") }
        var handedOut = false
        engine.nextTrackProvider = {
            guard !handedOut, let nextTrack else { return nil }
            if engine.currentTrack?.id == nextTrack.id { handedOut = true; return nil }
            return nextTrack
        }
        return engine
    }
    do {
        try await MainActor.run {
            try engine.load(track)
            engine.play()
            print("Playing:  file \(Track.kHz(engine.fileSampleRate)) kHz -> hardware \(Track.kHz(engine.outputSampleRate)) kHz")
        }
    } catch {
        print("Playback failed: \(error)")
        exit(3)
    }

    let start = Date()
    var seeked = false
    while Date().timeIntervalSince(start) < seconds {
        try await Task.sleep(for: .milliseconds(500))
        let elapsed = Date().timeIntervalSince(start)
        if let seekTo, !seeked, elapsed >= seconds / 2 {
            seeked = true
            await MainActor.run { engine.seek(to: seekTo) }
            print(String(format: "  seek to %.2f s", seekTo))
        }
        let (position, title, prepared) = await MainActor.run {
            (engine.currentTime, engine.currentTrack?.title ?? "-", engine.hasPreparedNext)
        }
        print(String(format: "  wall %.2f s  position %6.2f s  %@%@", elapsed, position, title,
                     prepared ? "  [next prepared]" : ""))
    }
    await MainActor.run { engine.stop() }

    if match, let device, let originalRate, device.nominalSampleRate != originalRate {
        device.setNominalSampleRate(originalRate)
        print("Restored output to \(Track.kHz(originalRate)) kHz")
    }
}
