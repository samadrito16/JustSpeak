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
final class AudioTapProcessor: @unchecked Sendable {
    private let converter: AVAudioConverter
    private let inputFormat: AVAudioFormat
    let outputFormat: AVAudioFormat

    init?(inputFormat: AVAudioFormat) {
        guard Self.isUsable(inputFormat), let outputFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: AudioConverter16k.sampleRate,
            channels: 1,
            interleaved: false
        ), let converter = AVAudioConverter(from: inputFormat, to: outputFormat) else {
            return nil
        }
        converter.downmix = true
        self.inputFormat = inputFormat
        self.outputFormat = outputFormat
        self.converter = converter
    }

    static func isUsable(_ format: AVAudioFormat) -> Bool {
        format.sampleRate.isFinite && format.sampleRate > 0 && format.channelCount > 0
    }

    func accepts(_ format: AVAudioFormat) -> Bool {
        inputFormat.isEqual(format)
    }

    func convert(_ buffer: AVAudioPCMBuffer) -> (samples: [Float], rms: Float)? {
        guard accepts(buffer.format), buffer.frameLength > 0 else { return nil }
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
@MainActor
public final class AudioCapture {
    public var onFirstAudio: (() -> Void)?
    public var onSamples: (([Float]) -> Void)?
    public var onLevel: ((Float) -> Void)?
    public var onError: ((String) -> Void)?

    private let makeGraph: () -> any MicrophoneGraph
    private let preferredDevice: () -> AudioDeviceID?
    private let retryDelays: [Duration]
    private let stallTimeout: Duration
    private let clock = ContinuousClock()
    private var graph: (any MicrophoneGraph)?
    private var graphID: UUID?
    private var pinnedDevice: AudioDeviceID?
    private var routeObserver: AudioRouteObserver?
    private var warmTask: Task<Void, Never>?
    private var recoveryTask: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?
    private var isActive = false
    private var firstAudioDelivered = false
    private var recordingStartedAt = DispatchTime.now()
    private var lastAudioAt: ContinuousClock.Instant?
    private var retries = 0
    private var preferBuiltIn = true
    private var duckOtherAudio = false
    private var useVoiceProcessing = false
    private var skipPreferredDevice = false

    public var isCapturing: Bool { isActive }
    public var isWarm: Bool { graph?.isRunning == true && !isActive }

    public convenience init() {
        self.init(makeGraph: { EngineMicrophoneGraph() }, preferredDevice: Self.builtInInputDevice)
        routeObserver = AudioRouteObserver { [weak self] in self?.routeChanged() }
    }

    init(
        makeGraph: @escaping () -> any MicrophoneGraph,
        preferredDevice: @escaping () -> AudioDeviceID?,
        retryDelays: [Duration] = [.milliseconds(150), .milliseconds(300), .milliseconds(600), .seconds(1)],
        stallTimeout: Duration = .seconds(2)
    ) {
        self.makeGraph = makeGraph
        self.preferredDevice = preferredDevice
        self.retryDelays = retryDelays
        self.stallTimeout = stallTimeout
    }

    public static func microphoneAuthorizationStatus() -> AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .audio)
    }

    public static func requestMicrophonePermission() async -> Bool {
        switch microphoneAuthorizationStatus() {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .audio)
        default:
            return false
        }
    }

    public func start(preferBuiltIn: Bool, duckOtherAudio: Bool = false) throws {
        guard Self.microphoneAuthorizationStatus() == .authorized else {
            throw AudioCaptureError.noPermission
        }
        beginRecording(preferBuiltIn: preferBuiltIn, duckOtherAudio: duckOtherAudio)
    }

    func beginRecording(preferBuiltIn: Bool, duckOtherAudio: Bool) {
        guard !isActive else { return }
        warmTask?.cancel()
        warmTask = nil
        let canReuse = isWarm && self.preferBuiltIn == preferBuiltIn && self.duckOtherAudio == duckOtherAudio
            && !duckOtherAudio
        self.preferBuiltIn = preferBuiltIn
        self.duckOtherAudio = duckOtherAudio
        useVoiceProcessing = duckOtherAudio
        skipPreferredDevice = false
        isActive = true
        firstAudioDelivered = false
        recordingStartedAt = .now()
        lastAudioAt = clock.now
        retries = 0

        if !canReuse {
            discardGraph()
            do {
                try openGraph()
            } catch {
                recover(after: error)
            }
        }
        startWatchdog()
    }

    /// A voice-processing graph must stop at release to undo system ducking.
    public func stop(keepWarmSeconds: Double = 0) {
        isActive = false
        recoveryTask?.cancel()
        recoveryTask = nil
        watchdog?.cancel()
        watchdog = nil
        warmTask?.cancel()
        warmTask = nil
        if keepWarmSeconds > 0, !duckOtherAudio, graph?.isRunning == true {
            warmTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(keepWarmSeconds))
                guard !Task.isCancelled else { return }
                self?.discardGraph()
            }
        } else {
            discardGraph()
        }
    }

    public func shutdown() {
        stop()
        routeObserver = nil
    }

    func routeChanged() {
        guard graph != nil else { return }
        if isActive {
            skipPreferredDevice = false
            recover(after: AudioCaptureError.engineStartFailed("The audio route changed."))
        } else {
            stop()
        }
    }

    private func openGraph() throws {
        let preferred = preferBuiltIn && !skipPreferredDevice ? preferredDevice() : nil
        // Keep microphone preference ahead of ducking. If the preferred mic is unavailable
        // (for instance when closing the lid), try the system default.
        let devices: [AudioDeviceID?] = preferred.map { [$0, nil] } ?? [nil]
        var lastError: Error = AudioCaptureError.noInputDevice
        for device in devices {
            for duck in useVoiceProcessing ? [true, false] : [false] {
                let candidate = makeGraph()
                let id = UUID()
                do {
                    try candidate.start(device: device, duck: duck, onAudio: { [weak self] samples, level, timestamp in
                        self?.handleTap(id: id, samples: samples, level: level, timestamp: timestamp)
                    }, onChange: { [weak self] in
                        guard self?.graphID == id else { return }
                        self?.routeChanged()
                    })
                    graph = candidate
                    graphID = id
                    pinnedDevice = device
                    lastAudioAt = clock.now
                    return
                } catch {
                    candidate.stop()
                    lastError = error
                }
            }
        }
        throw lastError
    }

    private func recover(after error: Error) {
        discardGraph()
        guard isActive, recoveryTask == nil else { return }
        guard retries < retryDelays.count else {
            stop()
            onError?("The microphone is unavailable: \(error.localizedDescription)")
            return
        }
        let delay = retryDelays[retries]
        retries += 1
        Log.audio.info("Reopening microphone after audio interruption (attempt \(self.retries, privacy: .public))")
        recoveryTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, self.isActive else { return }
            self.recoveryTask = nil
            do {
                try self.openGraph()
            } catch {
                self.recover(after: error)
            }
        }
    }

    private func startWatchdog() {
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, let self, self.isActive else { return }
                guard let graph = self.graph, let lastAudioAt = self.lastAudioAt else { continue }
                if !graph.isRunning || self.clock.now - lastAudioAt >= self.stallTimeout {
                    // A route may start successfully but never deliver buffers in voice-processing mode.
                    if graph.isDucking {
                        self.useVoiceProcessing = false
                    } else if self.pinnedDevice != nil {
                        self.skipPreferredDevice = true
                    }
                    self.recover(after: AudioCaptureError.engineStartFailed("The input stopped delivering audio."))
                }
            }
        }
    }

    private func discardGraph() {
        graphID = nil
        pinnedDevice = nil
        graph?.stop()
        graph = nil
    }

    private func handleTap(id: UUID, samples: [Float], level: Float, timestamp: DispatchTime) {
        guard graphID == id, isActive, timestamp >= recordingStartedAt else { return }
        lastAudioAt = clock.now
        retries = 0
        if !firstAudioDelivered {
            firstAudioDelivered = true
            onFirstAudio?()
        }
        onSamples?(samples)
        onLevel?(level)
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

@MainActor
protocol MicrophoneGraph: AnyObject {
    var isRunning: Bool { get }
    var isDucking: Bool { get }
    func start(
        device: AudioDeviceID?,
        duck: Bool,
        onAudio: @escaping @MainActor ([Float], Float, DispatchTime) -> Void,
        onChange: @escaping @MainActor () -> Void
    ) throws
    func stop()
}

@MainActor
private final class EngineMicrophoneGraph: MicrophoneGraph {
    private let engine = AVAudioEngine()
    private var observer: NSObjectProtocol?
    private var tapInstalled = false
    private(set) var isDucking = false
    var isRunning: Bool { engine.isRunning }

    func start(
        device: AudioDeviceID?,
        duck: Bool,
        onAudio: @escaping @MainActor ([Float], Float, DispatchTime) -> Void,
        onChange: @escaping @MainActor () -> Void
    ) throws {
        let input = engine.inputNode
        if duck {
            try input.setVoiceProcessingEnabled(true)
            input.voiceProcessingOtherAudioDuckingConfiguration = .init(
                enableAdvancedDucking: false, duckingLevel: .mid
            )
            isDucking = true
        }

        // If the preferred input is already the system default, leave the unit on
        // that route; some voice-processing units can't explicitly change devices.
        if let device, device != Self.defaultInputDevice() {
            guard let unit = input.audioUnit else { throw AudioCaptureError.noInputDevice }
            var selected = device
            let status = AudioUnitSetProperty(
                unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                &selected, UInt32(MemoryLayout<AudioDeviceID>.size)
            )
            guard status == noErr else {
                throw AudioCaptureError.engineStartFailed("Could not select the preferred input (OSStatus \(status)).")
            }
        }

        let format = input.outputFormat(forBus: 0)
        guard AudioTapProcessor.isUsable(input.inputFormat(forBus: 0)),
              AudioTapProcessor.isUsable(format) else {
            throw AudioCaptureError.noInputDevice
        }
        guard let processor = AudioTapProcessor(inputFormat: format) else {
            throw AudioCaptureError.engineStartFailed("Could not convert microphone audio to 16 kHz mono.")
        }

        // Use the node's current format at tap installation. Never feed a converter buffers
        // from a replacement route, even if the tap fires before the configuration notification.
        input.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in
            let timestamp = DispatchTime.now()
            guard processor.accepts(buffer.format) else {
                DispatchQueue.main.async { onChange() }
                return
            }
            guard let converted = processor.convert(buffer) else { return }
            DispatchQueue.main.async { onAudio(converted.samples, converted.rms, timestamp) }
        }
        tapInstalled = true

        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { _ in
            // Never stop or replace an AVAudioEngine on its configuration notification thread.
            DispatchQueue.main.async { onChange() }
        }
        engine.prepare()
        try engine.start()
    }

    func stop() {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
            self.observer = nil
        }
        engine.stop()
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
    }

    private static func defaultInputDevice() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device
        )
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }
}

/// AVAudioEngine may not notify when a newly connected device replaces the system default.
private final class AudioRouteObserver {
    private let object = AudioObjectID(kAudioObjectSystemObject)
    private let listener: AudioObjectPropertyListenerBlock
    private var selectors: [AudioObjectPropertySelector] = []

    init(onChange: @escaping @MainActor () -> Void) {
        listener = { _, _ in DispatchQueue.main.async { onChange() } }
        for selector in [
            kAudioHardwarePropertyDefaultInputDevice,
            kAudioHardwarePropertyDefaultOutputDevice,
            kAudioHardwarePropertyDevices,
        ] {
            var address = Self.address(selector)
            if AudioObjectAddPropertyListenerBlock(object, &address, .main, listener) == noErr {
                selectors.append(selector)
            }
        }
    }

    deinit {
        for selector in selectors {
            var address = Self.address(selector)
            AudioObjectRemovePropertyListenerBlock(object, &address, .main, listener)
        }
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }
}
