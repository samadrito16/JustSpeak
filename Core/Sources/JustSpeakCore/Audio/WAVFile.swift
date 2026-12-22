import AVFoundation
import Foundation

public enum AudioFileError: Error, LocalizedError {
    case emptyFile
    case invalidFormat(String)
    case converterUnavailable
    case conversionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .emptyFile: return "The audio file is empty."
        case .invalidFormat(let message): return "Unsupported audio format: \(message)"
        case .converterUnavailable: return "Could not create an audio converter."
        case .conversionFailed(let message): return "Audio conversion failed: \(message)"
        }
    }
}

public enum AudioMath {
    public static func rms(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for value in samples {
            sum += value * value
        }
        return sqrt(sum / Float(samples.count))
    }

    public static func rms(_ samples: ArraySlice<Float>) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for value in samples {
            sum += value * value
        }
        return sqrt(sum / Float(samples.count))
    }

    public static func peak(_ samples: [Float]) -> Float {
        var peak: Float = 0
        for value in samples {
            let magnitude = abs(value)
            if magnitude > peak { peak = magnitude }
        }
        return peak
    }

    /// Convert Float32 samples in [-1, 1] to little-endian signed 16-bit PCM.
    public static func pcm16LE(from samples: [Float]) -> Data {
        var data = Data()
        data.reserveCapacity(samples.count * 2)
        for sample in samples {
            let clamped = max(-1.0, min(1.0, sample))
            let value = Int16(clamped * 32767.0)
            var little = value.littleEndian
            Swift.withUnsafeBytes(of: &little) { bytes in
                data.append(contentsOf: bytes)
            }
        }
        return data
    }
}

/// Converts arbitrary AVAudioPCMBuffers into 16 kHz mono Float32 samples.
public enum AudioConverter16k {
    public static let sampleRate: Double = 16000

    public static func resample(_ buffer: AVAudioPCMBuffer, toSampleRate targetRate: Double = 16000) throws -> [Float] {
        if buffer.frameLength == 0 { return [] }
        let inputFormat = buffer.format
        if abs(inputFormat.sampleRate - targetRate) < 0.5,
           inputFormat.channelCount == 1,
           inputFormat.commonFormat == .pcmFormatFloat32,
           let channel = buffer.floatChannelData?[0] {
            return Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
        }

        guard let outputFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: targetRate,
            channels: 1,
            interleaved: false
        ) else {
            throw AudioFileError.invalidFormat("Could not make 16 kHz mono format")
        }
        guard let converter = AVAudioConverter(from: inputFormat, to: outputFormat) else {
            throw AudioFileError.converterUnavailable
        }
        converter.downmix = true
        let ratio = targetRate / inputFormat.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up) + 64)
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else {
            throw AudioFileError.invalidFormat("Could not allocate output buffer")
        }

        var consumed = false
        var conversionError: NSError?
        let status = converter.convert(to: output, error: &conversionError) { _, outStatus in
            if consumed {
                outStatus.pointee = .endOfStream
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return buffer
        }
        if status == .error {
            let message = conversionError?.localizedDescription ?? "unknown error"
            throw AudioFileError.conversionFailed(message)
        }
        guard let channel = output.floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
    }

    /// Reads any audio file AVAudioFile understands and returns 16 kHz mono Float32 samples.
    public static func readSamples(from url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let length = file.length
        guard length > 0 else { throw AudioFileError.emptyFile }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(length)) else {
            throw AudioFileError.invalidFormat("Could not allocate read buffer")
        }
        try file.read(into: buffer)
        guard buffer.frameLength > 0 else { throw AudioFileError.emptyFile }
        return try resample(buffer)
    }
}

/// Writes and reads 16 kHz mono 16-bit WAV files for recordings and benchmarks.
public enum WAVFile {
    public static func encode(samples: [Float], sampleRate: Int = 16000) -> Data {
        let pcm = AudioMath.pcm16LE(from: samples)
        var data = Data()
        let byteRate = UInt32(sampleRate * 2)
        let blockAlign = UInt16(2)
        let bitsPerSample = UInt16(16)
        let channels = UInt16(1)
        let dataSize = UInt32(pcm.count)
        let riffSize = UInt32(36 + pcm.count)

        func appendUInt32(_ value: UInt32) {
            var little = value.littleEndian
            Swift.withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        func appendUInt16(_ value: UInt16) {
            var little = value.littleEndian
            Swift.withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }

        data.append(contentsOf: Array("RIFF".utf8))
        appendUInt32(riffSize)
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        appendUInt32(16)
        appendUInt16(1) // PCM
        appendUInt16(channels)
        appendUInt32(UInt32(sampleRate))
        appendUInt32(byteRate)
        appendUInt16(blockAlign)
        appendUInt16(bitsPerSample)
        data.append(contentsOf: Array("data".utf8))
        appendUInt32(dataSize)
        data.append(pcm)
        return data
    }

    public static func write(samples: [Float], sampleRate: Int = 16000, to url: URL) throws {
        let data = encode(samples: samples, sampleRate: sampleRate)
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    /// Reads any WAV/audio file and returns 16 kHz mono Float32 samples.
    public static func readSamples(from url: URL) throws -> [Float] {
        try AudioConverter16k.readSamples(from: url)
    }
}
