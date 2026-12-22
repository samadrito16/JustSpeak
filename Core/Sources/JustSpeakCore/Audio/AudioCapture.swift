import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation

public enum AudioCaptureError: Error, LocalizedError {
    case noPermission
    case noInputDevice
    case engineStartFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noPermission:
            return "Microphone access is off. Allow JustSpeak in System Settings › Privacy & Security › Microphone."
        case .noInputDevice:
            return "No microphone input device is available."
        case .engineStartFailed(let message):
            return "Could not start the microphone: \(message)"
        }
    }
}

/// Converts hardware-format tap buffers to 16 kHz mono on the audio thread.
/// Only ever touched serially by the tap callback after setup on the main actor.
private final class AudioTapProcessor: @unchecked Sendable {
    let converter: AVAudioConverter
    let outputFormat: AVAudioFormat

    init?(inputFormat: AVAudioFormat) {
        guard let outputFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: AudioConverter16k.sampleRate,
            channels: 1,
            interleaved: false
        ), let converter = AVAudioConverter(from: inputFormat, to: outputFormat) else {
            return nil
        }
        converter.downmix = true
        self.outputFormat = outputFormat
        self.converter = converter
    }

    func convert(_ buffer: AVAudioPCMBuffer) -> (samples: [Float], rms: Float)? {
        let ratio = outputFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up) + 32)
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return nil }
        var consumed = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, let channel = output.floatChannelData?[0], output.frameLength > 0 else {
            return nil
        }
        let samples = Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
        return (samples, AudioMath.rms(samples))
    }
}

/// Microphone capture at 16 kHz mono Float32 using AVAudioEngine.
/// All callbacks are delivered on the main thread.
@MainActor
public final class AudioCapture {
    public var onFirstAudio: (() -> Void)?
    public var onSamples: (([Float]) -> Void)?
    public var onLevel: ((Float) -> Void)?
    public var onError: ((String) -> Void)?

    private let engine = AVAudioEngine()
    private var tapProcessor: AudioTapProcessor?
    private var tapInstalled = false
    private var isRunning = false
    private var isActive = false
    private var firstAudioDelivered = false
    private var warmTask: Task<Void, Never>?
    private var activeDeviceID: AudioDeviceID?
    private var configuredInputFormat: AVAudioFormat?
    private var lastPreferBuiltIn = true
    private var configChangeObserver: NSObjectProtocol?

    public var isCapturing: Bool { isActive }
    public var isWarm: Bool { isRunning && !isActive }

    public init() {
        configChangeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleConfigurationChange()
            }
        }
    }

    public static func microphoneAuthorizationStatus() -> AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .audio)
    }

    public static func requestMicrophonePermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    continuation.resume(returning: granted)
                }
            }
        default:
            return false
        }
    }

    /// Starts capturing. Throws if the microphone is unavailable or permission is missing.
    public func start(preferBuiltIn: Bool) throws {
        warmTask?.cancel()
        warmTask = nil

        if isRunning {
            // Reconfigure if the mic preference changed or the engine stopped underneath us.
            if preferBuiltIn == lastPreferBuiltIn, engine.isRunning {
                isActive = true
                firstAudioDelivered = false
                return
            }
            isActive = false
            stopEngineIfIdle()
        }
        lastPreferBuiltIn = preferBuiltIn

        let input = engine.inputNode
        if preferBuiltIn, let builtIn = Self.builtInInputDevice() {
            configureInputDevice(builtIn, on: input)
        } else {
            activeDeviceID = nil
        }

        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw AudioCaptureError.noInputDevice
        }
        configuredInputFormat = format
        guard let processor = AudioTapProcessor(inputFormat: format) else {
            throw AudioCaptureError.engineStartFailed("Could not convert microphone audio to 16 kHz mono.")
        }
        tapProcessor = processor

        if tapInstalled {
            input.removeTap(onBus: 0)
            tapInstalled = false
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            guard let converted = processor.convert(buffer) else { return }
            let samples = converted.samples
            let level = converted.rms
            DispatchQueue.main.async {
                self?.handleTap(samples: samples, level: level)
            }
        }
        tapInstalled = true

        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            tapInstalled = false
            tapProcessor = nil
            throw AudioCaptureError.engineStartFailed(error.localizedDescription)
        }
        isRunning = true
        isActive = true
        firstAudioDelivered = false
    }

    /// Stops delivering audio. The engine can stay warm for `keepWarmSeconds` to hide restart latency.
    public func stop(keepWarmSeconds: Double = 0) {
        guard isActive || isRunning else { return }
        isActive = false
        if keepWarmSeconds > 0 {
            warmTask?.cancel()
            let delay = UInt64(max(0, keepWarmSeconds) * 1_000_000_000)
            warmTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: delay)
                guard !Task.isCancelled else { return }
                self?.stopEngineIfIdle()
            }
        } else {
            stopEngineIfIdle()
        }
    }

    public func shutdown() {
        warmTask?.cancel()
        warmTask = nil
        isActive = false
        stopEngineIfIdle()
        if let observer = configChangeObserver {
            NotificationCenter.default.removeObserver(observer)
            configChangeObserver = nil
        }
    }

    private func handleConfigurationChange() {
        guard isRunning || isActive else { return }
        let wasActive = isActive
        Log.audio.info("Audio hardware configuration changed (active=\(wasActive, privacy: .public))")
        isActive = false
        stopEngineIfIdle()
        guard wasActive else { return }
        do {
            try start(preferBuiltIn: lastPreferBuiltIn)
        } catch {
            onError?("The microphone changed while recording: \(error.localizedDescription)")
        }
    }

    private func stopEngineIfIdle() {
        guard !isActive, isRunning else { return }
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        engine.stop()
        isRunning = false
        tapProcessor = nil
        configuredInputFormat = nil
    }

    private func handleTap(samples: [Float], level: Float) {
        guard isActive else { return }
        if !firstAudioDelivered {
            firstAudioDelivered = true
            onFirstAudio?()
        }
        onSamples?(samples)
        onLevel?(level)
    }

    private func configureInputDevice(_ deviceID: AudioDeviceID, on input: AVAudioInputNode) {
        guard let audioUnit = input.audioUnit else { return }
        var device = deviceID
        let status = AudioUnitSetProperty(
            audioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &device,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        if status == noErr {
            activeDeviceID = deviceID
        } else {
            Log.audio.error("Could not select built-in microphone (OSStatus \(status, privacy: .public))")
        }
    }

    /// Returns the built-in input device (for example the MacBook microphone) if the machine has one.
    public static func builtInInputDevice() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize) == noErr, dataSize > 0 else {
            return nil
        }
        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var devices = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize, &devices) == noErr else {
            return nil
        }
        for device in devices {
            var transport: UInt32 = 0
            var transportSize = UInt32(MemoryLayout<UInt32>.size)
            var transportAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyTransportType,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            guard AudioObjectGetPropertyData(device, &transportAddress, 0, nil, &transportSize, &transport) == noErr else {
                continue
            }
            guard transport == kAudioDeviceTransportTypeBuiltIn else { continue }

            var streamAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreamConfiguration,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: kAudioObjectPropertyElementMain
            )
            var streamSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(device, &streamAddress, 0, nil, &streamSize) == noErr, streamSize > 0 else {
                continue
            }
            let rawPointer = UnsafeMutableRawPointer.allocate(byteCount: Int(streamSize), alignment: MemoryLayout<AudioBufferList>.alignment)
            defer { rawPointer.deallocate() }
            guard AudioObjectGetPropertyData(device, &streamAddress, 0, nil, &streamSize, rawPointer) == noErr else {
                continue
            }
            let bufferList = UnsafeMutableAudioBufferListPointer(rawPointer.assumingMemoryBound(to: AudioBufferList.self))
            let channels = bufferList.reduce(0) { $0 + Int($1.mNumberChannels) }
            if channels > 0 {
                return device
            }
        }
        return nil
    }
}
