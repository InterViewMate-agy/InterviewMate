import AVFoundation
import CoreAudio
import CoreMedia
import Foundation
import os

/// Thread-safe rolling ring buffer for 16 kHz mono signed 16-bit little-endian PCM audio,
/// with normalized RMS energy measurement, saturated mixing, and standard RIFF/WAVE export.
public final class PCMResamplerRingBuffer: Sendable {
    public static let targetSampleRate: Int = 16_000
    public static let targetChannels: Int = 1
    public static let bytesPerSample: Int = 2
    /// ~100 ms of 16 kHz mono Int16LE PCM = 1,600 samples = 3,200 bytes.
    public static let defaultChunkByteCount: Int = 3_200

    private struct SendableAudioFormatBox: @unchecked Sendable {
        let format: AVAudioFormat
    }

    private static let cached16kMonoFloat32FormatBox = SendableAudioFormatBox(
        format: AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Double(PCMResamplerRingBuffer.targetSampleRate),
            channels: 1,
            interleaved: false
        )!
    )

    private struct RingState {
        var storage: [UInt8]
        var writeIndex: Int = 0
        var count: Int = 0

        init(capacityBytes: Int) {
            self.storage = [UInt8](repeating: 0, count: max(capacityBytes, 2))
        }

        mutating func append(_ bytes: UnsafeRawBufferPointer) {
            let cap = storage.count
            guard cap > 0, !bytes.isEmpty else { return }

            if bytes.count >= cap {
                let startOffset = bytes.count - cap
                storage.withUnsafeMutableBytes { dst in
                    guard let dstBase = dst.baseAddress, let srcBase = bytes.baseAddress else { return }
                    memcpy(dstBase, srcBase.advanced(by: startOffset), cap)
                }
                writeIndex = 0
                count = cap
                return
            }

            let firstPart = min(bytes.count, cap - writeIndex)
            let remaining = bytes.count - firstPart
            storage.withUnsafeMutableBytes { dst in
                guard let dstBase = dst.baseAddress, let srcBase = bytes.baseAddress else { return }
                memcpy(dstBase.advanced(by: writeIndex), srcBase, firstPart)
                if remaining > 0 {
                    memcpy(dstBase, srcBase.advanced(by: firstPart), remaining)
                }
            }
            writeIndex = (writeIndex + bytes.count) % cap
            count = min(count + bytes.count, cap)
        }

        func readTail(byteCount requested: Int) -> Data {
            let available = min(count, requested)
            // Keep sample-aligned to 2-byte Int16 frames.
            let aligned = available - (available % PCMResamplerRingBuffer.bytesPerSample)
            guard aligned > 0 else { return Data() }

            let cap = storage.count
            let start = (writeIndex - aligned + cap) % cap
            var result = Data(capacity: aligned)

            let firstPart = min(aligned, cap - start)
            storage.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                result.append(base.advanced(by: start).assumingMemoryBound(to: UInt8.self), count: firstPart)
                let remaining = aligned - firstPart
                if remaining > 0 {
                    result.append(base.assumingMemoryBound(to: UInt8.self), count: remaining)
                }
            }
            return result
        }

        mutating func clear() {
            writeIndex = 0
            count = 0
        }
    }

    public let sampleRate: Int
    public let maxDurationSeconds: Double
    public let capacityBytes: Int
    private let stateLock: OSAllocatedUnfairLock<RingState>

    public init(
        sampleRate: Int = PCMResamplerRingBuffer.targetSampleRate,
        maxDurationSeconds: Double = 20.0
    ) {
        let clampedRate = min(max(sampleRate, 8_000), 384_000)
        let finiteDuration = maxDurationSeconds.isFinite ? maxDurationSeconds : 20.0
        let clampedDuration = min(max(finiteDuration, 1.0), 3_600.0)
        let rawCapacity = Int((Double(clampedRate) * clampedDuration).rounded()) * Self.bytesPerSample
        let alignedCapacity = max(rawCapacity - (rawCapacity % Self.bytesPerSample), Self.bytesPerSample)

        self.sampleRate = clampedRate
        self.maxDurationSeconds = clampedDuration
        self.capacityBytes = alignedCapacity
        self.stateLock = OSAllocatedUnfairLock(initialState: RingState(capacityBytes: alignedCapacity))
    }

    public var bufferedByteCount: Int {
        stateLock.withLock { $0.count }
    }

    public var bufferedDurationSeconds: Double {
        let bytes = bufferedByteCount
        return Double(bytes) / Double(sampleRate * Self.bytesPerSample)
    }

    public func append(pcm16LEData data: Data) {
        guard !data.isEmpty else { return }
        stateLock.withLock { state in
            data.withUnsafeBytes { raw in
                state.append(raw)
            }
        }
    }

    public func append(int16Samples: [Int16]) {
        guard !int16Samples.isEmpty else { return }
        var leData = Data(capacity: int16Samples.count * 2)
        for sample in int16Samples {
            var le = sample.littleEndian
            withUnsafeBytes(of: &le) { leData.append(contentsOf: $0) }
        }
        append(pcm16LEData: leData)
    }

    public func append(floatSamples: [Float]) {
        guard !floatSamples.isEmpty else { return }
        let pcm = Self.float32ToInt16LE(floatSamples)
        append(pcm16LEData: pcm)
    }

    public func recentPCMData(seconds: Double) -> Data {
        guard seconds.isFinite, seconds > 0 else { return Data() }
        let clamped = min(seconds, maxDurationSeconds)
        let requestedBytes = Int((Double(sampleRate) * clamped).rounded()) * Self.bytesPerSample
        return stateLock.withLock { state in
            state.readTail(byteCount: requestedBytes)
        }
    }

    public func recentWAVData(seconds: Double) -> Data? {
        let pcm = recentPCMData(seconds: seconds)
        guard !pcm.isEmpty else { return nil }
        return Self.encodeWAV(pcm16LEData: pcm, sampleRate: sampleRate, channels: Self.targetChannels)
    }

    public func clear() {
        stateLock.withLock { $0.clear() }
    }

    // MARK: - Pure Signal, Saturated Mixing & WAV Utilities

    /// Mixes two mono signed 16-bit little-endian PCM streams aligned at their most recent sample
    /// (tail-aligned) using saturated `Int16` summation.
    public static func mixMonoInt16LE(_ lhs: Data, _ rhs: Data) -> Data {
        let lhsSamples = lhs.count / 2
        let rhsSamples = rhs.count / 2
        if lhsSamples == 0 { return rhs.prefix(rhsSamples * 2) }
        if rhsSamples == 0 { return lhs.prefix(lhsSamples * 2) }

        let totalSamples = max(lhsSamples, rhsSamples)
        let lhsOffset = totalSamples - lhsSamples
        let rhsOffset = totalSamples - rhsSamples

        var output = Data(count: totalSamples * 2)
        output.withUnsafeMutableBytes { outRaw in
            lhs.withUnsafeBytes { lhsRaw in
                rhs.withUnsafeBytes { rhsRaw in
                    guard let outBytes = outRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                          let lhsBytes = lhsRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                          let rhsBytes = rhsRaw.baseAddress?.assumingMemoryBound(to: UInt8.self)
                    else {
                        return
                    }

                    for i in 0..<totalSamples {
                        var sum: Int32 = 0
                        if i >= lhsOffset {
                            let idx = (i - lhsOffset) * 2
                            let sample = Int16(bitPattern: UInt16(lhsBytes[idx]) | (UInt16(lhsBytes[idx + 1]) << 8))
                            sum += Int32(sample)
                        }
                        if i >= rhsOffset {
                            let idx = (i - rhsOffset) * 2
                            let sample = Int16(bitPattern: UInt16(rhsBytes[idx]) | (UInt16(rhsBytes[idx + 1]) << 8))
                            sum += Int32(sample)
                        }
                        let clamped = Int16(max(Int32(Int16.min), min(Int32(Int16.max), sum)))
                        let bits = UInt16(bitPattern: clamped)
                        outBytes[i * 2] = UInt8(bits & 0xFF)
                        outBytes[i * 2 + 1] = UInt8((bits >> 8) & 0xFF)
                    }
                }
            }
        }
        return output
    }

    /// Computes normalized RMS energy (`0.0 ... 1.0`) for mono signed 16-bit little-endian PCM bytes.
    public static func computeRMS(pcm16LEData data: Data) -> Float {
        let sampleCount = data.count / 2
        guard sampleCount > 0 else { return 0 }

        var sumSquares: Double = 0
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            let bytePtr = base.assumingMemoryBound(to: UInt8.self)
            for i in 0..<sampleCount {
                let lo = UInt16(bytePtr[i * 2])
                let hi = UInt16(bytePtr[i * 2 + 1]) << 8
                let sample = Int16(bitPattern: lo | hi)
                let normalized = Double(sample) / 32768.0
                sumSquares += normalized * normalized
            }
        }
        let rms = sqrt(sumSquares / Double(sampleCount))
        guard rms.isFinite else { return 0 }
        return Float(min(max(rms, 0.0), 1.0))
    }

    /// Computes normalized RMS energy (`0.0 ... 1.0`) for Float32 samples, safely treating
    /// non-finite (`NaN` / `±Inf`) samples as `0.0`.
    public static func computeRMS(floatSamples: UnsafeBufferPointer<Float>) -> Float {
        guard !floatSamples.isEmpty else { return 0 }
        var sumSquares: Double = 0
        for sample in floatSamples {
            let safe = sample.isFinite ? Double(sample) : 0.0
            sumSquares += safe * safe
        }
        let rms = sqrt(sumSquares / Double(floatSamples.count))
        guard rms.isFinite else { return 0 }
        return Float(min(max(rms, 0.0), 1.0))
    }

    /// Converts Float32 samples in `-1.0 ... 1.0` into signed 16-bit little-endian PCM data,
    /// safely clamping non-finite (`NaN` / `±Inf`) values to `0`.
    public static func float32ToInt16LE(_ samples: [Float]) -> Data {
        var data = Data(capacity: samples.count * 2)
        for sample in samples {
            let safeSample: Float = sample.isFinite ? sample : 0.0
            let clamped = min(max(safeSample, -1.0), 1.0)
            let scaled = clamped >= 1.0 ? Float(Int16.max) : clamped * 32768.0
            let intSample = Int16(max(Float(Int16.min), min(Float(Int16.max), scaled)))
            var le = intSample.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        return data
    }

    /// Wraps raw signed 16-bit little-endian PCM bytes in a standard 44-byte RIFF/WAVE header.
    public static func encodeWAV(
        pcm16LEData: Data,
        sampleRate: Int = PCMResamplerRingBuffer.targetSampleRate,
        channels: Int = PCMResamplerRingBuffer.targetChannels
    ) -> Data {
        let bitsPerSample: UInt16 = 16
        let channelCount = UInt16(min(max(channels, 1), Int(UInt16.max) / 2))
        let blockAlign = channelCount * (bitsPerSample / 8)
        let maxRate = max(8_000, Int(UInt32.max) / Int(blockAlign))
        let rate = UInt32(min(max(sampleRate, 8_000), maxRate))
        let byteRate = rate * UInt32(blockAlign)
        let dataSize = UInt32(min(pcm16LEData.count, Int(UInt32.max) - 36))
        let riffChunkSize = 36 + dataSize

        var wav = Data(capacity: 44 + Int(dataSize))
        wav.append(contentsOf: [0x52, 0x49, 0x46, 0x46]) // "RIFF"
        appendLittleEndian(riffChunkSize, to: &wav)
        wav.append(contentsOf: [0x57, 0x41, 0x56, 0x45]) // "WAVE"
        wav.append(contentsOf: [0x66, 0x6D, 0x74, 0x20]) // "fmt "
        appendLittleEndian(UInt32(16), to: &wav)         // PCM subchunk size
        appendLittleEndian(UInt16(1), to: &wav)          // Linear PCM format
        appendLittleEndian(channelCount, to: &wav)
        appendLittleEndian(rate, to: &wav)
        appendLittleEndian(byteRate, to: &wav)
        appendLittleEndian(blockAlign, to: &wav)
        appendLittleEndian(bitsPerSample, to: &wav)
        wav.append(contentsOf: [0x64, 0x61, 0x74, 0x61]) // "data"
        appendLittleEndian(dataSize, to: &wav)
        wav.append(pcm16LEData.prefix(Int(dataSize)))
        return wav
    }

    /// Converts 16 kHz mono Int16LE PCM data into a Float32 `AVAudioPCMBuffer` suitable
    /// for `SFSpeechAudioBufferRecognitionRequest.append(_:)`.
    public static func makeFloat32PCMBuffer(
        fromPCM16LE data: Data,
        sampleRate: Double = Double(PCMResamplerRingBuffer.targetSampleRate)
    ) -> AVAudioPCMBuffer? {
        let frameCount = data.count / 2
        guard frameCount > 0,
              frameCount <= Int(UInt32.max),
              sampleRate.isFinite,
              sampleRate > 0
        else { return nil }

        let format: AVAudioFormat?
        if sampleRate == Double(Self.targetSampleRate) {
            format = Self.cached16kMonoFloat32FormatBox.format
        } else {
            format = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: sampleRate,
                channels: 1,
                interleaved: false
            )
        }

        guard let resolvedFormat = format,
              let buffer = AVAudioPCMBuffer(
                  pcmFormat: resolvedFormat,
                  frameCapacity: AVAudioFrameCount(frameCount)
              ),
              let channelData = buffer.floatChannelData?[0]
        else {
            return nil
        }

        buffer.frameLength = AVAudioFrameCount(frameCount)
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            let bytePtr = base.assumingMemoryBound(to: UInt8.self)
            for i in 0..<frameCount {
                let lo = UInt16(bytePtr[i * 2])
                let hi = UInt16(bytePtr[i * 2 + 1]) << 8
                let sample = Int16(bitPattern: lo | hi)
                channelData[i] = Float(sample) / 32768.0
            }
        }
        return buffer
    }

    private static func appendLittleEndian<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
}

// MARK: - Lightweight Sendable CoreAudio Copy Packet

struct CopiedCoreAudioPacket: Sendable {
    let asbd: AudioStreamBasicDescription
    let channelBuffers: [Data]
    let frameCount: UInt32
}

// MARK: - Resampler & 100ms Chunk Accumulator

/// Stateful `AVAudioConverter`-backed resampler converting arbitrary input audio buffers
/// to 16 kHz mono signed 16-bit little-endian PCM.
/// Must be confined to a single serial queue (never shared concurrently without synchronization).
final class AudioPCMResampler {
    private struct ASBDKey: Equatable {
        let sampleRate: Double
        let formatID: AudioFormatID
        let formatFlags: AudioFormatFlags
        let bytesPerPacket: UInt32
        let framesPerPacket: UInt32
        let bytesPerFrame: UInt32
        let channelsPerFrame: UInt32
        let bitsPerChannel: UInt32

        init(_ asbd: AudioStreamBasicDescription) {
            self.sampleRate = asbd.mSampleRate
            self.formatID = asbd.mFormatID
            self.formatFlags = asbd.mFormatFlags
            self.bytesPerPacket = asbd.mBytesPerPacket
            self.framesPerPacket = asbd.mFramesPerPacket
            self.bytesPerFrame = asbd.mBytesPerFrame
            self.channelsPerFrame = asbd.mChannelsPerFrame
            self.bitsPerChannel = asbd.mBitsPerChannel
        }
    }

    private let targetFormat: AVAudioFormat
    private var converter: AVAudioConverter?
    private var cachedInputFormat: AVAudioFormat?
    private var cachedASBDKey: ASBDKey?
    private var cachedASBDFormat: AVAudioFormat?

    init(targetSampleRate: Double = Double(PCMResamplerRingBuffer.targetSampleRate)) {
        self.targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: targetSampleRate,
            channels: 1,
            interleaved: true
        )!
    }

    /// Clears internal converter filter state between capture sessions so old audio tails never bleed.
    func reset() {
        converter?.reset()
    }

    func resampleToPCM16kMonoLE(_ inputBuffer: AVAudioPCMBuffer) -> Data {
        let inputFormat = inputBuffer.format
        guard inputBuffer.frameLength > 0,
              inputFormat.sampleRate.isFinite,
              inputFormat.sampleRate > 0,
              inputFormat.channelCount > 0
        else {
            return Data()
        }

        // Fast path if input is already 16kHz mono Int16.
        if inputFormat.sampleRate == targetFormat.sampleRate,
           inputFormat.channelCount == 1,
           inputFormat.commonFormat == .pcmFormatInt16,
           let int16Ptr = inputBuffer.int16ChannelData?[0]
        {
            return Data(bytes: int16Ptr, count: Int(inputBuffer.frameLength) * 2)
        }

        if cachedInputFormat != inputFormat || converter == nil {
            converter = AVAudioConverter(from: inputFormat, to: targetFormat)
            converter?.downmix = true
            cachedInputFormat = inputFormat
        }

        guard let converter else {
            return fallbackResample(inputBuffer)
        }

        let ratio = targetFormat.sampleRate / inputFormat.sampleRate
        let rawEstimated = ceil(Double(inputBuffer.frameLength) * ratio)
        guard rawEstimated.isFinite, rawEstimated >= 0 else {
            return fallbackResample(inputBuffer)
        }
        let maxSafeFrames = Double(UInt32.max - 64)
        let clampedEstimated = AVAudioFrameCount(min(rawEstimated, maxSafeFrames))
        let estimatedFrames = max(clampedEstimated + 32, 64)
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: estimatedFrames) else {
            return Data()
        }

        var error: NSError?
        var provided = false
        let status = converter.convert(to: outputBuffer, error: &error) { _, outStatus in
            if provided {
                outStatus.pointee = .noDataNow
                return nil
            }
            provided = true
            outStatus.pointee = .haveData
            return inputBuffer
        }

        guard status != .error, error == nil, outputBuffer.frameLength > 0 else {
            return fallbackResample(inputBuffer)
        }

        let audioBuffer = outputBuffer.audioBufferList.pointee.mBuffers
        guard let mData = audioBuffer.mData else { return Data() }
        let byteCount = Int(outputBuffer.frameLength) * 2
        return Data(bytes: mData, count: min(byteCount, Int(audioBuffer.mDataByteSize)))
    }

    func resampleCopiedPacket(_ packet: CopiedCoreAudioPacket) -> Data {
        guard packet.frameCount > 0,
              let format = cachedFormat(for: packet.asbd),
              let pcmBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(packet.frameCount))
        else {
            return Data()
        }

        pcmBuffer.frameLength = AVAudioFrameCount(packet.frameCount)
        let destBuffers = UnsafeMutableAudioBufferListPointer(pcmBuffer.mutableAudioBufferList)

        for index in 0..<destBuffers.count {
            guard let dstData = destBuffers[index].mData else { continue }
            let dstByteSize = Int(destBuffers[index].mDataByteSize)
            guard dstByteSize > 0 else { continue }

            if index < packet.channelBuffers.count {
                let src = packet.channelBuffers[index]
                let copyBytes = min(src.count, dstByteSize)
                if copyBytes > 0 {
                    src.withUnsafeBytes { raw in
                        if let srcBase = raw.baseAddress {
                            _ = memcpy(dstData, srcBase, copyBytes)
                        } else {
                            _ = memset(dstData, 0, copyBytes)
                        }
                    }
                }
                if copyBytes < dstByteSize {
                    memset(dstData.advanced(by: copyBytes), 0, dstByteSize - copyBytes)
                }
            } else {
                memset(dstData, 0, dstByteSize)
            }
        }

        return resampleToPCM16kMonoLE(pcmBuffer)
    }

    func resampleCoreAudioBufferList(
        _ bufferList: UnsafePointer<AudioBufferList>,
        asbd: AudioStreamBasicDescription
    ) -> Data {
        guard asbd.mSampleRate > 0,
              asbd.mChannelsPerFrame > 0,
              asbd.mBytesPerFrame > 0,
              let format = cachedFormat(for: asbd)
        else {
            return Data()
        }

        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: bufferList))
        guard let firstBuffer = buffers.first, firstBuffer.mDataByteSize > 0 else {
            return Data()
        }

        let frameCount = AVAudioFrameCount(firstBuffer.mDataByteSize / asbd.mBytesPerFrame)
        guard frameCount > 0,
              let pcmBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount)
        else {
            return Data()
        }
        pcmBuffer.frameLength = frameCount

        let destBuffers = UnsafeMutableAudioBufferListPointer(pcmBuffer.mutableAudioBufferList)
        for index in 0..<destBuffers.count {
            guard let dstData = destBuffers[index].mData else { continue }
            let dstByteSize = Int(destBuffers[index].mDataByteSize)
            guard dstByteSize > 0 else { continue }

            if index < buffers.count, let srcData = buffers[index].mData {
                let copyBytes = min(Int(buffers[index].mDataByteSize), dstByteSize)
                if copyBytes > 0 {
                    memcpy(dstData, srcData, copyBytes)
                }
                if copyBytes < dstByteSize {
                    memset(dstData.advanced(by: copyBytes), 0, dstByteSize - copyBytes)
                }
            } else {
                memset(dstData, 0, dstByteSize)
            }
        }

        return resampleToPCM16kMonoLE(pcmBuffer)
    }

    func resampleCMSampleBuffer(_ sampleBuffer: CMSampleBuffer) -> Data {
        guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc)
        else {
            return Data()
        }

        var blockBuffer: CMBlockBuffer?
        var neededSize: Int = 0
        let sizeStatus = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: &neededSize,
            bufferListOut: nil,
            bufferListSize: 0,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            blockBufferOut: nil
        )
        guard sizeStatus == noErr, neededSize > 0 else { return Data() }

        let rawStorage = UnsafeMutableRawPointer.allocate(
            byteCount: neededSize,
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawStorage.deallocate() }
        let ablPtr = rawStorage.assumingMemoryBound(to: AudioBufferList.self)

        let fetchStatus = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: ablPtr,
            bufferListSize: neededSize,
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &blockBuffer
        )
        guard fetchStatus == noErr else { return Data() }

        // Keep `blockBuffer` alive across `resampleCoreAudioBufferList` so release ARC
        // cannot free backing storage before `memcpy`.
        return withExtendedLifetime(blockBuffer) {
            resampleCoreAudioBufferList(ablPtr, asbd: asbdPtr.pointee)
        }
    }

    /// Fallback Float32 linear resampler that honors `AVAudioPCMBuffer.stride` (interleaved & non-interleaved)
    /// and clamps non-finite values safely to `0`.
    internal func fallbackResample(_ inputBuffer: AVAudioPCMBuffer) -> Data {
        guard let channelData = inputBuffer.floatChannelData else { return Data() }
        let inFrames = Int(inputBuffer.frameLength)
        let channels = Int(inputBuffer.format.channelCount)
        let inRate = inputBuffer.format.sampleRate
        guard inFrames > 0, channels > 0, inRate.isFinite, inRate > 0 else { return Data() }

        let stride = max(inputBuffer.stride, 1)
        var mono = [Float](repeating: 0, count: inFrames)
        if inputBuffer.format.isInterleaved {
            // Interleaved buffers expose a single channel pointer with all channels interleaved.
            let interleavedPtr = channelData[0]
            for f in 0..<inFrames {
                var sum: Float = 0
                let baseOffset = f * stride
                for c in 0..<channels {
                    let s = interleavedPtr[baseOffset + c]
                    sum += s.isFinite ? s : 0.0
                }
                mono[f] = sum / Float(channels)
            }
        } else {
            for f in 0..<inFrames {
                var sum: Float = 0
                let idx = f * stride
                for c in 0..<channels {
                    let s = channelData[c][idx]
                    sum += s.isFinite ? s : 0.0
                }
                mono[f] = sum / Float(channels)
            }
        }

        let rawOutFrames = (Double(inFrames) * targetFormat.sampleRate / inRate).rounded()
        guard rawOutFrames.isFinite, rawOutFrames >= 0 else { return Data() }
        let maxReasonableFrames = Double(max(inFrames, 1)) * 64.0
        let outFrames = max(Int(min(rawOutFrames, maxReasonableFrames)), 1)
        var resampled = [Float](repeating: 0, count: outFrames)
        let step = Double(inFrames) / Double(outFrames)
        for i in 0..<outFrames {
            let pos = Double(i) * step
            let idx0 = min(Int(pos), inFrames - 1)
            let idx1 = min(idx0 + 1, inFrames - 1)
            let frac = Float(pos - Double(idx0))
            resampled[i] = mono[idx0] * (1.0 - frac) + mono[idx1] * frac
        }
        return PCMResamplerRingBuffer.float32ToInt16LE(resampled)
    }

    private func cachedFormat(for asbd: AudioStreamBasicDescription) -> AVAudioFormat? {
        guard asbd.mSampleRate.isFinite,
              asbd.mSampleRate > 0,
              asbd.mChannelsPerFrame > 0,
              asbd.mBytesPerFrame > 0
        else {
            return nil
        }
        let key = ASBDKey(asbd)
        if cachedASBDKey == key, let existing = cachedASBDFormat {
            return existing
        }
        var mutableASBD = asbd
        guard let created = AVAudioFormat(streamDescription: &mutableASBD) else {
            return nil
        }
        cachedASBDKey = key
        cachedASBDFormat = created
        return created
    }
}

/// Accumulates 16 kHz mono Int16LE PCM into ~100ms chunks (`3,200` bytes).
struct PCMChunkAccumulator {
    let chunkSizeBytes: Int
    private var pending = Data()

    init(chunkSizeBytes: Int = PCMResamplerRingBuffer.defaultChunkByteCount) {
        self.chunkSizeBytes = max(chunkSizeBytes - (chunkSizeBytes % 2), 2)
    }

    /// Number of buffered bytes not yet emitted as a full chunk.
    var pendingByteCount: Int {
        pending.count
    }

    /// Start index of the pending buffer. Stays `0` after every `append` so consumed
    /// bytes never accumulate in the backing storage of a long-running capture session.
    var pendingStartIndex: Int {
        pending.startIndex
    }

    mutating func append(_ pcmData: Data) -> [Data] {
        guard !pcmData.isEmpty else { return [] }
        pending.append(pcmData)

        var emitted: [Data] = []
        var offset = pending.startIndex
        while pending.endIndex - offset >= chunkSizeBytes {
            let next = offset + chunkSizeBytes
            emitted.append(Data(pending[offset..<next]))
            offset = next
        }
        if offset != pending.startIndex {
            // `Data.removeFirst(_:)` only re-slices (it never frees the consumed prefix), so a
            // capture session would retain every byte ever appended. Copy the < 1 chunk
            // remainder into fresh zero-based storage instead.
            pending = Data(pending[offset..<pending.endIndex])
        }
        return emitted
    }

    mutating func reset() {
        pending.removeAll(keepingCapacity: false)
    }

    mutating func flushRemainder() -> Data? {
        guard pending.count >= 2 else {
            pending.removeAll(keepingCapacity: false)
            return nil
        }
        let aligned = pending.count - (pending.count % 2)
        let chunk = Data(pending.prefix(aligned))
        pending.removeAll(keepingCapacity: false)
        return chunk
    }
}
