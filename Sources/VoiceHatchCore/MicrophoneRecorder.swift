import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation

/// Capture the microphone into a bounded, ordered stream. No audio files are written.
@MainActor
public final class MicrophoneRecorder: RecordingSource {
    private var engine: AVAudioEngine?
    private var capture: LiveCapture?
    private var tapInstalled = false

    public init() {}

    public func start(inputDevice: String) async throws -> AudioChunks {
        try Task.checkCancellation()
        cancel()
        let authorized: Bool
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: authorized = true
        case .notDetermined: authorized = await AVCaptureDevice.requestAccess(for: .audio)
        default: authorized = false
        }
        try Task.checkCancellation()
        guard authorized else { throw ConfigurationError("Allow microphone access in System Settings") }
        let engine = AVAudioEngine()
        self.engine = engine
        let input = engine.inputNode
        if inputDevice != "default" {
            do { try Self.selectDevice(uid: inputDevice, input: input) }
            catch { cancel(); throw error }
        }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0, format.commonFormat == .pcmFormatFloat32 else {
            cancel()
            throw ConfigurationError("Microphone format is unavailable")
        }

        // Fail explicitly if recognition cannot keep up rather than dropping speech.
        let (stream, continuation) = AudioChunks.makeStream(bufferingPolicy: .bufferingOldest(128))
        let live = LiveCapture(continuation: continuation, sampleRate: format.sampleRate)
        capture = live
        do {
            input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in
                live.append(buffer)
            }
            tapInstalled = true
            engine.prepare()
            try engine.start()
            return stream
        } catch {
            cancel()
            throw ConfigurationError("Could not start microphone: \(error.localizedDescription)")
        }
    }

    public var hasSignal: Bool { capture?.hasSignal ?? false }

    public func pause() {
        // Close the gate before stopping the hardware. Audio callbacks that
        // race with the stop cannot enqueue samples or update the meter.
        capture?.setPaused(true)
        engine?.stop()
    }

    public func resume() throws {
        guard let engine, let capture else {
            throw ConfigurationError("Microphone recording is unavailable")
        }
        do {
            engine.prepare()
            try engine.start()
            // Reopen the same stream only after the engine has started.
            capture.setPaused(false)
        } catch {
            engine.stop()
            throw ConfigurationError("Could not resume microphone: \(error.localizedDescription)")
        }
    }

    public func stop() {
        stopEngine()
        capture?.finish()
    }

    public func cancel() {
        stopEngine()
        capture?.finish()
        capture = nil
    }

    public func meter() -> [Double] {
        capture?.levels() ?? Array(repeating: 0, count: 23)
    }

    private func stopEngine() {
        if let engine {
            engine.stop()
            if tapInstalled { engine.inputNode.removeTap(onBus: 0) }
        }
        tapInstalled = false
        engine = nil
    }

    private static func selectDevice(uid: String, input: AVAudioInputNode) throws {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var byteCount: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &byteCount) == noErr else {
            throw ConfigurationError("Could not enumerate microphones")
        }
        var devices = [AudioDeviceID](repeating: 0, count: Int(byteCount) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &byteCount, &devices) == noErr else {
            throw ConfigurationError("Could not enumerate microphones")
        }
        for device in devices {
            var uidAddress = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceUID,
                                                        mScope: kAudioObjectPropertyScopeGlobal,
                                                        mElement: kAudioObjectPropertyElementMain)
            var deviceUID: Unmanaged<CFString>?
            var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            guard AudioObjectGetPropertyData(device, &uidAddress, 0, nil, &size, &deviceUID) == noErr,
                  let actual = deviceUID?.takeRetainedValue() as String?, actual == uid else { continue }
            guard let unit = input.audioUnit else { break }
            var selected = device
            let status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
                                              kAudioUnitScope_Global, 0, &selected,
                                              UInt32(MemoryLayout<AudioDeviceID>.size))
            guard status == noErr else { throw ConfigurationError("Configured microphone is unavailable") }
            return
        }
        throw ConfigurationError("Configured microphone was not found")
    }

}

/// Audio-tap-owned meter and continuation. The lock serializes the callback
/// with recording stop, so no chunks can arrive after finalization.
private final class LiveCapture: @unchecked Sendable {
    private let continuation: AudioChunks.Continuation
    private let lock = NSLock()
    private var history = Array(repeating: 0.0, count: 23)
    private var frames: Int64 = 0
    private var loudFrames: Int64 = 0
    private let sampleRate: Double
    private var finished = false
    private var paused = false

    init(continuation: AudioChunks.Continuation, sampleRate: Double) {
        self.continuation = continuation
        self.sampleRate = sampleRate
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard !finished, !paused, buffer.frameLength > 0 else { return }
        do {
            let chunk = try AudioChunk(copying: buffer)
            let count = Int(buffer.frameLength)
            frames += Int64(count)
            if count > 0, let channels = buffer.floatChannelData {
                var rms = 0.0
                for channel in 0..<Int(buffer.format.channelCount) {
                    let samples = channels[channel]
                    var energy = 0.0
                    for i in 0..<count {
                        let v = Double(samples[i * buffer.stride])
                        energy += v * v
                    }
                    rms = max(rms, sqrt(energy / Double(count)))
                }
                let db = 20 * log10(max(rms, 0.000001))
                history.removeFirst()
                history.append(min(1, max(0, (db + 55) / 45)))
                if db > -52 { loudFrames += Int64(count) }
            }
            switch continuation.yield(chunk) {
            case .enqueued: break
            case .dropped:
                finished = true
                continuation.finish(throwing: ConfigurationError("Streaming recognition could not keep up"))
            case .terminated: finished = true
            @unknown default:
                finished = true
                continuation.finish(throwing: ConfigurationError("Audio stream ended unexpectedly"))
            }
        } catch {
            finished = true
            continuation.finish(throwing: error)
        }
    }

    func setPaused(_ paused: Bool) {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { return }
        self.paused = paused
        history = Array(repeating: 0, count: 23)
    }

    var hasSignal: Bool {
        lock.lock(); defer { lock.unlock() }
        return Double(frames) / sampleRate >= 0.20 && Double(loudFrames) / sampleRate >= 0.10
    }

    func levels() -> [Double] {
        lock.lock(); defer { lock.unlock() }
        return history
    }

    func finish() {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { return }
        finished = true
        continuation.finish()
    }
}
