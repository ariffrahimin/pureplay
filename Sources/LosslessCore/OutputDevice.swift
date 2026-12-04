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

    private func globalAddress(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }
}
