import AppKit
import AVFoundation
import CoreGraphics
import CoreText
import Darwin
import Foundation
import XCTest
@testable import InterviewMatePlatform

final class PlatformHardeningRegressionTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("InterviewMateHardeningTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    // MARK: - 1. Carbon Token Registry Safe Dealloc & Teardown

    @MainActor
    func testCarbonHotKeyWeakTokenRegistryCleansUpOnDeinitWithoutUAF() throws {
        let baselineCount = CarbonHotKeyService.activeRegistryEntryCount
        var capturedToken: UInt?

        do {
            let service = CarbonHotKeyService()
            try service.registerDefaults { _ in }
            capturedToken = service.activeRegistryToken
            XCTAssertNotNil(capturedToken)
            if let token = capturedToken {
                XCTAssertTrue(CarbonHotKeyService.lookupService(forToken: token) === service)
            }
            XCTAssertEqual(CarbonHotKeyService.activeRegistryEntryCount, baselineCount + 1)
            // Intentionally drop `service` without calling `unregisterAll()` to verify `deinit`.
        }

        let token = try XCTUnwrap(capturedToken)
        XCTAssertNil(CarbonHotKeyService.lookupService(forToken: token))
        XCTAssertEqual(CarbonHotKeyService.activeRegistryEntryCount, baselineCount)
    }

    // MARK: - 2. Audio NaN/Inf Safety, Interleaved Stride & .both Saturated Mixing

    func testPCMResamplerHandlesNaNAndInfinitySafely() {
        let samples: [Float] = [.nan, .infinity, -.infinity, 0.5, -0.5]
        let pcm = PCMResamplerRingBuffer.float32ToInt16LE(samples)
        XCTAssertEqual(pcm.count, samples.count * 2)

        // First 3 non-finite samples must encode as 0; samples 3 & 4 encode as +/-16384.
        XCTAssertEqual(readInt16LE(pcm, sampleIndex: 0), 0)
        XCTAssertEqual(readInt16LE(pcm, sampleIndex: 1), 0)
        XCTAssertEqual(readInt16LE(pcm, sampleIndex: 2), 0)
        XCTAssertEqual(readInt16LE(pcm, sampleIndex: 3), 16_384)
        XCTAssertEqual(readInt16LE(pcm, sampleIndex: 4), -16_384)

        let rms = samples.withUnsafeBufferPointer { PCMResamplerRingBuffer.computeRMS(floatSamples: $0) }
        XCTAssertTrue(rms.isFinite)
        XCTAssertGreaterThan(rms, 0.25)
        XCTAssertLessThan(rms, 0.40)
    }

    func testFallbackResamplerHonorsInterleavedStereoStride() throws {
        let format = try XCTUnwrap(
            AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: 48_000,
                channels: 2,
                interleaved: true
            )
        )
        let frameCount: AVAudioFrameCount = 480 // 10ms at 48kHz -> 160 frames at 16kHz
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount))
        buffer.frameLength = frameCount
        XCTAssertEqual(buffer.stride, 2)

        let ptr = try XCTUnwrap(buffer.floatChannelData?[0])
        for f in 0..<Int(frameCount) {
            ptr[f * 2] = 0.5      // Left
            ptr[f * 2 + 1] = 0.5  // Right
        }

        let resampler = AudioPCMResampler(targetSampleRate: 16_000)
        let pcm = resampler.fallbackResample(buffer)
        XCTAssertEqual(pcm.count, 160 * 2)
        // Average of 0.5 and 0.5 is 0.5 -> ~16384 across all resampled mono frames.
        for i in 0..<160 {
            XCTAssertEqual(Double(readInt16LE(pcm, sampleIndex: i)), 16_384.0, accuracy: 2.0)
        }
    }

    func testBothModePerSpeakerRingBuffersSaturateMixWithoutTimeConcatenation() throws {
        let interviewer = PCMResamplerRingBuffer(sampleRate: 16_000, maxDurationSeconds: 5.0)
        let candidate = PCMResamplerRingBuffer(sampleRate: 16_000, maxDurationSeconds: 5.0)

        // 1 second each (16,000 samples). Positive saturation + negative saturation + tail alignment.
        interviewer.append(int16Samples: [Int16](repeating: 25_000, count: 16_000))
        candidate.append(int16Samples: [Int16](repeating: 25_000, count: 8_000)) // only last 0.5s

        let wav = try XCTUnwrap(
            CoreAudioAndMicStreamService.exportMixedWAV(
                interviewerBuffer: interviewer,
                candidateBuffer: candidate,
                seconds: 2.0
            )
        )

        // Output must be 1.0 second (16,000 samples = 32,000 PCM bytes), NOT 1.5s concatenated!
        XCTAssertEqual(wav.count, 44 + 16_000 * 2)
        let pcm = wav.subdata(in: 44..<wav.count)
        // First 0.5s: interviewer only -> 25,000.
        XCTAssertEqual(readInt16LE(pcm, sampleIndex: 0), 25_000)
        // Last 0.5s (tail-aligned): 25,000 + 25,000 saturates cleanly to Int16.max (32,767).
        XCTAssertEqual(readInt16LE(pcm, sampleIndex: 15_999), Int16.max)

        // Verify negative saturation as well.
        let negA = PCMResamplerRingBuffer.float32ToInt16LE([-0.9, -0.9])
        let negB = PCMResamplerRingBuffer.float32ToInt16LE([-0.9, -0.9])
        let negMixed = PCMResamplerRingBuffer.mixMonoInt16LE(negA, negB)
        XCTAssertEqual(readInt16LE(negMixed, sampleIndex: 0), Int16.min)
    }

    // MARK: - 3. ContextMonitor Concealed/Transient Password Skip & Huge Payload Bounds

    func testContextMonitorSkipsConcealedTransientAndAutoGeneratedPasteboardTypes() {
        XCTAssertTrue(ContextMonitorService.shouldIgnorePasteboardTypes(nil))
        XCTAssertTrue(ContextMonitorService.shouldIgnorePasteboardTypes([.png]))
        XCTAssertTrue(
            ContextMonitorService.shouldIgnorePasteboardTypes([
                .string,
                NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"),
            ])
        )
        XCTAssertTrue(
            ContextMonitorService.shouldIgnorePasteboardTypes([
                .string,
                NSPasteboard.PasteboardType("org.nspasteboard.TransientType"),
            ])
        )
        XCTAssertTrue(
            ContextMonitorService.shouldIgnorePasteboardTypes([
                .string,
                NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType"),
            ])
        )
        XCTAssertFalse(ContextMonitorService.shouldIgnorePasteboardTypes([.string]))
    }

    func testContextMonitorRejectsOversizedClipboardAndSlicesUTF8BoundariesCleanly() throws {
        // > 512 KB raw payload must be rejected immediately.
        let oversized = Data(repeating: 0x61, count: ContextMonitorService.maxClipboardRawBytes + 1)
        XCTAssertNil(ContextMonitorService.decodeAndTruncateClipboardData(oversized))

        // Straddle a 4-byte emoji ("😀" = F0 9F 98 80) directly across the 32,768-byte slice boundary.
        var straddled = Data(repeating: 0x61, count: 32_766)
        straddled.append(contentsOf: "😀".utf8) // bytes 32766..32769 (split at 32768!)
        straddled.append(contentsOf: Data(repeating: 0x62, count: 4_000))

        let decoded = try XCTUnwrap(ContextMonitorService.decodeAndTruncateClipboardData(straddled))
        XCTAssertEqual(decoded.count, ContextMonitorService.maxClipboardCharacters)
        XCTAssertTrue(decoded.allSatisfy { $0 == "a" })
    }

    // MARK: - 4. DocumentImportService Symlink/FIFO Rejection & 200-Page PDF Cap

    func testDocumentImportRejectsSymlinksAndFIFOsWithoutHanging() async throws {
        let service = DocumentImportService()

        // Symlink to a real text file must be rejected cleanly (O_NOFOLLOW -> ELOOP).
        let targetURL = tempDir.appendingPathComponent("real.txt")
        try "Valid resume text".write(to: targetURL, atomically: true, encoding: .utf8)
        let symlinkURL = tempDir.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: targetURL)

        do {
            _ = try await service.extractText(from: symlinkURL)
            XCTFail("Expected symlink to be rejected")
        } catch let error as DocumentImportError {
            if case .emptyOrUnreadableDocument(let detail) = error {
                XCTAssertTrue(detail.lowercased().contains("symbolic link"))
            } else {
                XCTFail("Unexpected DocumentImportError for symlink: \(error)")
            }
        }

        // Named FIFO (mkfifo) must NOT block/hang open() and must be rejected as non-regular file.
        let fifoURL = tempDir.appendingPathComponent("pipe.txt")
        XCTAssertEqual(mkfifo(fifoURL.path, 0o600), 0)

        do {
            _ = try await service.extractText(from: fifoURL)
            XCTFail("Expected FIFO to be rejected without hanging")
        } catch let error as DocumentImportError {
            if case .emptyOrUnreadableDocument(let detail) = error {
                XCTAssertTrue(detail.lowercased().contains("regular"))
            } else {
                XCTFail("Unexpected DocumentImportError for FIFO: \(error)")
            }
        }
    }

    func testDocumentImportCapsPDFAt200PagesAndRespectsCharacterLimit() async throws {
        let pdfURL = tempDir.appendingPathComponent("large_205_pages.pdf")
        try createNumberedPDF(at: pdfURL, pageCount: 205)

        let service = DocumentImportService()
        let imported = try await service.extractText(from: pdfURL)

        XCTAssertEqual(imported.pageCount, DocumentImportService.maxPDFPages)
        XCTAssertTrue(imported.text.contains("PageMarker_001"))
        XCTAssertTrue(imported.text.contains("PageMarker_200"))
        XCTAssertFalse(imported.text.contains("PageMarker_201"))
        XCTAssertFalse(imported.text.contains("PageMarker_205"))

        // Also verify characterLimit stops extraction cleanly.
        let tightService = DocumentImportService(characterLimit: 80)
        let tightDoc = try await tightService.extractText(from: pdfURL)
        XCTAssertLessThanOrEqual(tightDoc.text.count, 80)
    }

    // MARK: - 5. StealthPanel defer: true, Drift-Free Enforcement, Narrow Display & System Audio URL

    @MainActor
    func testStealthPanelUsesDeferredWindowAndDriftFreeEnforcement() {
        _ = NSApplication.shared
        let panel = StealthPanel(contentRect: CGRect(x: 100, y: 100, width: 480, height: 420))
        defer { panel.close() }

        // With `defer: true`, no CGSWindow is materialized before ordering on-screen.
        XCTAssertLessThanOrEqual(panel.windowNumber, 0)
        // Steady-state call must report 0 drifted properties (zero redundant WindowServer IPC).
        XCTAssertFalse(panel.enforceStealthAttributes())

        // Introduce deliberate drift and verify repair returns `true` and restores stealth state.
        panel.hasShadow = true
        XCTAssertTrue(panel.enforceStealthAttributes())
        XCTAssertFalse(panel.hasShadow)
        XCTAssertFalse(panel.enforceStealthAttributes())
    }

    @MainActor
    func testStealthWindowControllerNarrowDisplayMinSizeClampingAndPermissionsSystemAudioURL() {
        let narrowDisplay = CGRect(x: 0, y: 0, width: 500, height: 300)
        let clampedWideMin = StealthWindowController.clampedMinSize(
            StealthWindowController.baseMinSize(for: .wideDiff),
            in: narrowDisplay
        )
        XCTAssertEqual(clampedWideMin.width, 500, accuracy: 0.5)
        XCTAssertEqual(clampedWideMin.height, 300, accuracy: 0.5)

        let clampedCompactMin = StealthWindowController.clampedMinSize(
            StealthWindowController.baseMinSize(for: .compactPill),
            in: narrowDisplay
        )
        XCTAssertEqual(clampedCompactMin.width, 420, accuracy: 0.5)
        XCTAssertEqual(clampedCompactMin.height, 44, accuracy: 0.5)

        // PermissionsService must route `.systemAudio` directly to `Privacy_ScreenCapture`.
        let systemAudioURL = PermissionsService.settingsURL(for: .systemAudio)
        XCTAssertEqual(
            systemAudioURL.absoluteString,
            "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        )
    }

    // MARK: - Helpers

    private func readInt16LE(_ data: Data, sampleIndex: Int) -> Int16 {
        let offset = sampleIndex * 2
        let lo = UInt16(data[offset])
        let hi = UInt16(data[offset + 1]) << 8
        return Int16(bitPattern: lo | hi)
    }

    private func createNumberedPDF(at url: URL, pageCount: Int) throws {
        var mediaBox = CGRect(x: 0, y: 0, width: 320, height: 120)
        guard let context = CGContext(url as CFURL, mediaBox: &mediaBox, nil) else {
            throw NSError(domain: "PlatformHardeningRegressionTests", code: 1)
        }
        let font = CTFontCreateWithName("Helvetica" as CFString, 12, nil)
        let attributes: [CFString: Any] = [kCTFontAttributeName: font]

        for page in 1...pageCount {
            context.beginPDFPage(nil)
            let label = String(format: "PageMarker_%03d", page)
            let attr = CFAttributedStringCreate(kCFAllocatorDefault, label as CFString, attributes as CFDictionary)!
            let line = CTLineCreateWithAttributedString(attr)
            context.textMatrix = .identity
            context.textPosition = CGPoint(x: 20, y: 60)
            CTLineDraw(line, context)
            context.endPDFPage()
        }
        context.closePDF()
    }
}
