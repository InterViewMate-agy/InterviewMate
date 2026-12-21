import Foundation

/// Encodes raw linear PCM audio into a standard RIFF/WAVE container (`audio/wav`).
public enum WAVEncoder: Sendable {
    public static let headerSize = 44
    public static let defaultSampleRate = 16_000
    public static let defaultChannels = 1
    public static let bitsPerSample = 16
    public static let bytesPerSample = bitsPerSample / 8
    public static let maxChannels = Int(UInt16.max) / bytesPerSample // 32,767

    /// Wraps raw 16-bit little-endian signed linear PCM bytes in a 44-byte RIFF/WAVE header.
    public static func encodePCM16LE(
        _ pcmData: Data,
        sampleRate: Int = defaultSampleRate,
        channels: Int = defaultChannels
    ) -> Data {
        let params = clampedFormatParameters(sampleRate: sampleRate, channels: channels)
        let payloadCount = clampedPayloadByteCount(pcmData.count, blockAlign: params.blockAlign)

        var wav = Data(capacity: headerSize + payloadCount)
        appendWAVHeader(
            to: &wav,
            payloadByteCount: payloadCount,
            sampleRate: params.sampleRate,
            channels: params.channels,
            blockAlign: params.blockAlign,
            byteRate: params.byteRate
        )
        if payloadCount == pcmData.count {
            wav.append(pcmData)
        } else {
            wav.append(pcmData.prefix(payloadCount))
        }
        return wav
    }

    /// Encodes an array of signed 16-bit PCM samples into a RIFF/WAVE container
    /// using a single-allocation direct memcpy fast path on little-endian hosts.
    public static func encode(
        samples: [Int16],
        sampleRate: Int = defaultSampleRate,
        channels: Int = defaultChannels
    ) -> Data {
        let params = clampedFormatParameters(sampleRate: sampleRate, channels: channels)
        let rawByteCount = samples.count * MemoryLayout<Int16>.size
        let payloadCount = clampedPayloadByteCount(rawByteCount, blockAlign: params.blockAlign)

        var wav = Data(capacity: headerSize + payloadCount)
        appendWAVHeader(
            to: &wav,
            payloadByteCount: payloadCount,
            sampleRate: params.sampleRate,
            channels: params.channels,
            blockAlign: params.blockAlign,
            byteRate: params.byteRate
        )

        #if _endian(little)
        samples.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress, payloadCount > 0 else { return }
            wav.append(baseAddress.assumingMemoryBound(to: UInt8.self), count: payloadCount)
        }
        #else
        let sampleLimit = payloadCount / MemoryLayout<Int16>.size
        for sample in samples.prefix(sampleLimit) {
            var le = sample.littleEndian
            withUnsafeBytes(of: &le) { bytes in
                wav.append(contentsOf: bytes)
            }
        }
        #endif

        return wav
    }

    /// Computes audio duration in seconds from raw PCM16LE byte count using overflow-safe Double arithmetic.
    public static func durationSeconds(
        pcmByteCount: Int,
        sampleRate: Int = defaultSampleRate,
        channels: Int = defaultChannels
    ) -> Double {
        guard pcmByteCount > 0 else { return 0.0 }
        let safeSampleRate = Double(max(1, sampleRate))
        let safeChannels = Double(max(1, channels))
        let bytesPerSecond = safeSampleRate * safeChannels * Double(bytesPerSample)
        guard bytesPerSecond.isFinite && bytesPerSecond > 0 else { return 0.0 }
        return Double(pcmByteCount) / bytesPerSecond
    }

    // MARK: - Private Helpers

    private static func clampedFormatParameters(
        sampleRate: Int,
        channels: Int
    ) -> (sampleRate: UInt32, channels: UInt16, blockAlign: Int, byteRate: UInt32) {
        let clampedChannels = min(max(1, channels), maxChannels)
        let blockAlign = clampedChannels * bytesPerSample
        let maxSampleRate = Int(UInt32.max) / blockAlign
        let clampedSampleRate = min(max(1, sampleRate), maxSampleRate)
        let byteRate = UInt32(clampedSampleRate) * UInt32(blockAlign)
        return (
            sampleRate: UInt32(clampedSampleRate),
            channels: UInt16(clampedChannels),
            blockAlign: blockAlign,
            byteRate: byteRate
        )
    }

    private static func clampedPayloadByteCount(_ rawCount: Int, blockAlign: Int) -> Int {
        let safeCount = max(0, rawCount)
        let maxPayloadSize = Int(UInt32.max) - 36
        guard safeCount > maxPayloadSize else { return safeCount }
        return maxPayloadSize - (maxPayloadSize % blockAlign)
    }

    private static func appendWAVHeader(
        to wav: inout Data,
        payloadByteCount: Int,
        sampleRate: UInt32,
        channels: UInt16,
        blockAlign: Int,
        byteRate: UInt32
    ) {
        let dataChunkSize = UInt32(payloadByteCount)
        let riffChunkSize = UInt32(36) &+ dataChunkSize

        wav.append(contentsOf: [0x52, 0x49, 0x46, 0x46]) // "RIFF"
        appendLittleEndian(riffChunkSize, to: &wav)
        wav.append(contentsOf: [0x57, 0x41, 0x56, 0x45]) // "WAVE"

        wav.append(contentsOf: [0x66, 0x6D, 0x74, 0x20]) // "fmt "
        appendLittleEndian(UInt32(16), to: &wav)         // PCM fmt chunk size
        appendLittleEndian(UInt16(1), to: &wav)          // AudioFormat = 1 (linear PCM)
        appendLittleEndian(channels, to: &wav)
        appendLittleEndian(sampleRate, to: &wav)
        appendLittleEndian(byteRate, to: &wav)
        appendLittleEndian(UInt16(blockAlign), to: &wav)
        appendLittleEndian(UInt16(bitsPerSample), to: &wav)

        wav.append(contentsOf: [0x64, 0x61, 0x74, 0x61]) // "data"
        appendLittleEndian(dataChunkSize, to: &wav)
    }

    private static func appendLittleEndian<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { bytes in
            data.append(contentsOf: bytes)
        }
    }
}
