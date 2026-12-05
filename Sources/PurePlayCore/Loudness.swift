import AVFoundation
import Foundation

/// ReplayGain values stored in a file's tags (REPLAYGAIN_TRACK_GAIN and friends).
public struct ReplayGainTags: Codable, Sendable, Equatable {
    public var trackGain: Double?
    public var trackPeak: Double?
    public var albumGain: Double?
    public var albumPeak: Double?

    public init(trackGain: Double? = nil, trackPeak: Double? = nil, albumGain: Double? = nil, albumPeak: Double? = nil) {
        self.trackGain = trackGain
        self.trackPeak = trackPeak
        self.albumGain = albumGain
        self.albumPeak = albumPeak
    }

    public var isEmpty: Bool { trackGain == nil && albumGain == nil }

    /// Builds tags from key/value pairs, e.g. ("REPLAYGAIN_TRACK_GAIN", "-6.52 dB").
    public init?(values: [String: String]) {
        func value(_ key: String) -> Double? {
            guard let raw = values.first(where: { $0.key.caseInsensitiveCompare(key) == .orderedSame })?.value else { return nil }
            return Self.parse(raw)
        }
        self.init(
            trackGain: value("REPLAYGAIN_TRACK_GAIN"), trackPeak: value("REPLAYGAIN_TRACK_PEAK"),
            albumGain: value("REPLAYGAIN_ALBUM_GAIN"), albumPeak: value("REPLAYGAIN_ALBUM_PEAK")
        )
        if isEmpty { return nil }
    }

    /// "-6.52 dB", "+1.2 dB", "0.988" -> Double.
    static func parse(_ raw: String) -> Double? {
        let cleaned = raw
            .replacingOccurrences(of: "\u{2212}", with: "-")
            .replacingOccurrences(of: "dB", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: ",", with: ".")
            .trimmingCharacters(in: .whitespaces)
        guard let value = Double(cleaned), value.isFinite else { return nil }
        return value
    }
}

/// Loudness of a track measured the EBU R128 / ITU-R BS.1770 way (the method ReplayGain 2.0
/// uses), kept as a histogram of gating-block loudness so tracks can be combined into an
/// album measurement.
public struct LoudnessAnalysis: Codable, Sendable, Equatable {
    /// Number of 400 ms gating blocks per 0.1 LU bin; bin `b` is centred on
    /// `-70 + (b + 0.5) / 10` LUFS. Only blocks above the -70 LUFS absolute gate are kept.
    public var histogram: [Int: Int]
    /// Highest absolute sample value (1.0 = full scale).
    public var peak: Double

    public init(histogram: [Int: Int], peak: Double) {
        self.histogram = histogram
        self.peak = peak
    }

    /// ReplayGain 2.0 reference level.
    public static let referenceLoudness = -18.0

    static let floor = -70.0
    static let binWidth = 0.1
    static let binCount = 800 // up to +10 LUFS

    /// Integrated loudness in LUFS, or nil for silence.
    public var loudness: Double? { Self.integratedLoudness(of: [self]) }

    /// Gain (dB) that brings this track to the ReplayGain 2.0 reference.
    public var gain: Double? { loudness.map { Self.referenceLoudness - $0 } }

    /// Loudness of several tracks played as one programme (album gain).
    public static func integratedLoudness(of analyses: [LoudnessAnalysis]) -> Double? {
        var merged: [Int: Int] = [:]
        for analysis in analyses {
            for (bin, count) in analysis.histogram { merged[bin, default: 0] += count }
        }
        func mean(_ bins: [(Int, Int)]) -> Double? {
            var energy = 0.0, blocks = 0
            for (bin, count) in bins {
                energy += Self.energy(ofBin: bin) * Double(count)
                blocks += count
            }
            return blocks > 0 ? -0.691 + 10 * log10(energy / Double(blocks)) : nil
        }
        // Absolute gate already applied; now the relative gate, 10 LU below the ungated mean.
        guard let ungated = mean(merged.map { ($0.key, $0.value) }) else { return nil }
        let threshold = ungated - 10
        return mean(merged.filter { Self.centre(ofBin: $0.key) >= threshold }.map { ($0.key, $0.value) })
    }

    static func centre(ofBin bin: Int) -> Double { floor + (Double(bin) + 0.5) * binWidth }
    static func energy(ofBin bin: Int) -> Double { pow(10, (centre(ofBin: bin) + 0.691) / 10) }
}

public enum LoudnessAnalyzerError: Error {
    case unreadable
}

/// Decodes a file and measures its loudness. CPU-bound; call it off the main thread.
public enum LoudnessAnalyzer {
    public static func analyze(url: URL) throws -> LoudnessAnalysis {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = file.processingFormat
        let channels = Int(format.channelCount)
        let sampleRate = format.sampleRate
        guard channels > 0, sampleRate > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1 << 16)
        else { throw LoudnessAnalyzerError.unreadable }

        // BS.1770 channel weights: surrounds count 1.41x, LFE not at all (5.1 order L R C LFE Ls Rs).
        let weights: [Double] = channels == 6 ? [1, 1, 1, 0, 1.41, 1.41] : Array(repeating: 1, count: channels)
        var filters = Array(repeating: KWeighting(sampleRate: sampleRate), count: channels)

        // Energy per 100 ms step; a 400 ms gating block is four consecutive steps (75% overlap).
        let step = max(1, Int((sampleRate * 0.1).rounded()))
        var steps: [Double] = []
        steps.reserveCapacity(Int(file.length) / step + 1)
        var energy = 0.0, inStep = 0
        var peak: Float = 0

        while file.framePosition < file.length {
            try file.read(into: buffer, frameCount: buffer.frameCapacity)
            let frames = Int(buffer.frameLength)
            guard frames > 0, let data = buffer.floatChannelData else { break }
            var start = 0
            while start < frames {
                let count = min(step - inStep, frames - start)
                for channel in 0..<channels where weights[channel] > 0 {
                    let samples = data[channel]
                    var sum = 0.0
                    var filter = filters[channel]
                    for i in start..<(start + count) {
                        let x = samples[i]
                        peak = max(peak, abs(x))
                        let y = filter.process(Double(x))
                        sum += y * y
                    }
                    filters[channel] = filter
                    energy += sum * weights[channel]
                }
                inStep += count
                start += count
                if inStep == step {
                    steps.append(energy)
                    energy = 0
                    inStep = 0
                }
            }
        }

        var histogram: [Int: Int] = [:]
        func add(blockEnergy: Double, samples: Int) {
            let meanSquare = blockEnergy / Double(samples)
            guard meanSquare > 0 else { return }
            let loudness = -0.691 + 10 * log10(meanSquare)
            guard loudness >= LoudnessAnalysis.floor else { return }
            let bin = min(LoudnessAnalysis.binCount - 1, Int((loudness - LoudnessAnalysis.floor) / LoudnessAnalysis.binWidth))
            histogram[bin, default: 0] += 1
        }
        if steps.count >= 4 {
            var window = steps[0] + steps[1] + steps[2]
            for index in 3..<steps.count {
                window += steps[index]
                add(blockEnergy: window, samples: 4 * step)
                window -= steps[index - 3]
            }
        } else if !steps.isEmpty || inStep > 0 {
            // Shorter than one gating block: measure it as a whole.
            add(blockEnergy: steps.reduce(energy, +), samples: steps.count * step + inStep)
        }
        return LoudnessAnalysis(histogram: histogram, peak: Double(peak))
    }
}

/// BS.1770 K-weighting: a high shelf (head effects) followed by a high-pass (RLB curve),
/// with coefficients computed for any sample rate.
struct KWeighting {
    private var shelf: Biquad
    private var highPass: Biquad

    init(sampleRate: Double) {
        do {
            let f0 = 1681.974450955533, gain = 3.999843853973347, q = 0.7071752369554196
            let k = tan(.pi * f0 / sampleRate)
            let vh = pow(10, gain / 20)
            let vb = pow(vh, 0.4996667741545416)
            let a0 = 1 + k / q + k * k
            shelf = Biquad(
                b0: (vh + vb * k / q + k * k) / a0, b1: 2 * (k * k - vh) / a0, b2: (vh - vb * k / q + k * k) / a0,
                a1: 2 * (k * k - 1) / a0, a2: (1 - k / q + k * k) / a0
            )
        }
        do {
            let f0 = 38.13547087602444, q = 0.5003270373238773
            let k = tan(.pi * f0 / sampleRate)
            let a0 = 1 + k / q + k * k
            highPass = Biquad(b0: 1, b1: -2, b2: 1, a1: 2 * (k * k - 1) / a0, a2: (1 - k / q + k * k) / a0)
        }
    }

    @inline(__always)
    mutating func process(_ x: Double) -> Double {
        highPass.process(shelf.process(x))
    }
}

struct Biquad {
    let b0, b1, b2, a1, a2: Double
    private var z1 = 0.0, z2 = 0.0

    init(b0: Double, b1: Double, b2: Double, a1: Double, a2: Double) {
        self.b0 = b0; self.b1 = b1; self.b2 = b2; self.a1 = a1; self.a2 = a2
    }

    /// Transposed direct form II.
    @inline(__always)
    mutating func process(_ x: Double) -> Double {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }
}

/// Remembers loudness measurements on disk, keyed by file path, size and modification date,
/// so each file is analysed once.
public actor LoudnessStore {
    public static let shared = LoudnessStore()

    private var entries: [String: LoudnessAnalysis] = [:]
    private var running: [String: Task<LoudnessAnalysis?, Never>] = [:]
    private var loaded = false
    private var saveTask: Task<Void, Never>?

    private let fileURL: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PurePlay", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("loudness.json")
    }()

    public init() {}

    /// The stored measurement, if the file hasn't changed since it was taken.
    public func cached(for url: URL) -> LoudnessAnalysis? {
        loadIfNeeded()
        guard let key = Self.key(for: url) else { return nil }
        return entries[key]
    }

    /// The measurement, analysing the file first if needed. Nil if it can't be decoded.
    public func analysis(for url: URL, priority: TaskPriority = .utility) async -> LoudnessAnalysis? {
        loadIfNeeded()
        guard let key = Self.key(for: url) else { return nil }
        if let entry = entries[key] { return entry }
        if let task = running[key] { return await task.value }
        let task = Task.detached(priority: priority) { try? LoudnessAnalyzer.analyze(url: url) }
        running[key] = task
        let result = await task.value
        running[key] = nil
        if let result {
            entries[key] = result
            scheduleSave()
        }
        return result
    }

    private static func key(for url: URL) -> String? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = values.fileSize
        else { return nil }
        let modified = values.contentModificationDate?.timeIntervalSince1970 ?? 0
        return "\(url.path)|\(size)|\(Int(modified))"
    }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        if let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode([String: LoudnessAnalysis].self, from: data) {
            entries = saved
        }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            save()
        }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
