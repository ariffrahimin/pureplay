import CoreAudio
import Foundation

/// Thin wrapper over a Core Audio output device: name, nominal sample rate,
/// and switching the rate so files play without resampling.
public struct OutputDevice: Sendable {
    public let id: AudioDeviceID

    public static func systemDefault() -> OutputDevice? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id
        )
        guard status == noErr, id != kAudioObjectUnknown else { return nil }
        return OutputDevice(id: id)
    }

    public var name: String {
        var address = globalAddress(kAudioObjectPropertyName)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &name) == noErr,
              let value = name?.takeRetainedValue()
        else { return "Unknown device" }
        return value as String
    }

    public var nominalSampleRate: Double? {
        var address = globalAddress(kAudioDevicePropertyNominalSampleRate)
        var rate = Float64(0)
        var size = UInt32(MemoryLayout<Float64>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &rate) == noErr else { return nil }
        return rate
    }

    public var availableSampleRateRanges: [ClosedRange<Double>] {
        var address = globalAddress(kAudioDevicePropertyAvailableNominalSampleRates)
        var size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ranges = [AudioValueRange](
            repeating: AudioValueRange(), count: Int(size) / MemoryLayout<AudioValueRange>.size
        )
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &ranges) == noErr else { return [] }
        return ranges.map { $0.mMinimum...$0.mMaximum }
    }

    public func supports(_ rate: Double) -> Bool {
        availableSampleRateRanges.contains { $0.contains(rate) }
    }

    private static let standardRates: [Double] = [
        44_100, 48_000, 88_200, 96_000, 176_400, 192_000, 352_800, 384_000,
    ]

    /// The device rate that best fits a file: the exact rate if supported, otherwise the
    /// highest supported integer multiple (44.1k -> 88.2k), otherwise the highest rate.
    public func bestRate(for fileRate: Double) -> Double? {
        if supports(fileRate) { return fileRate }
        let supported = Self.standardRates.filter(supports)
        if let multiple = supported.last(where: { $0.truncatingRemainder(dividingBy: fileRate) == 0 }) {
            return multiple
        }
        return supported.last
    }

    /// Sets the nominal rate and waits briefly for the hardware to report it.
    @discardableResult
    public func setNominalSampleRate(_ rate: Double) -> Bool {
        if nominalSampleRate == rate { return true }
        var address = globalAddress(kAudioDevicePropertyNominalSampleRate)
        var value = Float64(rate)
        let status = AudioObjectSetPropertyData(
            id, &address, 0, nil, UInt32(MemoryLayout<Float64>.size), &value
        )
        guard status == noErr else { return false }
        // The change is asynchronous; poll for up to ~1.5 s.
        for _ in 0..<75 {
            if nominalSampleRate == rate { return true }
            Thread.sleep(forTimeInterval: 0.02)
        }
        return nominalSampleRate == rate
    }

    // MARK: - Exclusive access (hog mode)

    /// The process that has the device to itself, if any.
    public var hogModeOwner: pid_t? {
        var address = globalAddress(kAudioDevicePropertyHogMode)
        var pid = pid_t(-1)
        var size = UInt32(MemoryLayout<pid_t>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &pid) == noErr, pid != -1 else { return nil }
        return pid
    }

    /// Takes (or gives back) exclusive use of the device for this process.
    @discardableResult
    public func setHogMode(_ take: Bool) -> Bool {
        let me = ProcessInfo.processInfo.processIdentifier
        guard (hogModeOwner == me) != take else { return true }
        var address = globalAddress(kAudioDevicePropertyHogMode)
        var pid = take ? me : pid_t(-1)
        guard AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<pid_t>.size), &pid) == noErr
        else { return false }
        return (hogModeOwner == me) == take
    }

    // MARK: - Physical formats

    /// The device's output streams.
    public var outputStreams: [AudioStreamID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var streams = [AudioStreamID](repeating: 0, count: Int(size) / MemoryLayout<AudioStreamID>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &streams) == noErr else { return [] }
        return streams
    }

    /// The format the hardware itself runs in (what the DAC receives).
    public static func physicalFormat(of stream: AudioStreamID) -> AudioStreamBasicDescription? {
        var address = streamAddress(kAudioStreamPropertyPhysicalFormat)
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectGetPropertyData(stream, &address, 0, nil, &size, &format) == noErr else { return nil }
        return format
    }

    public static func availablePhysicalFormats(of stream: AudioStreamID) -> [AudioStreamRangedDescription] {
        var address = streamAddress(kAudioStreamPropertyAvailablePhysicalFormats)
        var size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(stream, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var formats = [AudioStreamRangedDescription](
            repeating: AudioStreamRangedDescription(), count: Int(size) / MemoryLayout<AudioStreamRangedDescription>.size
        )
        guard AudioObjectGetPropertyData(stream, &address, 0, nil, &size, &formats) == noErr else { return [] }
        return formats
    }

    /// Sets a stream's physical format and waits briefly for the hardware to report it.
    @discardableResult
    public static func setPhysicalFormat(_ format: AudioStreamBasicDescription, of stream: AudioStreamID) -> Bool {
        if let current = physicalFormat(of: stream), current.sameLayout(as: format) { return true }
        var address = streamAddress(kAudioStreamPropertyPhysicalFormat)
        var value = format
        guard AudioObjectSetPropertyData(
            stream, &address, 0, nil, UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &value
        ) == noErr else { return false }
        for _ in 0..<75 {
            if let current = physicalFormat(of: stream), current.sameLayout(as: format) { return true }
            Thread.sleep(forTimeInterval: 0.02)
        }
        return false
    }

    /// The integer PCM format for a stream at `rate`: the smallest bit depth that holds
    /// `bitDepth` bits, otherwise the deepest one there is. Nil if the stream has none
    /// (some devices only take floating point).
    public static func integerFormat(
        for stream: AudioStreamID, channels: UInt32, rate: Double, bitDepth: Int
    ) -> AudioStreamBasicDescription? {
        let candidates = availablePhysicalFormats(of: stream).compactMap { ranged -> AudioStreamBasicDescription? in
            var format = ranged.mFormat
            guard format.mFormatID == kAudioFormatLinearPCM,
                  format.mFormatFlags & kAudioFormatFlagIsFloat == 0,
                  format.mFormatFlags & kAudioFormatFlagIsNonMixable == 0,
                  format.mChannelsPerFrame == channels,
                  format.mBitsPerChannel >= 16
            else { return nil }
            let range = ranged.mSampleRateRange
            let fits = format.mSampleRate == rate
                || (format.mSampleRate == 0 && range.mMinimum <= rate && rate <= range.mMaximum)
            guard fits else { return nil }
            format.mSampleRate = rate
            return format
        }
        let deepEnough = candidates.filter { Int($0.mBitsPerChannel) >= bitDepth }
        return deepEnough.min { $0.mBitsPerChannel < $1.mBitsPerChannel }
            ?? candidates.max { $0.mBitsPerChannel < $1.mBitsPerChannel }
    }

    private static func streamAddress(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    private func globalAddress(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }
}

extension AudioStreamBasicDescription {
    /// Same sample rate, encoding, bit depth and channel layout.
    func sameLayout(as other: AudioStreamBasicDescription) -> Bool {
        mSampleRate == other.mSampleRate && mFormatID == other.mFormatID && mFormatFlags == other.mFormatFlags
            && mBitsPerChannel == other.mBitsPerChannel && mBytesPerFrame == other.mBytesPerFrame
            && mChannelsPerFrame == other.mChannelsPerFrame
    }

    /// "24-bit integer", "32-bit float".
    public var sampleDescription: String {
        "\(mBitsPerChannel)-bit " + (mFormatFlags & kAudioFormatFlagIsFloat != 0 ? "float" : "integer")
    }
}

/// Exclusive ("hog mode") use of an output device with an integer physical format, so
/// no other app's sound is mixed in and the DAC gets plain integer samples. Remembers
/// what it changed and puts it back on `release()`.
@MainActor
public final class ExclusiveOutput {
    public private(set) var device: OutputDevice?
    /// The physical format the device runs in while held.
    public private(set) var format: AudioStreamBasicDescription?
    private var saved: [(stream: AudioStreamID, format: AudioStreamBasicDescription)] = []

    public init() {}

    public var isHeld: Bool { device != nil }

    /// Takes the device and switches it to an integer format for `bitDepth`-bit audio at
    /// its current rate. Returns false if another app already has the device.
    @discardableResult
    public func acquire(_ target: OutputDevice, bitDepth: Int) -> Bool {
        if let device, device.id != target.id { release() }
        if device == nil {
            guard target.setHogMode(true) else { return false }
            device = target
        }
        guard let rate = target.nominalSampleRate else { return true }
        format = nil
        for stream in target.outputStreams {
            guard let current = OutputDevice.physicalFormat(of: stream) else { continue }
            if !saved.contains(where: { $0.stream == stream }) { saved.append((stream, current)) }
            if let wanted = OutputDevice.integerFormat(
                for: stream, channels: current.mChannelsPerFrame, rate: rate, bitDepth: bitDepth
            ), OutputDevice.setPhysicalFormat(wanted, of: stream) {
                format = wanted
            } else if format == nil {
                format = OutputDevice.physicalFormat(of: stream)
            }
        }
        return true
    }

    /// Restores the formats the device had and gives it back to the system.
    public func release() {
        guard let device else { return }
        for entry in saved {
            var original = entry.format
            // Keep whatever rate the device runs at now; only undo the sample format.
            if let rate = device.nominalSampleRate { original.mSampleRate = rate }
            OutputDevice.setPhysicalFormat(original, of: entry.stream)
        }
        saved = []
        format = nil
        device.setHogMode(false)
        self.device = nil
    }
}
