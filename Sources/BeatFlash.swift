import SwiftUI
import CoreAudio
import Accelerate

private final class BeatInput: @unchecked Sendable {
    var detector: BeatDetector?
    var spectrum: SpectrumAnalyzer?
    var beatRevision: UInt64 = 0
    var spectrumRevision: UInt64 = 0
}

private final class BeatDetector {
    private let cutoffs: [Float] = [90, 180, 360, 720, 1440, 2880]
    private var filters = [Float](repeating: 0, count: 6)
    private var coefficients = [Float](repeating: 0, count: 6)
    private var energies = [Float](repeating: 0, count: 6)
    private var levels = [Float](repeating: 0, count: 6)
    private var changes = [Float](repeating: 0, count: 6)
    private var averages = [Float](repeating: 0, count: 6)
    private(set) var selected = 0
    private var configuredRate = 0.0
    private var windowSamples = 1
    private var calibrationWindows = 0
    private(set) var locked = false
    private var baseline: Float = 0
    private var previous: Float = 0
    private var samples = 0
    private var cooldown = 0
    private var peak: Float = 0
    private var floorLevel: Float = 0
    private var envelope: Float = 0

    func update(level: Float) -> Double? {
        let onset = cooldown == 0 && level > 0.0025 && level > baseline * 1.45 && level > previous * 1.20
        if onset {
            peak = level
            floorLevel = baseline * 0.8
            cooldown = 23
        }
        cooldown = max(0, cooldown - 1)
        previous = level
        baseline += 0.03 * (level - baseline)
        guard peak > 0 else { return nil }
        peak = max(peak, level)
        let relative = max(0, level - floorLevel) / max(0.0025, peak - floorLevel)
        envelope = onset ? 1 : envelope + (relative - envelope) * 0.46
        if envelope < 0.055 {
            peak = 0
            envelope = 0
        }
        return Double(envelope)
    }

    func processSample(_ sample: Float, rate: Double) -> Double? {
        if configuredRate != rate {
            configuredRate = rate
            windowSamples = max(1, Int(rate * 0.008))
            coefficients = cutoffs.map { Float(1 - exp(-2 * Double.pi * Double($0) / rate)) }
        }
        if locked {
            let upper = selected
            let lower = upper - 1
            filters[upper] += coefficients[upper] * (sample - filters[upper])
            if lower >= 0 { filters[lower] += coefficients[lower] * (sample - filters[lower]) }
            let value = filters[upper] - (lower >= 0 ? filters[lower] : 0)
            energies[upper] += value * value
            samples += 1
            guard samples >= windowSamples else { return nil }
            let level = sqrt(energies[upper] / Float(samples))
            samples = 0
            energies[upper] = 0
            return update(level: level)
        }
        var previousLow: Float = 0
        for band in filters.indices {
            filters[band] += coefficients[band] * (sample - filters[band])
            let value = filters[band] - previousLow
            previousLow = filters[band]
            energies[band] += value * value
        }
        samples += 1
        guard samples >= windowSamples else { return nil }
        var best = 0
        for band in energies.indices {
            let level = sqrt(energies[band] / Float(samples))
            let rise = max(0, level - levels[band])
            changes[band] += rise
            averages[band] += 0.03 * (level - averages[band])
            levels[band] = level
            energies[band] = 0
            if changes[band] > changes[best] { best = band }
        }
        samples = 0
        calibrationWindows += 1
        guard calibrationWindows >= 75, changes[best] > 0.003 else { return nil }
        selected = best
        locked = true
        baseline = averages[best]
        previous = levels[best]
        return update(level: levels[selected])
    }

    func process(_ data: UnsafePointer<AudioBufferList>, rate: Double) -> (offset: Double, strength: Double)? {
        let buffer = data.pointee.mBuffers
        guard let raw = buffer.mData, rate > 0 else { return nil }
        let channels = max(1, Int(buffer.mNumberChannels))
        let values = raw.assumingMemoryBound(to: Float.self)
        let count = Int(buffer.mDataByteSize) / 4
        var pulse: (offset: Double, strength: Double)?
        for index in stride(from: 0, to: count, by: channels) {
            if let strength = processSample(values[index], rate: rate) {
                pulse = (Double(index / channels) / rate, strength)
            }
        }
        return pulse
    }
}

@MainActor @Observable final class BeatFlash {
    static let shared = BeatFlash()
    private let queue = DispatchQueue(label: "local.flowflow.beat")
    private var tap = AudioObjectID(0)
    private var device = AudioObjectID(0)
    private var io: AudioDeviceIOProcID?
    private(set) var hasPulse = false
    @ObservationIgnored private var pulse = Date.distantPast
    @ObservationIgnored private var strengthValue = 0.0
    @ObservationIgnored private var previousStrength = 0.0
    private var songID: String?
    private var beatRevision: UInt64 = 0
    private var spectrumRevision: UInt64 = 0
    private let inputState = BeatInput()
    private var beatEnabled = false
    private var spectrumEnabled = false
    private var spectrumFPS = AnimationFrameRate.clamped(
        UserDefaults.standard.object(forKey: "animation.targetFPS") as? Double ?? AnimationFrameRate.defaultValue
    )
    private var reportedBeat = false
    private var reportedSpectrum = false

    func beginLyrics(song: String) {
        guard tap != 0, beatEnabled, songID != song else { return }
        songID = song
        beatRevision &+= 1
        queue.async { [inputState, beatRevision] in
            inputState.beatRevision = beatRevision
            inputState.detector = BeatDetector()
        }
        pulse = .distantPast
        strengthValue = 0
        previousStrength = 0
        hasPulse = false
    }

    func strength(at date: Date) -> Double {
        date < pulse ? previousStrength : strengthValue
    }

    func setTargetFPS(_ fps: Double) {
        let rate = AnimationFrameRate.clamped(fps)
        guard rate != spectrumFPS else { return }
        spectrumFPS = rate
        queue.async { [inputState] in inputState.spectrum?.setUpdateRate(rate) }
    }

    func configure(beat: Bool, spectrum: Bool) {
        if beat == beatEnabled && spectrum == spectrumEnabled && (tap != 0 || (!beat && !spectrum)) { return }
        let startSpectrum = spectrum && (!spectrumEnabled || tap == 0)
        if beatEnabled && !beat {
            beatRevision &+= 1
            songID = nil
            hasPulse = false
            strengthValue = 0
            previousStrength = 0
            pulse = .distantPast
            queue.async { [inputState] in inputState.detector = nil }
        }
        if spectrumEnabled && !spectrum {
            spectrumRevision &+= 1
            queue.async { [inputState] in inputState.spectrum = nil }
            AudioSpectrum.shared.reset()
        }
        beatEnabled = beat
        spectrumEnabled = spectrum
        if beat || spectrum {
            if tap == 0 { start() }
            if tap != 0 && startSpectrum {
                let rate = sampleRate
                let fps = spectrumFPS
                spectrumRevision &+= 1
                queue.async { [inputState, spectrumRevision] in
                    inputState.spectrumRevision = spectrumRevision
                    inputState.spectrum = SpectrumAnalyzer(rate: rate, fps: fps)
                }
            }
        } else if tap != 0 {
            stop()
        }
    }

    private var sampleRate = 0.0

    private func stop() {
        if let io {
            AudioDeviceStop(device, io)
            AudioDeviceDestroyIOProcID(device, io)
        }
        if device != 0 { AudioHardwareDestroyAggregateDevice(device) }
        if tap != 0 { AudioHardwareDestroyProcessTap(tap) }
        io = nil
        beatRevision &+= 1
        spectrumRevision &+= 1
        songID = nil
        queue.async { [inputState] in
            inputState.detector = nil
            inputState.spectrum = nil
        }
        device = 0
        tap = 0
        pulse = .distantPast
        strengthValue = 0
        previousStrength = 0
        hasPulse = false
        AudioSpectrum.shared.reset()
    }

    private func start() {
        guard tap == 0 else { return }
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        description.isPrivate = true
        description.muteBehavior = .unmuted
        let tapStatus = AudioHardwareCreateProcessTap(description, &tap)
        guard tapStatus == noErr else {
            NSLog("Flowflow audio tap creation failed: %d", tapStatus)
            stop(); return
        }
        var address = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout.size(ofValue: format))
        let formatStatus = AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &format)
        guard formatStatus == noErr,
              format.mBitsPerChannel == 32, format.mFormatFlags & kAudioFormatFlagIsFloat != 0 else {
            NSLog("Flowflow audio format unavailable: status %d, bits %u, flags %u", formatStatus, format.mBitsPerChannel, format.mFormatFlags)
            stop()
            return
        }
        let config: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Flowflow Beat",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString]]
        ]
        let deviceStatus = AudioHardwareCreateAggregateDevice(config as CFDictionary, &device)
        guard deviceStatus == noErr else {
            NSLog("Flowflow audio device creation failed: %d", deviceStatus)
            stop(); return
        }
        let rate = format.mSampleRate
        sampleRate = rate
        let status = AudioDeviceCreateIOProcIDWithBlock(&io, device, queue) { [weak self, inputState] now, input, inputTime, _, _ in
            if let levels = inputState.spectrum?.analyze(input) {
                let revision = inputState.spectrumRevision
                DispatchQueue.main.async {
                    guard let self, self.spectrumRevision == revision, self.spectrumEnabled else { return }
                    if !self.reportedSpectrum && levels.contains(where: { $0 > 0.01 }) {
                        self.reportedSpectrum = true
                        NSLog("Flowflow spectrum received audio")
                    }
                    AudioSpectrum.shared.update(levels)
                }
            }
            guard let detector = inputState.detector, let sample = detector.process(input, rate: rate) else { return }
            let timestamp = inputTime.pointee
            let host = now.pointee
            let delay: Double
            if timestamp.mFlags.contains(.hostTimeValid), host.mFlags.contains(.hostTimeValid) {
                let inputNS = Double(AudioConvertHostTimeToNanos(timestamp.mHostTime))
                let nowNS = Double(AudioConvertHostTimeToNanos(host.mHostTime))
                delay = min(0.1, max(-0.1, (inputNS - nowNS) / 1e9 + sample.offset))
            } else {
                delay = 0
            }
            let onset = Date().addingTimeInterval(delay)
            let revision = inputState.beatRevision
            DispatchQueue.main.async {
                guard let self, self.beatRevision == revision, self.beatEnabled else { return }
                if !self.reportedBeat && sample.strength > 0.1 {
                    self.reportedBeat = true
                    NSLog("Flowflow beat detected")
                }
                self.previousStrength = self.strengthValue
                self.strengthValue = sample.strength
                self.pulse = sample.strength > 0 ? onset : .distantPast
                let active = sample.strength > 0
                if self.hasPulse != active { self.hasPulse = active }
            }
        }
        guard status == noErr, let io else {
            NSLog("Flowflow audio callback creation failed: %d", status)
            stop(); return
        }
        let startStatus = AudioDeviceStart(device, io)
        guard startStatus == noErr else {
            NSLog("Flowflow audio start failed: %d", startStatus)
            stop(); return
        }
        NSLog("Flowflow audio capture started")
    }
}

struct BeatBrightness: ViewModifier {
    @AppStorage("floatingLyrics.beatFlash") private var enabled = false
    @AppStorage("floatingLyrics.beatBrightness") private var brightness = 0.5
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let playing: Bool
    let resourceSaving: Bool
    var visibility: Double = 1

    func body(content: Content) -> some View {
        if enabled && playing && !reduceMotion && !resourceSaving {
            let active = BeatFlash.shared.hasPulse
            TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !active)) { context in
                let strength = BeatFlash.shared.strength(at: context.date) * brightness * 2 * visibility
                content.brightness(strength * 0.23)
                    .shadow(color: .white.opacity(strength * 0.44), radius: 7)
            }
        } else {
            content
        }
    }
}

private final class SpectrumAnalyzer: @unchecked Sendable {
    private static let size = 2048
    private let setup: FFTSetup
    private let bands: [Range<Int>]
    private var window = [Float](repeating: 0, count: size)
    private var samples = [Float](repeating: 0, count: size)
    private var windowed = [Float](repeating: 0, count: size)
    private var real = [Float](repeating: 0, count: size / 2)
    private var imaginary = [Float](repeating: 0, count: size / 2)
    private var power = [Float](repeating: 0, count: size / 2)
    private var smoothed = [Float](repeating: 0, count: 24)
    private var cursor = 0
    private var framesSinceUpdate = 0
    private let sampleRate: Double
    private var interval: Int

    init?(rate: Double, fps: Double = AnimationFrameRate.defaultValue) {
        guard rate.isFinite, rate > 0, let setup = vDSP_create_fftsetup(11, FFTRadix(kFFTRadix2)) else { return nil }
        self.setup = setup
        sampleRate = rate
        interval = max(1, Int((rate / AnimationFrameRate.clamped(fps)).rounded()))
        let binWidth = rate / Double(Self.size)
        let edges = (0...24).map { index in
            let frequency = 55 * pow(13500.0 / 55, Double(index) / 24)
            return min(Self.size / 2 - 1, max(1, Int((frequency / binWidth).rounded())))
        }
        bands = (0..<24).map { index in
            edges[index]..<max(edges[index] + 1, edges[index + 1])
        }
        vDSP_hann_window(&window, vDSP_Length(Self.size), Int32(vDSP_HANN_NORM))
    }

    func setUpdateRate(_ fps: Double) {
        interval = max(1, Int((sampleRate / AnimationFrameRate.clamped(fps)).rounded()))
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    func analyze(_ input: UnsafePointer<AudioBufferList>) -> [Float]? {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard let first = buffers.first, first.mData != nil else { return nil }
        let firstChannels = max(1, Int(first.mNumberChannels))
        let count = Int(first.mDataByteSize) / MemoryLayout<Float>.size / firstChannels
        guard count > 0 else { return nil }
        if buffers.count == 1, let data = first.mData {
            // The stereo tap normally delivers one interleaved buffer.
            let values = data.assumingMemoryBound(to: Float.self)
            if firstChannels == 2 {
                // Only the latest FFT window is needed, even for oversized blocks.
                let kept = min(count, Self.size)
                let start = (cursor + count - kept) % Self.size
                let tail = min(kept, Self.size - start)
                let stereo = values + (count - kept) * 2
                var half: Float = 0.5
                samples.withUnsafeMutableBufferPointer { output in
                    vDSP_vasm(stereo, 2, stereo + 1, 2, &half, output.baseAddress! + start, 1, vDSP_Length(tail))
                    if kept > tail {
                        let head = stereo + tail * 2
                        vDSP_vasm(head, 2, head + 1, 2, &half, output.baseAddress!, 1, vDSP_Length(kept - tail))
                    }
                }
                cursor = (start + kept) % Self.size
            } else {
                for frame in 0..<count {
                    var sum: Float = 0
                    for channel in 0..<firstChannels { sum += values[frame * firstChannels + channel] }
                    samples[cursor] = sum / Float(firstChannels)
                    cursor = (cursor + 1) % Self.size
                }
            }
        } else {
            for frame in 0..<count {
                var sum: Float = 0
                var channels = 0
                for buffer in buffers {
                    let channelCount = max(1, Int(buffer.mNumberChannels))
                    let available = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size / channelCount
                    guard frame < available, let data = buffer.mData else { continue }
                    let values = data.assumingMemoryBound(to: Float.self)
                    for channel in 0..<channelCount { sum += values[frame * channelCount + channel] }
                    channels += channelCount
                }
                samples[cursor] = sum / Float(max(1, channels))
                cursor = (cursor + 1) % Self.size
            }
        }
        framesSinceUpdate += count
        guard framesSinceUpdate >= interval else { return nil }
        framesSinceUpdate %= interval
        // Reuse the scratch buffer for the real FFT. Splitting after the
        // wrap keeps even and odd samples in order for odd-sized audio blocks.
        samples.withUnsafeBufferPointer { input in
            window.withUnsafeBufferPointer { weights in
                windowed.withUnsafeMutableBufferPointer { output in
                    let tail = Self.size - cursor
                    vDSP_vmul(input.baseAddress! + cursor, 1, weights.baseAddress!, 1,
                              output.baseAddress!, 1, vDSP_Length(tail))
                    if cursor > 0 {
                        vDSP_vmul(input.baseAddress!, 1, weights.baseAddress! + tail, 1,
                                  output.baseAddress! + tail, 1, vDSP_Length(cursor))
                    }
                }
            }
        }
        real.withUnsafeMutableBufferPointer { re in
            imaginary.withUnsafeMutableBufferPointer { im in
                var split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                windowed.withUnsafeBufferPointer { input in
                    input.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: Self.size / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(Self.size / 2))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, 11, FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&split, 1, &power, 1, vDSP_Length(Self.size / 2))
            }
        }
        for band in bands.indices {
            let energy = power[bands[band]].reduce(0, +)
            // Map spectral amplitude in decibels to a visible range, including quiet music.
            let amplitude = sqrt(max(0, energy)) * 2 / Float(Self.size)
            let decibels = 20 * log10(max(0.000001, amplitude))
            // Leave headroom above the previous -12 dB ceiling so loud bands remain distinct.
            let level = max(0, (decibels + 65) / 60)
            smoothed[band] += (level - smoothed[band]) * (level > smoothed[band] ? 0.82 : 0.48)
        }
        return smoothed
    }
}

@MainActor @Observable final class AudioSpectrum {
    static let shared = AudioSpectrum()
    private(set) var levels = [Float](repeating: 0, count: 24)

    fileprivate func update(_ newLevels: [Float]) {
        if levels != newLevels { levels = newLevels }
    }

    fileprivate func reset() {
        let silence = [Float](repeating: 0, count: 24)
        if levels != silence { levels = silence }
    }
}
