import Foundation
@testable import InterviewMateUI
import SwiftUI
import XCTest

final class MarkdownAndCLILogicTests: XCTestCase {

    // MARK: - 1. MarkdownBlockParser & InlineMarkdownFormatter

    func testMarkdownBlockParserHeadingsBulletsParagraphsAndFences() {
        let source = """
        # Solution Overview
        ## Approach
        Use a HashMap
        and Doubly Linked List.

        - O(1) lookup by key
        * O(1) eviction on expiry
        • Monotonic clock check

        1. Check expiration first
        2. Move node to head

        > Avoid wall-clock Date() due to NTP drift.

        ---

        ```swift
        func get(_ key: Key) -> Value? {
            return map[key]
        }
        ```
        """

        let blocks = MarkdownBlockParser.parse(source)
        XCTAssertEqual(
            blocks,
            [
                .heading(level: 1, text: "Solution Overview"),
                .heading(level: 2, text: "Approach"),
                .paragraph(text: "Use a HashMap and Doubly Linked List."),
                .bullet(text: "O(1) lookup by key"),
                .bullet(text: "O(1) eviction on expiry"),
                .bullet(text: "Monotonic clock check"),
                .numbered(number: "1", text: "Check expiration first"),
                .numbered(number: "2", text: "Move node to head"),
                .quote(text: "Avoid wall-clock Date() due to NTP drift."),
                .divider,
                .code(
                    language: "swift",
                    code: "func get(_ key: Key) -> Value? {\n    return map[key]\n}"
                ),
            ]
        )
    }

    func testMarkdownBlockParserHandlesUnclosedStreamingCodeFenceAndCRLF() {
        let streamingMarkdown = "### Streaming Fix\r\n```python\r\ndef solve(nums):\r\n    return len(nums)"
        let blocks = MarkdownBlockParser.parse(streamingMarkdown)
        XCTAssertEqual(
            blocks,
            [
                .heading(level: 3, text: "Streaming Fix"),
                .code(language: "python", code: "def solve(nums):\n    return len(nums)"),
            ]
        )
    }

    func testInlineMarkdownFormatterBoldInlineCodeAndNestedCodeInsideBold() {
        let formatted = InlineMarkdownFormatter.format("**Boundary fix with `>=` check** and `map[key] = nil`")
        let plain = String(formatted.characters)
        XCTAssertTrue(plain.contains("Boundary fix with"))
        XCTAssertTrue(plain.contains(" >= "))
        XCTAssertTrue(plain.contains(" map[key] = nil "))

        // Unclosed delimiters must degrade gracefully without trapping or losing text
        let partial = InlineMarkdownFormatter.format("Streaming **unclosed bold and `unclosed code")
        XCTAssertEqual(String(partial.characters), "Streaming **unclosed bold and `unclosed code")
    }

    // MARK: - 2. SyntaxHighlighter (Tokens + Contiguous Plain Slices)

    func testSyntaxHighlighterTokensAndContiguousPlainSlices() {
        let code = """
        // Cache helper
        func fetch(limit: Int = 42) -> String {
            let msg = "ok \\"yes\\"" # trailing python style comment
            return msg
        }
        """

        let highlighted = SyntaxHighlighter.highlight(code)
        XCTAssertEqual(String(highlighted.characters), code)

        // Verify semantic foreground color runs exist for every token class
        var foundComment = false
        var foundKeyword = false
        var foundType = false
        var foundNumber = false
        var foundString = false

        for run in highlighted.runs {
            let snippet = String(highlighted[run.range].characters)
            if snippet.contains("// Cache helper") && run.foregroundColor == HUDTheme.syntaxComment {
                foundComment = true
            }
            if snippet == "func" && run.foregroundColor == HUDTheme.syntaxKeyword {
                foundKeyword = true
            }
            if snippet == "String" && run.foregroundColor == HUDTheme.syntaxType {
                foundType = true
            }
            if snippet == "42" && run.foregroundColor == HUDTheme.syntaxNumber {
                foundNumber = true
            }
            if snippet.contains("\"ok") && run.foregroundColor == HUDTheme.syntaxString {
                foundString = true
            }
        }

        XCTAssertTrue(foundComment, "Expected syntaxComment color on // comment")
        XCTAssertTrue(foundKeyword, "Expected syntaxKeyword color on func")
        XCTAssertTrue(foundType, "Expected syntaxType color on String")
        XCTAssertTrue(foundNumber, "Expected syntaxNumber color on 42")
        XCTAssertTrue(foundString, "Expected syntaxString color on escaped string literal")

        // Verify contiguous plain whitespace/punctuation does NOT allocate 1 run per character
        let plainHeavy = "        () -> { [:, .] }    "
        let plainHighlighted = SyntaxHighlighter.highlight(plainHeavy)
        XCTAssertEqual(String(plainHighlighted.characters), plainHeavy)
        XCTAssertEqual(
            plainHighlighted.runs.count,
            1,
            "Contiguous non-token plain characters must coalesce into a single AttributedString run"
        )
    }

    // MARK: - 3. LaunchMode CLI Parsing & Hardening

    func testLaunchModeDefaultAndArgv0Immunity() {
        XCTAssertEqual(LaunchMode.parse(arguments: ["InterviewMate"]), .normal)
        XCTAssertEqual(
            LaunchMode.parse(arguments: ["--stealth-self-check"]),
            .normal,
            "argv[0] must never be parsed as a CLI flag"
        )
    }

    func testLaunchModeStealthSelfCheckHoldSecondsClamping() {
        XCTAssertEqual(
            LaunchMode.parse(arguments: ["InterviewMate", "--stealth-self-check"]),
            .stealthSelfCheck(holdSeconds: 0.0)
        )
        XCTAssertEqual(
            LaunchMode.parse(arguments: ["InterviewMate", "--stealth-self-check", "--hold-seconds", "2.5"]),
            .stealthSelfCheck(holdSeconds: 2.5)
        )
        XCTAssertEqual(
            LaunchMode.parse(arguments: ["InterviewMate", "--stealth-self-check", "--hold-seconds", "inf"]),
            .stealthSelfCheck(holdSeconds: 0.0),
            "Non-finite 'inf' must be rejected safely without trapping"
        )
        XCTAssertEqual(
            LaunchMode.parse(arguments: ["InterviewMate", "--stealth-self-check", "--hold-seconds", "nan"]),
            .stealthSelfCheck(holdSeconds: 0.0),
            "Non-finite 'nan' must be rejected safely without trapping"
        )
        XCTAssertEqual(
            LaunchMode.parse(arguments: ["InterviewMate", "--stealth-self-check", "--hold-seconds", "-5"]),
            .stealthSelfCheck(holdSeconds: 0.0),
            "Negative holdSeconds must clamp to 0.0"
        )
        XCTAssertEqual(
            LaunchMode.parse(arguments: ["InterviewMate", "--stealth-self-check", "--hold-seconds", "999"]),
            .stealthSelfCheck(holdSeconds: 300.0, surface: .matteObsidian),
            "Excessive holdSeconds must clamp to 300.0"
        )
        XCTAssertEqual(
            LaunchMode.parse(arguments: ["InterviewMate", "--stealth-self-check", "--surface", "frosted"]),
            .stealthSelfCheck(holdSeconds: 0.0, surface: .frostedGlass)
        )
        XCTAssertEqual(
            LaunchMode.parse(arguments: ["InterviewMate", "--stealth-self-check", "--hold-seconds", "1.5", "--surface", "matte"]),
            .stealthSelfCheck(holdSeconds: 1.5, surface: .matteObsidian)
        )
        if case .invalidArguments = LaunchMode.parse(arguments: ["InterviewMate", "--stealth-self-check", "--surface", "acrylic"]) {
            // Expected
        } else {
            XCTFail("Unknown --surface value must return .invalidArguments")
        }
        XCTAssertEqual(
            LaunchMode.parse(arguments: ["InterviewMate", "--e2e-interactive-check"]),
            .e2eInteractiveCheck
        )
    }

    func testLaunchModeRenderPreviewValidationAndAllDrawerPresets() {
        // Empty or whitespace output paths must return .invalidArguments
        if case .invalidArguments(let msg) = LaunchMode.parse(arguments: ["InterviewMate", "--render-preview", ""]) {
            XCTAssertFalse(msg.isEmpty)
        } else {
            XCTFail("Empty --render-preview path must fail with .invalidArguments")
        }

        if case .invalidArguments = LaunchMode.parse(arguments: ["InterviewMate", "--render-preview", "   "]) {
            // Expected
        } else {
            XCTFail("Whitespace --render-preview path must fail with .invalidArguments")
        }

        // Default output path when omitted before another flag
        XCTAssertEqual(
            LaunchMode.parse(arguments: ["InterviewMate", "--render-preview", "--drawer", "compact"]),
            .renderPreview(outputPath: "/tmp/interviewmate_preview.png", preset: .compact)
        )

        // Every PreviewPreset rawValue (Maintenance Studio + Interview Mode + legacy aliases) parses accurately + case-insensitively
        XCTAssertGreaterThanOrEqual(PreviewPreset.allCases.count, 10)
        for required in [
            "maintenance-launch",
            "maintenance-models",
            "maintenance-context",
            "maintenance-prep",
            "maintenance-settings",
            "interview-sysdesign",
            "interview-exit-guard",
            "none",
            "compact",
            "diff",
            "ambient-dormant",
            "ambient-whisper",
            "ambient-whisper-frosted",
            "ambient-expanded-frosted",
        ] {
            XCTAssertNotNil(PreviewPreset(rawValue: required), "Missing required --drawer preset '\(required)'")
        }
        for preset in PreviewPreset.allCases {
            let parsed = LaunchMode.parse(arguments: [
                "InterviewMate",
                "--render-preview",
                "/tmp/out_\(preset.rawValue).png",
                "--drawer",
                preset.rawValue.uppercased(),
            ])
            XCTAssertEqual(
                parsed,
                .renderPreview(outputPath: "/tmp/out_\(preset.rawValue).png", preset: preset),
                "Failed to parse drawer preset \(preset.rawValue)"
            )
        }

        // Unknown drawer name falls back safely to .none
        XCTAssertEqual(
            LaunchMode.parse(arguments: ["InterviewMate", "--render-preview", "/tmp/out.png", "--drawer", "unknown"]),
            .renderPreview(outputPath: "/tmp/out.png", preset: .none)
        )
    }

    @MainActor
    func testAnswerStreamViewExtractsNumberedStageLandmarksForJumpBar() {
        let md = """
        **Lead:** First clarify bounds, then use a prefix-sum map.

        ### 1. Clarify First (Ask Out Loud)
        - **Negatives?** Allowed?

        ### 2. High-Level Idea (15s Pitch)
        - **Optimal:** Hash map for O(n).

        ### 3. Clean Idiomatic Code
        ```python
        pass
        ```
        """
        let blocks = MarkdownBlockParser.parse(md)
        let landmarks = AnswerStreamView.extractStageLandmarks(from: blocks)
        XCTAssertEqual(landmarks.count, 3)
        XCTAssertEqual(landmarks.map(\.step), ["1", "2", "3"])
        XCTAssertEqual(landmarks.map(\.label), ["Clarify First", "High-Level Idea", "Clean Idiomatic Code"])
    }
}
