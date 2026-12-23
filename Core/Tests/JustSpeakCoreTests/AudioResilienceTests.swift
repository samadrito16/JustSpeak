import AVFoundation
import CoreAudio
import Foundation
import Testing
@testable import JustSpeakCore

@MainActor
private final class TestMicrophoneGraph: MicrophoneGraph {
    var isRunning = false
    var isDucking = false
    var startError: Error?
    var device: AudioDeviceID?
    var onAudio: (@MainActor ([Float], Float, DispatchTime) -> Void)?
    var onChange: (@MainActor () -> Void)?
    var stopCount = 0

    func start(
        device: AudioDeviceID?,
        duck: Bool,
        onAudio: @escaping @MainActor ([Float], Float, DispatchTime) -> Void,
        onChange: @escaping @MainActor () -> Void
    ) throws {
        self.device = device
        if let startError { throw startError }
        isRunning = true
        isDucking = duck
        self.onAudio = onAudio
        self.onChange = onChange
    }

    func stop() {
        stopCount += 1
        isRunning = false
        isDucking = false
    }

    func emit(_ value: Float) {
        onAudio?([value], value, .now())
    }
}

@MainActor
@Suite("Recording route recovery")
struct AudioRouteRecoveryTests {
    @Test func routeSwitchRetriesAndContinuesWithoutDeliveringOldGraphBuffers() async {
        let initial = TestMicrophoneGraph()
        let missing = TestMicrophoneGraph()
        missing.startError = AudioCaptureError.noInputDevice
        let replacement = TestMicrophoneGraph()
        var candidates = [initial, missing, replacement]
        let capture = AudioCapture(
            makeGraph: { candidates.removeFirst() }, preferredDevice: { nil },
            retryDelays: [.milliseconds(10), .milliseconds(10)]
        )
        defer { capture.shutdown() }
        var received: [Float] = []
        var starts = 0
        capture.onFirstAudio = { starts += 1 }
        capture.onSamples = { received += $0 }

        capture.beginRecording(preferBuiltIn: false, duckOtherAudio: false)
        initial.emit(1)
        initial.onChange?()
        initial.emit(9)
        #expect(capture.isCapturing)
        #expect(await waitUntil { replacement.isRunning })
        initial.onChange?() // A queued notification from the previous engine is stale.
        replacement.emit(2)
        #expect(received == [1, 2])
        #expect(starts == 1)
        #expect(initial.stopCount == 1)
        #expect(missing.stopCount == 1)
    }

    @Test func releaseStopsDuckingAndDoesNotRestartDuringRecovery() async throws {
        let initial = TestMicrophoneGraph()
        var openCount = 0
        let capture = AudioCapture(
            makeGraph: {
                openCount += 1
                return openCount == 1 ? initial : TestMicrophoneGraph()
            }, preferredDevice: { nil },
            retryDelays: [.milliseconds(10)]
        )
        defer { capture.shutdown() }

        capture.beginRecording(preferBuiltIn: false, duckOtherAudio: true)
        #expect(initial.isDucking)
        capture.stop(keepWarmSeconds: 8)
        #expect(!initial.isDucking)
        #expect(!capture.isWarm)

        capture.beginRecording(preferBuiltIn: false, duckOtherAudio: true)
        capture.routeChanged()
        capture.stop()
        try await Task.sleep(for: .milliseconds(30))
        #expect(openCount == 2)
        #expect(!capture.isCapturing)
    }

    @Test func unavailableBuiltInMicFallsBackToDefaultAndFailedDuckingFallsBackToStandardCapture() {
        let pinnedWithDucking = TestMicrophoneGraph()
        let pinnedWithoutDucking = TestMicrophoneGraph()
        let defaultWithDucking = TestMicrophoneGraph()
        let defaultWithoutDucking = TestMicrophoneGraph()
        var graphs = [pinnedWithDucking, pinnedWithoutDucking, defaultWithDucking, defaultWithoutDucking]
        for graph in graphs.dropLast() { graph.startError = AudioCaptureError.noInputDevice }
        let capture = AudioCapture(makeGraph: { graphs.removeFirst() }, preferredDevice: { 42 })
        defer { capture.shutdown() }

        capture.beginRecording(preferBuiltIn: true, duckOtherAudio: true)
        #expect(pinnedWithoutDucking.device == 42)
        #expect(defaultWithoutDucking.device == nil)
        #expect(defaultWithoutDucking.isRunning)
        #expect(!defaultWithoutDucking.isDucking)
    }

    @Test func stalledVoiceProcessingFallsBackToStandardCapture() async {
        let stalled = TestMicrophoneGraph()
        let replacement = TestMicrophoneGraph()
        var candidates = [stalled, replacement]
        let capture = AudioCapture(
            makeGraph: { candidates.removeFirst() }, preferredDevice: { nil },
            retryDelays: [.milliseconds(10)], stallTimeout: .milliseconds(100)
        )
        defer { capture.shutdown() }

        capture.beginRecording(preferBuiltIn: false, duckOtherAudio: true)
        #expect(await waitUntil { replacement.isRunning })
        replacement.emit(1)
        #expect(stalled.stopCount == 1)
        #expect(!replacement.isDucking)
    }

    @Test func permanentDeviceLossStopsRecordingAndReportsErrorOnce() async {
        let initial = TestMicrophoneGraph()
        let capture = AudioCapture(
            makeGraph: {
                if initial.stopCount == 0 { return initial }
                let unavailable = TestMicrophoneGraph()
                unavailable.startError = AudioCaptureError.noInputDevice
                return unavailable
            }, preferredDevice: { nil },
            retryDelays: [.milliseconds(10), .milliseconds(10)]
        )
        defer { capture.shutdown() }
        var errors: [String] = []
        capture.onError = { errors.append($0) }

        capture.beginRecording(preferBuiltIn: false, duckOtherAudio: false)
        initial.onChange?()
        #expect(await waitUntil { !capture.isCapturing })
        #expect(errors.count == 1)
        #expect(!capture.isWarm)
    }

    private func waitUntil(_ condition: () -> Bool) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(2)
        while !condition(), clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }
}

@Suite("Microphone format changes")
struct AudioTapFormatTests {
    @Test(arguments: [8_000.0, 16_000.0, 24_000.0, 44_100.0, 48_000.0])
    func convertsDeviceSamplesTo16kMono(rate: Double) throws {
        let buffer = try makeBuffer(sampleRate: rate)
        let processor = try #require(AudioTapProcessor(inputFormat: buffer.format))
        #expect(processor.outputFormat.sampleRate == 16_000)
        #expect(processor.outputFormat.channelCount == 1)
        // Individual callbacks can retain and release frames due to the resampling filter.
        var totalFrames = 0
        for _ in 0..<12 {
            let output = try #require(processor.convert(buffer))
            totalFrames += output.samples.count
            #expect(output.rms > 0.1)
        }
        #expect(abs(totalFrames - 19_200) <= 160, "Got \(totalFrames) frames over 1.2 seconds")
    }

    @Test func rejectsBluetoothRateDropUntilConverterIsRebuilt() throws {
        let initial = try makeBuffer(sampleRate: 48_000)
        let bluetooth = try makeBuffer(sampleRate: 8_000)
        let original = try #require(AudioTapProcessor(inputFormat: initial.format))
        #expect(original.convert(bluetooth) == nil)
        let replacement = try #require(AudioTapProcessor(inputFormat: bluetooth.format))
        #expect(replacement.convert(bluetooth) != nil)
    }

    private func makeBuffer(sampleRate: Double) throws -> AVAudioPCMBuffer {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1))
        let frames = AVAudioFrameCount(sampleRate / 10)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let channel = try #require(buffer.floatChannelData?[0])
        for frame in 0..<Int(frames) { channel[frame] = 0.25 }
        return buffer
    }
}
