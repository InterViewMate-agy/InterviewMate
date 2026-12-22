import Foundation

/// Classifies the active interview screen surface (browser tab or native app) from
/// `ActiveWindowContext` so Tier-2 Reasoner screenshots receive surface-aware visual
/// reading instructions (Colab/Jupyter notebooks, Google Docs, CoderPad/CodePad/LeetCode,
/// interactive whiteboards, or local IDEs) without mutating `systemInstruction`.
public enum InterviewScreenSurface: String, CaseIterable, Sendable, Equatable {
    case notebook
    case googleDocs
    case codingSandbox
    case whiteboard
    case localIDE
    case general

    public var displayName: String {
        switch self {
        case .notebook: return "Notebook (Colab / Jupyter)"
        case .googleDocs: return "Shared Doc (Google Docs / Notion)"
        case .codingSandbox: return "Live Coding Sandbox (CoderPad / CodePad / LeetCode)"
        case .whiteboard: return "Interactive Whiteboard (Excalidraw / Miro / FigJam)"
        case .localIDE: return "Local IDE / Terminal"
        case .general: return "General Screen"
        }
    }

    /// Deterministically identifies the screen surface from active app/tab metadata.
    /// Native meeting apps, local IDEs, native document editors, and native whiteboards
    /// are classified before browser web-tab heuristics so filenames/meetings (e.g.,
    /// `leetcode_two_sum.py` in VS Code or "Interview with Miroslav" in Zoom) are never
    /// hijacked by web-tab keywords.
    public static func detect(from activeWindow: ActiveWindowContext?) -> InterviewScreenSurface {
        guard let activeWindow else { return .general }
        let title = (activeWindow.windowTitle ?? "").lowercased()
        let app = activeWindow.appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let bundle = (activeWindow.bundleIdentifier ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        // 1. Native video-call / chat apps never count as code/doc/whiteboard surfaces
        //    (even if the meeting title mentions "Excalidraw", "Google Docs", or "Miroslav").
        let meetingBundlePrefixes = [
            "us.zoom.",
            "com.microsoft.teams",
            "com.cisco.webex",
            "com.tinyspeck.slackmacgap",
            "com.apple.facetime",
            "com.hnc.discord",
        ]
        let meetingAppNames: Set<String> = [
            "zoom.us", "zoom", "zoom workplace",
            "microsoft teams", "teams",
            "webex", "cisco webex",
            "slack", "facetime", "discord",
        ]
        if meetingBundlePrefixes.contains(where: { bundle.hasPrefix($0) })
            || meetingAppNames.contains(app) {
            return .general
        }

        // 2. Native Local IDEs & Terminals (check BEFORE web-tab tokens so local files like
        //    `leetcode_two_sum.py`, `EquipmentService.swift`, or `notion_client.ts` stay `.localIDE`;
        //    only `.ipynb` notebooks opened inside VS Code / Cursor / PyCharm elevate to `.notebook`).
        let ideBundlePrefixes = [
            "com.apple.dt.xcode",
            "com.microsoft.vscode",
            "com.todesktop.230313mzl4w4u92", // Cursor
            "com.exafunction.windsurf",
            "com.jetbrains.",
            "com.sublimetext.",
            "dev.zed.",
            "com.apple.terminal",
            "com.googlecode.iterm2",
            "dev.warp.",
            "com.mitchellh.ghostty",
            "org.alacritty",
            "net.kovidgoyal.kitty",
        ]
        let ideAppExactNames: Set<String> = [
            "xcode",
            "code",
            "visual studio code",
            "cursor",
            "windsurf",
            "pycharm",
            "pycharm ce",
            "intellij idea",
            "intellij idea ce",
            "clion",
            "goland",
            "webstorm",
            "sublime text",
            "zed",
            "terminal",
            "iterm",
            "iterm2",
            "warp",
            "ghostty",
            "alacritty",
            "kitty",
        ]
        let isNativeIDE = ideBundlePrefixes.contains(where: { bundle.hasPrefix($0) })
            || ideAppExactNames.contains(app)
            || containsWholeWord(app, "xcode")
            || containsWholeWord(app, "pycharm")
            || containsWholeWord(app, "intellij")
            || containsWholeWord(app, "clion")
            || containsWholeWord(app, "goland")
            || containsWholeWord(app, "webstorm")
        if isNativeIDE {
            if title.contains(".ipynb") || containsWholeWord(title, "jupyter") {
                return .notebook
            }
            return .localIDE
        }

        // 3. Native Document editors (Microsoft Word, Apple Pages, Notion, Quip)
        let nativeDocBundles = [
            "com.microsoft.word",
            "com.apple.iwork.pages",
            "notion.id",
            "com.quip.desktop",
        ]
        let nativeDocApps: Set<String> = [
            "microsoft word", "word", "pages", "notion", "quip",
        ]
        if nativeDocBundles.contains(where: { bundle.hasPrefix($0) })
            || nativeDocApps.contains(app) {
            return .googleDocs
        }

        // 4. Native Whiteboard / Diagramming apps (Figma, Freeform, Miro, draw.io)
        let nativeWhiteboardBundles = [
            "com.figma.desktop",
            "com.apple.freeform",
            "com.electron.realtimeboard",
            "com.miro.",
            "com.jgraph.drawio",
        ]
        let nativeWhiteboardApps: Set<String> = [
            "figma", "freeform", "miro", "draw.io", "diagrams.net",
        ]
        if nativeWhiteboardBundles.contains(where: { bundle.hasPrefix($0) })
            || nativeWhiteboardApps.contains(app) {
            return .whiteboard
        }

        // 5. Browser & web-tab surface classification (Google Colab, Docs, CoderPad, Excalidraw, etc.)
        guard !title.isEmpty else { return .general }

        // 5a. Notebook web tabs
        if title.contains(".ipynb")
            || title.contains("colaboratory")
            || title.contains("hex.tech")
            || containsAnyWholeWord(title, ["colab", "jupyter", "deepnote", "kaggle", "databricks", "marimo"]) {
            return .notebook
        }

        // 5b. Dedicated live coding / assessment websites (checked before generic doc tokens
        //     so problem titles mentioning "Equipment" or "Word" on LeetCode stay `.codingSandbox`).
        let sandboxDomainsAndPhrases = [
            "qualified.io",
            "interviewing.io",
        ]
        let sandboxWords = [
            "coderpad",
            "codepad",
            "hackerrank",
            "codesignal",
            "leetcode",
            "karat",
            "codility",
            "replit",
            "codesandbox",
            "codepen",
            "interviewbit",
            "pramp",
            "glider",
            "hackerearth",
            "codewars",
            "byteboard",
            "collabedit",
            "etherpad",
        ]
        if sandboxDomainsAndPhrases.contains(where: { title.contains($0) })
            || containsAnyWholeWord(title, sandboxWords) {
            return .codingSandbox
        }

        // 5c. Shared plain-text / document surfaces (Google Docs, Notion, Quip, Word Web, Overleaf)
        let docPhrases = [
            "google docs",
            "docs.google.com",
            " - google doc",
            "dropbox paper",
            "microsoft word",
        ]
        let docWords = [
            "quip",
            "notion",
            "confluence",
            "overleaf",
        ]
        if docPhrases.contains(where: { title.contains($0) })
            || containsAnyWholeWord(title, docWords) {
            return .googleDocs
        }

        // 5d. System design / architecture web whiteboards
        let whiteboardPhrases = [
            "lucid.app",
            "draw.io",
            "diagrams.net",
            "google drawings",
            "eraser.io",
        ]
        let whiteboardWords = [
            "excalidraw",
            "miro",
            "lucidchart",
            "figjam",
            "figma",
            "whimsical",
            "tldraw",
            "jamboard",
            "freeform",
        ]
        if whiteboardPhrases.contains(where: { title.contains($0) })
            || containsAnyWholeWord(title, whiteboardWords) {
            return .whiteboard
        }

        return .general
    }

    private static func containsAnyWholeWord(_ text: String, _ words: [String]) -> Bool {
        words.contains { containsWholeWord(text, $0) }
    }

    private static func containsWholeWord(_ text: String, _ word: String) -> Bool {
        guard !word.isEmpty, !text.isEmpty else { return false }
        var searchStart = text.startIndex
        while searchStart < text.endIndex,
              let range = text.range(of: word, range: searchStart..<text.endIndex) {
            let leftOK: Bool
            if range.lowerBound == text.startIndex {
                leftOK = true
            } else {
                let prev = text[text.index(before: range.lowerBound)]
                leftOK = !prev.isLetter && !prev.isNumber
            }
            let rightOK: Bool
            if range.upperBound == text.endIndex {
                rightOK = true
            } else {
                let next = text[range.upperBound]
                rightOK = !next.isLetter && !next.isNumber
            }
            if leftOK && rightOK {
                return true
            }
            searchStart = range.upperBound
        }
        return false
    }

    /// Concise visual-reading guidance injected into `### Attached Media` (in the `user` turn,
    /// keeping `systemInstruction` byte-identical for KV cache) whenever screenshots are attached.
    public var screenReadingGuidance: String? {
        switch self {
        case .notebook:
            return "Detected Notebook surface (Colab / Jupyter): inspect cell execution numbers (`[1]`, `[2]`), prior import/helper cells, the active cell, and outputs/tracebacks below it. Watch for out-of-order cell state and device/dtype/shape mismatches, and output drop-in cell code reusing existing notebook imports rather than rewriting unrelated cells."
        case .googleDocs:
            return "Detected Shared Document surface (Google Docs / plain-text editor): account for proportional fonts, missing syntax highlighting/line numbers, and accidental smart quotes (`“”`) or auto-capitalization. Prioritize interviewer-typed constraints, live edits, and margin comments; output clean, self-contained, minimal-boilerplate code easy to type cleanly in a plain document."
        case .codingSandbox:
            return "Detected Live Coding Sandbox (CoderPad / CodePad / HackerRank / LeetCode): synthesize all split panes together—problem description/constraints, the editor pane's exact language dropdown and starter function/class signature, and stdout/failing test output. Strictly preserve the exact visible starter signature, parameter types, and return type so the solution runs cleanly in the sandbox."
        case .whiteboard:
            return "Detected Interactive Whiteboard (Excalidraw / Miro / FigJam / Diagram): read every existing box, arrow, label, and number already drawn on the canvas. Build directly on what the candidate drew (never contradict existing boxes) and suggest clear next components, arrows, or capacity numbers to add aloud."
        case .localIDE:
            return "Detected Local IDE / Terminal: cite exact filenames, line numbers, compiler/runtime diagnostics, and failing test assertions visible on screen."
        case .general:
            return nil
        }
    }
}
