// Command-line companion: prints what the player sees in a file, and can
// play it headlessly to check decoding, timing and sample-rate switching.
//
//   lossless-probe <file> [--play SECONDS] [--volume 0..1] [--seek SECONDS] [--no-match]
//                         [--next FILE] [--no-gapless]
//
// --next queues a second file to test the transition: with gapless on and a
// matching format it should advance without the engine stopping.

import Foundation
import LosslessCore

var args = Array(CommandLine.arguments.dropFirst())
guard let path = args.first, !path.hasPrefix("-") else {
    print("usage: lossless-probe <file> [--play SECONDS] [--volume 0..1] [--seek SECONDS] [--no-match] [--next FILE] [--no-gapless]")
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
