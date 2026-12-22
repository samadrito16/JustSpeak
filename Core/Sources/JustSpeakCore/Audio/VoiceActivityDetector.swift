import CoreML
import FluidAudio
import Foundation

/// Decides whether a recording actually contains speech.
public protocol VoiceActivityDetecting: Sendable {
    func hasSpeech(_ samples: [Float]) async -> Bool
}

/// Deterministic fallback that needs no model: adaptive-RMS speech detection.
///
/// It requires both a sustained voiced region and a clear peak over the estimated noise floor,
/// which keeps steady fan noise and silence from reaching the speech model.
public struct EnergyVAD: VoiceActivityDetecting, Sendable {
    public var frameMs: Double
    public var minRMS: Float
    public var minSpeechMs: Double
    public var noiseMultiplier: Float
    public var maxThreshold: Float

    public init(
        frameMs: Double = 20,
        minRMS: Float = 0.008,
        minSpeechMs: Double = 140,
        noiseMultiplier: Float = 3.0,
        maxThreshold: Float = 0.08
    ) {
        self.frameMs = frameMs
        self.minRMS = minRMS
        self.minSpeechMs = minSpeechMs
        self.noiseMultiplier = noiseMultiplier
        self.maxThreshold = maxThreshold
    }

    public func hasSpeech(_ samples: [Float]) async -> Bool {
        Self.detect(samples, frameMs: frameMs, minRMS: minRMS, minSpeechMs: minSpeechMs, noiseMultiplier: noiseMultiplier, maxThreshold: maxThreshold)
    }

    public static func detect(
        _ samples: [Float],
        frameMs: Double = 20,
        minRMS: Float = 0.008,
        minSpeechMs: Double = 140,
        noiseMultiplier: Float = 3.0,
        maxThreshold: Float = 0.08
    ) -> Bool {
        let frameCount = max(1, Int(16000.0 * frameMs / 1000.0))
        let minimumSamples = Int(16000.0 * minSpeechMs / 1000.0)
        guard samples.count >= minimumSamples else { return false }

        var frames: [Float] = []
        frames.reserveCapacity(samples.count / frameCount + 1)
        var index = 0
        while index < samples.count {
            let end = min(index + frameCount, samples.count)
            let rms = AudioMath.rms(samples[index..<end])
            frames.append(rms)
            index = end
        }
        guard !frames.isEmpty else { return false }

        // Estimate the noise floor from the quietest quarter of frames.
        let sorted = frames.sorted()
        let quietCount = max(1, sorted.count / 4)
        let noiseFloor = sorted[quietCount - 1]
        let threshold = min(maxThreshold, max(minRMS, noiseFloor * noiseMultiplier))

        // Count voiced frames that are reasonably contiguous (allow tiny gaps up to one frame).
        let requiredFrames = Int(ceil(minSpeechMs / frameMs))
        var voicedRun = 0
        var bestRun = 0
        var gap = 0
        for rms in frames {
            if rms >= threshold {
                voicedRun += 1 + gap
                gap = 0
                bestRun = max(bestRun, voicedRun)
            } else if voicedRun > 0 && gap < 1 {
                gap += 1
            } else {
                voicedRun = 0
                gap = 0
            }
        }
        guard bestRun >= requiredFrames else { return false }
        return AudioMath.peak(samples) >= max(0.02, threshold * 2.0)
    }
}

/// Primary speech gate: Silero VAD through FluidAudio, with EnergyVAD as an offline fallback.
public actor VoiceActivityGate {
    private var silero: VadManager?
    private var sileroAttempted = false
    private let energy = EnergyVAD()
    private let threshold: Float

    public init(threshold: Float = 0.5) {
        self.threshold = threshold
    }

    public var isSileroReady: Bool { silero != nil }

    /// Loads Silero VAD if needed. Safe to call repeatedly; failures fall back to EnergyVAD.
    public func prepareSilero() async {
        guard !sileroAttempted else { return }
        sileroAttempted = true
        do {
            let config = VadConfig(defaultThreshold: threshold)
            silero = try await VadManager(config: config)
            Log.speech.info("Silero VAD ready")
        } catch {
            Log.speech.error("Silero VAD unavailable, using energy VAD: \(error.localizedDescription, privacy: .public)")
            silero = nil
        }
    }

    public func hasSpeech(_ samples: [Float]) async -> Bool {
        guard samples.count >= Int(0.1 * 16000) else { return false }
        if let silero {
            do {
                let results = try await silero.process(samples)
                if results.contains(where: { $0.probability >= threshold || $0.isVoiceActive }) {
                    return true
                }
                // Silero is deliberately strict on very short or clipped speech; keep a clear-energy second chance.
                return EnergyVAD.detect(samples, minSpeechMs: 80)
            } catch {
                Log.speech.error("Silero VAD failed, using energy VAD: \(error.localizedDescription, privacy: .public)")
            }
        }
        return await energy.hasSpeech(samples)
    }
}
