# Contributing to InterviewMate

Thank you for your interest in contributing to **InterviewMate**! This repository is licensed under the [MIT License](LICENSE).

---

## Prerequisites

- **Hardware**: Apple Silicon Mac (`arm64`)
- **OS**: macOS 14.0+ (macOS 14.2+ recommended for CoreAudio Process Tap audio capture)
- **Toolchain**: Swift 6 / Xcode 16.4+ (CI runs on GitHub Actions `macos-15` with Xcode 16.4 / Swift 6.1)

---

## Development Workflow

1. **Fork & Branch**: Fork the repository and create a focused branch from `main` (e.g. `feat/...` or `fix/...`).
2. **Build & Run Unit Tests**:
   ```bash
   swift test
   ```
   All unit tests across `InterviewMateCoreTests`, `InterviewMatePlatformTests`, and `InterviewMateAppTests` must pass with **0 warnings and 0 failures**.
3. **Build the Release `.app` Bundle**:
   ```bash
   ./Scripts/bundle_app.sh release
   codesign --verify --deep --strict build/InterviewMate.app
   ```
4. **Run Real-App Interactive E2E & Stealth Self-Checks**:
   ```bash
   build/InterviewMate.app/Contents/MacOS/InterviewMate --e2e-interactive-check
   build/InterviewMate.app/Contents/MacOS/InterviewMate --stealth-self-check --surface matte --hold-seconds 2
   build/InterviewMate.app/Contents/MacOS/InterviewMate --stealth-self-check --surface frosted --hold-seconds 2
   ```
   - `--e2e-interactive-check` must pass **18/18** workflows (exercising all **19/19** Carbon hotkeys).
   - Both `--stealth-self-check` runs must exit `0` with `allWindowsCompliant: true`, `windowCount: 1`, `nsSharingTypeRaw: 0`, and `hasShadow == false`.
5. **Web Showcase Checks** (when editing `site/`):
   ```bash
   node --check site/app.js
   ```
6. **Open a Pull Request**: Fill out the [Pull Request template](.github/PULL_REQUEST_TEMPLATE.md). GitHub Actions ([`.github/workflows/ci.yml`](.github/workflows/ci.yml)) will automatically run `swift test`, build and verify the signed Release `.app`, validate shell scripts, and lint `site/app.js`.

---

## Non-Negotiable Architecture & Quality Rules

Please preserve these invariants in every PR:

- **Screen-Sharing Invisibility (`StealthPanel`)**:
  - Keep `defer: true`, `sharingType = .none`, `hasShadow = false`, `.nonactivatingPanel`, `.accessory` activation policy, `LSUIElement = true`, and `.transient` (never combine `.transient` with `.stationary` or `.managed`).
  - **Zero Menu Bar / Dock footprint**: Never add an `NSStatusBar` / `NSStatusItem` icon or activate a Dock icon during Interview Mode.
  - **Zero Child Windows in Interview Mode**: Never introduce `.sheet`, `.popover`, `.alert`, `.confirmationDialog`, `.contextMenu`, `.help`, `Picker`, `Menu`, `NSAlert`, `NSPopover`, or `NSOpenPanel` inside Locked Interview Mode UI.
- **Strict Gemini 4+ Policy**:
  - Support only live Gemini 4+ / 5+ models served by the Gemini API (e.g., `gemini-4-hydrogen`, `gemini-4-helium` / `gemini-helium`, `gemini-4-neon`, `gemini-4-carbon`, `gemini-4-live`, and newer dynamically discovered Gemini 4+/5+ models). Never reintroduce legacy Gemini 1.x / 2.x / 3.x models or retired `gemini-4-argon`.
  - Never send `thinkingLevel: "MINIMAL"` (HTTP 400 on Gemini 4+) or combine `thinkingLevel` with `thinkingBudget`.
- **CI Compatibility (`macos-15` / Swift 6.1)**:
  - Avoid Swift 6.2+ syntax (`isolated deinit`, `Span`, etc.) and macOS 15+-only SwiftUI APIs (`onGeometryChange`, `.glassEffect`) so GitHub Actions `macos-15` (Xcode 16.4) builds cleanly.
- **Privacy & Security Hygiene**:
  - Never commit real API keys, personal file paths, or secrets. Keep external untrusted content wrapped inside `PromptBuilder.wrapUntrusted(_:tag:)`.
  - Never auto-mutate Global Memory without explicit user confirmation.

---

## Reporting Issues & Proposing Features

- Use the [Bug Report](.github/ISSUE_TEMPLATE/bug_report.yml) form for bugs, stealth regressions, or API compatibility errors.
- Use the [Feature Request](.github/ISSUE_TEMPLATE/feature_request.yml) form for new presets, model support, or workflow improvements.
