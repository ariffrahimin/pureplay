import AVFoundation
import Foundation

/// Plays tracks through AVAudioEngine.
///
/// With `matchSampleRate` on, the output device is switched to the file's native
/// rate before playback, so a 24/96 FLAC reaches the DAC at 96 kHz instead of
/// being resampled to whatever the system happened to be set to.
///
/// With `gapless` on, the next track (from `nextTrackProvider`) is scheduled on
/// the same player node a few seconds before the current one ends, so the two
/// play back-to-back with no silence. That only works when both files decode to
/// the same format (sample rate and channel count); otherwise the current track
/// finishes normally and the caller loads the next one, which lets the device
/// switch rates in between.
///
/// With `exclusiveMode` on, the output device is taken in hog mode (no other app can
/// play through it) and switched to an integer physical format deep enough for the
/// file, then given back with its original format on `stop()` or `releaseDevice()`.
@MainActor
public final class PlaybackEngine {
    public enum State: Sendable { case stopped, playing, paused }

    public private(set) var state: State = .stopped
    public var matchSampleRate = true
    public var gapless = true
    /// Hog mode with an integer output format. Turning it on or off applies right away.
    public var exclusiveMode = false {
        didSet {
            guard exclusiveMode != oldValue else { return }
            if !exclusiveMode { exclusive.release() }
            reopenOutput()
        }
    }
    public var volume: Float = 1 {
        didSet { engine.mainMixerNode.outputVolume = volume }
    }
    /// Called when the last scheduled track plays to the end.
    public var onFinished: (() -> Void)?
    /// Called when playback runs straight on into a pre-scheduled next track.
    public var onAdvance: ((Track) -> Void)?
    /// Asked near the end of each track for what should follow it.
    public var nextTrackProvider: (() -> Track?)?
    /// Gain in dB for a track (ReplayGain), applied while that track plays. 0 leaves the
    /// samples untouched.
    public var gainProvider: ((Track) -> Float)?
    /// Gain applied to the current track, in dB.
    public private(set) var appliedGain: Float = 0
    /// Sample rate the hardware is running at for the current track.
    public private(set) var outputSampleRate: Double = 0
    /// True while this app has the output device to itself.
    public var isExclusive: Bool { exclusive.isHeld }
    /// The device's physical format while exclusive, e.g. 24-bit integer.
    public var exclusiveFormat: AudioStreamBasicDescription? { exclusive.format }

    /// How long before the end of a track the next one is scheduled.
    public static let lookahead: TimeInterval = 8

    /// One file scheduled on the player node. Segments play back-to-back, so each one
    /// starts on the player's timeline where the previous one ends.
    private struct Segment {
        let track: Track
        let file: AVAudioFile
        let fileStart: AVAudioFramePosition
        let playerStart: AVAudioFramePosition
        var frames: AVAudioFramePosition { file.length - fileStart }
    }

    private var engine = AVAudioEngine()
    private var player = AVAudioPlayerNode()
    /// Volume stage for ReplayGain, bypassed at 0 dB. (A player node's own volume can only
    /// attenuate; ReplayGain sometimes boosts.)
    private var gainUnit = AVAudioUnitEQ(numberOfBands: 1)
    private let exclusive = ExclusiveOutput()
    /// The playing segment first, then at most one prepared next segment.
    private var segments: [Segment] = []
    private var pausedFrame: AVAudioFramePosition = 0
    private var reachedEnd = false
    /// A next track that couldn't be joined gaplessly; not retried until things change.
    private var rejectedNextID: Track.ID?
    /// Bumped whenever scheduled audio is discarded so stale completion callbacks are ignored.
    private var generation = 0
    private var configObserver: NSObjectProtocol?
    private var monitor: Task<Void, Never>?

    public init() {
        rebuildGraph()
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                self?.prepareNextIfNeeded()
            }
        }
    }

    deinit { monitor?.cancel() }

    public var currentTrack: Track? { segments.first?.track }
    /// Whether a next track is already scheduled to follow without a gap.
    public var hasPreparedNext: Bool { segments.count > 1 }

    public var duration: TimeInterval {
        guard let file = segments.first?.file else { return 0 }
        return Double(file.length) / file.processingFormat.sampleRate
    }

    public var fileSampleRate: Double { segments.first?.file.fileFormat.sampleRate ?? 0 }

    public var currentTime: TimeInterval {
        guard let file = segments.first?.file else { return 0 }
        return Double(currentFrame) / file.processingFormat.sampleRate
    }

    /// Position within the current file.
    private var currentFrame: AVAudioFramePosition {
        guard let segment = segments.first else { return 0 }
        if reachedEnd { return segment.file.length }
        if state == .paused { return pausedFrame }
        if let nodeTime = player.lastRenderTime,
           let playerTime = player.playerTime(forNodeTime: nodeTime) {
            let frame = segment.fileStart + playerTime.sampleTime - segment.playerStart
            return max(0, min(frame, segment.file.length))
        }
        return segment.fileStart
    }

    // MARK: - Transport

    public func load(_ track: Track) throws {
        let file = try AVAudioFile(forReading: track.url)
        discardScheduled()
        segments = []
        pausedFrame = 0
        reachedEnd = false
        rejectedNextID = nil
        state = .stopped

        if matchSampleRate, let device = OutputDevice.systemDefault(),
           let target = device.bestRate(for: file.fileFormat.sampleRate) {
            device.setNominalSampleRate(target)
        }
        updateExclusiveAccess(for: track)
        // A fresh engine picks up the device's current hardware format.
        rebuildGraph()
        connect(file)
        append(track, file, from: 0)
        refreshGain()
    }

    /// Re-reads the current track's gain from `gainProvider` (e.g. after a setting changed
    /// or its loudness was measured).
    public func refreshGain() {
        let gain = segments.first.flatMap { gainProvider?($0.track) } ?? 0
        let clamped = max(-96, min(24, gain))
        appliedGain = clamped
        gainUnit.globalGain = clamped
        gainUnit.bypass = clamped == 0
    }

    public func play() {
        guard let segment = segments.first else { return }
        if reachedEnd { restart(segment, at: 0, resume: false) }
        if exclusiveMode, !exclusive.isHeld { reopenOutput() }
        if !engine.isRunning {
            do { try engine.start() } catch {
                NSLog("PurePlay: engine failed to start: \(error)")
                return
            }
        }
        player.play()
        state = .playing
    }

    public func pause() {
        guard state == .playing else { return }
        pausedFrame = currentFrame
        player.pause()
        state = .paused
    }

    public func stop() {
        discardScheduled()
        engine.stop()
        exclusive.release()
        segments = []
        pausedFrame = 0
        reachedEnd = false
        state = .stopped
    }

    public func seek(to time: TimeInterval) {
        guard let segment = segments.first else { return }
        let rate = segment.file.processingFormat.sampleRate
        let lastFrame = max(0, segment.file.length - 1)
        let frame = max(0, min(AVAudioFramePosition(time * rate), lastFrame))
        restart(segment, at: frame, resume: state == .playing)
    }

    /// Call when the answer from `nextTrackProvider` may have changed (queue edited,
    /// repeat mode changed). If a different track was already scheduled, it's dropped.
    public func refreshNext() {
        rejectedNextID = nil
        guard segments.count > 1 else { return }
        if nextTrackProvider?()?.id == segments[1].track.id { return }
        restart(segments[0], at: currentFrame, resume: state == .playing)
    }

    // MARK: - Scheduling

    /// Throws away everything scheduled and plays `segment`'s file from `frame`.
    private func restart(_ segment: Segment, at frame: AVAudioFramePosition, resume: Bool) {
        discardScheduled()
        segments = []
        reachedEnd = false
        rejectedNextID = nil
        pausedFrame = frame
        append(segment.track, segment.file, from: frame)
        if resume { player.play() }
    }

    private func append(_ track: Track, _ file: AVAudioFile, from frame: AVAudioFramePosition) {
        let remaining = file.length - frame
        guard remaining > 0 else { return }
        let playerStart = segments.last.map { $0.playerStart + $0.frames } ?? 0
        segments.append(Segment(track: track, file: file, fileStart: frame, playerStart: playerStart))

        let token = generation
        player.scheduleSegment(
            file, startingFrame: frame, frameCount: AVAudioFrameCount(remaining), at: nil,
            completionCallbackType: .dataPlayedBack
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.generation == token else { return }
                self.segmentFinished()
            }
        }
    }

    private func segmentFinished() {
        guard !segments.isEmpty else { return }
        if segments.count > 1 {
            segments.removeFirst()
            refreshGain()
            onAdvance?(segments[0].track)
        } else {
            reachedEnd = true
            state = .stopped
            onFinished?()
        }
    }

    private func prepareNextIfNeeded() {
        guard gapless, state == .playing, !reachedEnd, segments.count == 1,
              let current = segments.first
        else { return }
        let remaining = Double(current.file.length - currentFrame) / current.file.processingFormat.sampleRate
        guard remaining <= Self.lookahead,
              let next = nextTrackProvider?(),
              next.id != rejectedNextID
        else { return }

        // The player node is connected with the current file's format; a file only
        // joins gaplessly if it decodes to exactly that format.
        // In exclusive mode the device's integer format must also be deep enough.
        let depthFits = exclusive.format.map { Int($0.mBitsPerChannel) >= (next.bitDepth ?? 24) } ?? true
        guard depthFits,
              let file = try? AVAudioFile(forReading: next.url),
              file.processingFormat == current.file.processingFormat
        else {
            rejectedNextID = next.id
            return
        }
        append(next, file, from: 0)
    }

    private func discardScheduled() {
        generation += 1
        player.stop()
    }

    // MARK: - Graph

    private func rebuildGraph() {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        engine.stop()

        engine = AVAudioEngine()
        player = AVAudioPlayerNode()
        gainUnit = AVAudioUnitEQ(numberOfBands: 1)
        gainUnit.bands[0].bypass = true
        gainUnit.globalGain = appliedGain
        gainUnit.bypass = appliedGain == 0
        engine.attach(player)
        engine.attach(gainUnit)
        engine.mainMixerNode.outputVolume = volume

        // Fires when the output device changes (headphones plugged in, rate changed elsewhere…).
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, (note.object as AnyObject?) === self.engine else { return }
                self.recoverFromConfigurationChange()
            }
        }
    }

    private func connect(_ file: AVAudioFile) {
        engine.connect(player, to: gainUnit, format: file.processingFormat)
        engine.connect(gainUnit, to: engine.mainMixerNode, format: file.processingFormat)
        outputSampleRate = engine.outputNode.outputFormat(forBus: 0).sampleRate
    }

    /// Gives the output device back (end of the queue, quitting) without unloading the track.
    /// Playing again takes it back.
    public func releaseDevice() {
        exclusive.release()
    }

    /// Takes the default output device exclusively for this track, or lets it go when
    /// exclusive mode is off.
    private func updateExclusiveAccess(for track: Track) {
        guard exclusiveMode, let device = OutputDevice.systemDefault() else {
            exclusive.release()
            return
        }
        if !exclusive.acquire(device, bitDepth: track.bitDepth ?? 24) {
            NSLog("PurePlay: another app has exclusive use of \(device.name)")
        }
    }

    /// Rebuilds the graph against the device as it is now, keeping the position.
    private func reopenOutput() {
        guard let segment = segments.first else { return }
        if exclusiveMode, !reachedEnd { updateExclusiveAccess(for: segment.track) }
        recoverFromConfigurationChange()
    }

    private func recoverFromConfigurationChange() {
        guard let segment = segments.first, !reachedEnd else { return }
        // The default device changed (headphones unplugged…): follow it.
        if exclusiveMode, let held = exclusive.device, held.id != OutputDevice.systemDefault()?.id {
            updateExclusiveAccess(for: segment.track)
        }
        let resumeFrame = currentFrame
        let wasPlaying = state == .playing
        generation += 1
        rebuildGraph()
        connect(segment.file)
        restart(segment, at: resumeFrame, resume: false)
        if wasPlaying { play() }
    }
}
