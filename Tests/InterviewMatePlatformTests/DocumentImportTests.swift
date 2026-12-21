import AppKit
import CoreGraphics
import CoreText
import Foundation
import XCTest
@testable import InterviewMatePlatform

final class DocumentImportTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("InterviewMateDocImportTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    func testExtractTextFromRealMultiPagePDF() async throws {
        let pdfURL = tempDir.appendingPathComponent("candidate_cv.pdf")
        try createSyntheticPDF(
            at: pdfURL,
            pages: [
                "Alex Chen — Staff Distributed Systems Engineer",
                "Led Stripe ledger sharding reducing p99 latency by 42 percent",
            ]
        )

        let service = DocumentImportService()
        let imported = try await service.extractText(from: pdfURL)

        XCTAssertEqual(imported.filename, "candidate_cv.pdf")
        XCTAssertEqual(imported.fileExtension, "pdf")
        XCTAssertEqual(imported.pageCount, 2)
        XCTAssertEqual(imported.characterCount, imported.text.count)
        XCTAssertTrue(imported.text.contains("Alex Chen"))
        XCTAssertTrue(imported.text.contains("Distributed Systems Engineer"))
        XCTAssertTrue(imported.text.contains("Stripe ledger sharding"))
        XCTAssertTrue(imported.text.contains("42 percent"))
    }

    func testExtractTextFromMarkdownAndPlainTextNormalizesCRLFAndBOM() async throws {
        let mdURL = tempDir.appendingPathComponent("resume.md")
        let rawMarkdown = "\u{FEFF}# Projects   \r\n\r\n\r\n- **Payments Gateway**  \r\n  - Handled 50k RPS\r\n\r\n"
        try rawMarkdown.write(to: mdURL, atomically: true, encoding: .utf8)

        let txtURL = tempDir.appendingPathComponent("notes.txt")
        let latin1Data = Data([0x43, 0x61, 0x66, 0xE9, 0x0D, 0x0A, 0x4C, 0x61, 0x74, 0x65, 0x6E, 0x63, 0x79]) // "Café\r\nLatency"
        try latin1Data.write(to: txtURL)

        let service = DocumentImportService()

        let mdDoc = try await service.extractText(from: mdURL)
        XCTAssertEqual(mdDoc.filename, "resume.md")
        XCTAssertEqual(mdDoc.fileExtension, "md")
        XCTAssertNil(mdDoc.pageCount)
        XCTAssertFalse(mdDoc.text.contains("\r"))
        XCTAssertFalse(mdDoc.text.hasPrefix("\u{FEFF}"))
        XCTAssertEqual(mdDoc.text, "# Projects\n\n- **Payments Gateway**\n  - Handled 50k RPS")

        let txtDoc = try await service.extractText(from: txtURL)
        XCTAssertEqual(txtDoc.filename, "notes.txt")
        XCTAssertEqual(txtDoc.fileExtension, "txt")
        XCTAssertNil(txtDoc.pageCount)
        XCTAssertEqual(txtDoc.text, "Café\nLatency")
    }

    func testMissingFileThrowsFileNotFound() async {
        let missingURL = tempDir.appendingPathComponent("does_not_exist.pdf")
        let service = DocumentImportService()

        do {
            _ = try await service.extractText(from: missingURL)
            XCTFail("Expected DocumentImportError.fileNotFound")
        } catch let error as DocumentImportError {
            XCTAssertEqual(error, .fileNotFound)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testUnsupportedFormatThrowsUnsupportedFormat() async throws {
        let docxURL = tempDir.appendingPathComponent("resume.docx")
        try Data("placeholder".utf8).write(to: docxURL)

        let service = DocumentImportService()
        do {
            _ = try await service.extractText(from: docxURL)
            XCTFail("Expected DocumentImportError.unsupportedFormat")
        } catch let error as DocumentImportError {
            XCTAssertEqual(error, .unsupportedFormat("docx"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testOversizedFileThrowsFileTooLarge() async throws {
        XCTAssertEqual(DocumentImportService.maxFileSizeBytes, 10 * 1024 * 1024)

        let largeURL = tempDir.appendingPathComponent("huge.txt")
        try Data(repeating: 0x41, count: 512).write(to: largeURL)

        let service = DocumentImportService(maxBytes: 256)
        do {
            _ = try await service.extractText(from: largeURL)
            XCTFail("Expected DocumentImportError.fileTooLarge")
        } catch let error as DocumentImportError {
            XCTAssertEqual(error, .fileTooLarge(maxBytes: 256))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testCorruptAndScannedEmptyPDFThrowEmptyOrUnreadableDocument() async throws {
        let service = DocumentImportService()

        // 1. Corrupt PDF bytes
        let corruptURL = tempDir.appendingPathComponent("corrupt.pdf")
        try Data("not a real pdf binary".utf8).write(to: corruptURL)

        do {
            _ = try await service.extractText(from: corruptURL)
            XCTFail("Expected DocumentImportError.emptyOrUnreadableDocument for corrupt PDF")
        } catch let error as DocumentImportError {
            if case .emptyOrUnreadableDocument = error {
                // Expected
            } else {
                XCTFail("Unexpected DocumentImportError: \(error)")
            }
        }

        // 2. Valid 1-page PDF with only a vector rectangle (no selectable text, simulating scanned image PDF)
        let imageOnlyURL = tempDir.appendingPathComponent("scanned.pdf")
        try createBlankGraphicPDF(at: imageOnlyURL)

        do {
            _ = try await service.extractText(from: imageOnlyURL)
            XCTFail("Expected DocumentImportError.emptyOrUnreadableDocument for image-only PDF")
        } catch let error as DocumentImportError {
            if case .emptyOrUnreadableDocument(let detail) = error {
                XCTAssertTrue(detail.lowercased().contains("selectable text"))
            } else {
                XCTFail("Unexpected DocumentImportError: \(error)")
            }
        }

        // 3. Whitespace-only text file
        let emptyTxtURL = tempDir.appendingPathComponent("blank.txt")
        try "   \r\n\t  \n ".write(to: emptyTxtURL, atomically: true, encoding: .utf8)

        do {
            _ = try await service.extractText(from: emptyTxtURL)
            XCTFail("Expected DocumentImportError.emptyOrUnreadableDocument for blank text file")
        } catch let error as DocumentImportError {
            if case .emptyOrUnreadableDocument = error {
                // Expected
            } else {
                XCTFail("Unexpected DocumentImportError: \(error)")
            }
        }
    }

    @MainActor
    func testPickAndImportDocumentBlockedWhileLiveThrowsImmediately() async {
        let service = DocumentImportService()
        do {
            _ = try await service.pickAndImportDocument(allowedWhenLive: false)
            XCTFail("Expected DocumentImportError.blockedWhileLive")
        } catch let error as DocumentImportError {
            XCTAssertEqual(error, .blockedWhileLive)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    // MARK: - Synthetic PDF Helpers

    private func createSyntheticPDF(at url: URL, pages: [String]) throws {
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let context = CGContext(url as CFURL, mediaBox: &mediaBox, nil) else {
            throw NSError(domain: "DocumentImportTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to create PDF CGContext"])
        }

        let font = CTFontCreateWithName("Helvetica" as CFString, 16, nil)
        for text in pages {
            context.beginPDFPage(nil)
            let attributes: [CFString: Any] = [
                kCTFontAttributeName: font,
            ]
            let attrString = CFAttributedStringCreate(
                kCFAllocatorDefault,
                text as CFString,
                attributes as CFDictionary
            )!
            let line = CTLineCreateWithAttributedString(attrString)
            context.textMatrix = .identity
            context.textPosition = CGPoint(x: 48, y: 700)
            CTLineDraw(line, context)
            context.endPDFPage()
        }
        context.closePDF()
    }

    private func createBlankGraphicPDF(at url: URL) throws {
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let context = CGContext(url as CFURL, mediaBox: &mediaBox, nil) else {
            throw NSError(domain: "DocumentImportTests", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to create graphic PDF CGContext"])
        }
        context.beginPDFPage(nil)
        context.setFillColor(CGColor(red: 0.2, green: 0.2, blue: 0.2, alpha: 1.0))
        context.fill(CGRect(x: 50, y: 50, width: 200, height: 200))
        context.endPDFPage()
        context.closePDF()
    }
}
