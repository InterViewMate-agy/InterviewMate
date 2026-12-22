# InterviewMate Architecture

InterviewMate is a native macOS (14.0+, built with Swift 6) real-time interview copilot engineered around three core principles:

1. **Zero-Leak Screen-Sharing Invisibility**: Every window owned by the process is forced to `NSWindow.sharingType = .none` (`kCGWindowSharingState == 0`), runs in `.accessory` (`LSUIElement = true`) mode, and uses 100% inline SwiftUI overlays inside a single `NSPanel` — zero native sheets, popovers, alerts, or menus that could spawn secondary unguarded windows.
2. **Avoid the macOS Purple Screen-Capture Menu Bar Indicator by Default**: System audio uses macOS 14.2+ CoreAudio Process Taps (`AudioHardwareCreateProcessTap` + `CATapDescription`), completely avoiding a persistent `SCStream`. Screen vision is **dynamically event-driven** by default (`VisionTriggerMode.dynamicOnDemand`), firing a single-shot `SCScreenshotManager.captureImage` only when the Observer explicitly calls `inspect_screen(reason)` or `delegate_to_reasoner(needs_screen_snapshot: true)`, or when the user presses `⌥⇧S`.
3. **Two-Tier Selectable Gemini 4+ Architecture (+ Classic Local Speech Fallback)**:
   - **Tier 1 — Silent Live Observer (`gemini-4-live`)**: Persistent Gemini Live API WebSocket (`v1beta` `BidiGenerateContent`) streaming 16kHz PCM audio + event-driven/diff-gated JPEG frames + optional zero-indicator clipboard/active-window context. Runs completely silently (`responseModalities: ["AUDIO"]` with audio output discarded, `proactiveAudio` / `proactiveVideo`, `inputAudioTranscription`, `contextWindowCompression.slidingWindow`, `sessionResumption` + `goAway` zero-gap reconnect). Emits three `NON_BLOCKING` tools: `inspect_screen(reason)`, `delegate_to_reasoner(...)`, and (in `v0.0.3` Ambient Mode) `emit_ambient_whisper(...)`, all acknowledged immediately with `scheduling: "SILENT"`.
   - **Tier 2 — Selectable Reasoner (`gemini-4-hydrogen`, `gemini-4-helium` / `gemini-helium`, `gemini-4-neon`, `gemini-4-carbon`, or any dynamically listed Gemini 4+/5+ `/v1beta/models` entry)**: Native `URLSession` SSE streaming (`POST /v1beta/models/{model}:streamGenerateContent?alt=sse`, `x-goog-api-key` header) generating concise, structured interview answers directly onto the stealth HUD with optional high-res screen JPEG or rolling WAV audio attachments.
   - **Classic Local Speech Fallback (`AssistantPipelineMode.classicLocalSpeech`)**: Local macOS `SFSpeechRecognizer` (with 50s rolling rotation before Apple's 60s task limit) + manual hotkey triggers (`⌥⇧A`, `⌥⇧S`) for zero Live WebSocket cost.

---

## System Topology

```
                     ┌──────────────────────────────────────────────────────────┐
                     │                 InterviewMateApp (UI)                    │
                     │  @main AppDelegate (Maintenance .regular -> .accessory)  │
                     │  StealthHUDView (100% inline ZStack overlays, no sheets) │
                     │  InterviewSessionViewModel (@MainActor @Observable)      │
                     └──────────────┬──────────────────────────┬────────────────┘
                                    │                          │
               ┌────────────────────▼────────────┐   ┌─────────▼────────────────────────┐
               │      InterviewMatePlatform      │   │        InterviewMateCore         │
               │─────────────────────────────────│   │──────────────────────────────────│
               │ • StealthPanel + WindowGuard    │   │ • GeminiAPIClient (v1beta REST   │
               │   (sharingType=.none + audit)   │   │   SSE + /models discovery)       │
               │ • CoreAudioAndMicStreamService  │   │ • GeminiLiveWebSocketClient      │
               │   (macOS 14.2+ Process Tap +    │   │   (BidiGenerateContent + tools + │
               │    AVAudioEngine -> 16kHz PCM)  │   │    slidingWindow + resumption)   │
               │ • ScreenCaptureKitWatcher       │   │ • PromptBuilder (Observer +      │
               │   (SCScreenshotManager +        │   │   Reasoner + thinkingLevel rules)│
               │    64x36 FrameDiffGate)         │   │ • KeychainSecretStore &          │
               │ • ContextMonitorService         │   │   SettingsStore                  │
               │   (Active App + Clipboard text) │   │ • WAVEncoder + Domain Contracts  │
               │ • LiveTranscriptionService      │   └──────────────────────────────────┘
               │   (SFSpeechRecognizer fallback) │
               │ • CarbonHotKeyService (no AX!)  │
               │ • PermissionsService            │
               └─────────────────────────────────┘
```

---

## Vision Trigger Modes (Stealth vs. Continuous Awareness)

| Mode | ScreenCaptureKit Usage | Purple Menu Bar Pill | Best For |
|---|---|---|---|
| `.dynamicOnDemand` *(default)* | Single-shot `SCScreenshotManager.captureImage` ONLY on Observer `inspect_screen(reason)`, `delegate_to_reasoner(needs_screen_snapshot: true)`, or `⌥⇧S` | No persistent capture pill | Full-screen interviews (Zoom/Meet/Teams) |
| `.windowSwitchDiffGated` | Single-shot capture on active app/window switch, gated by 64×36 grayscale luma `FrameDiffGate` | No persistent capture pill | Switching between IDE, browser, and diagram tabs |
| `.continuous1FPSDiffGated` | Opt-in 1 Hz capture gated by `FrameDiffGate` (`changedRatio >= 1.5%`, `MAD >= 0.8%`, or 15s heartbeat) | Brief/active screen capture indicator | Single-window sharing / live coding drills |
| `.off` | **0% ScreenCaptureKit** — relies solely on audio + zero-indicator Clipboard / Active Window context | Zero screen capture indicator | Maximum stealth / audio-only interviews |

---

## Two-Tier Live Observer Protocol (`v1beta` WebSocket — Live Verified)

- **Default Backend (`APIBackend.geminiDeveloper`)**:
  - Endpoint: `wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent`
  - Auth: `x-goog-api-key: <API_KEY>` HTTP header on `URLSessionWebSocketTask` (live-verified to return `setupComplete` with both `AIza...` and 2026 `AQ....` Google AI Studio keys — never put the key in the URL when header auth works!).
  - Optional `APIBackend.vertexExpress`: `wss://aiplatform.googleapis.com/ws/google.cloud.aiplatform.v1beta1.LlmBidiService/BidiGenerateContent` (opt-in only; DO NOT auto-route `AQ.` keys to Vertex because Dec 2026 AI Studio keys also start with `AQ.`).
- **CRITICAL WebSocket Frame Type**: Gemini Live server messages arrive as **WebSocket binary `.data(Data)` UTF-8 JSON frames** (not only `.string`). `GeminiLiveWebSocketClient` MUST decode BOTH `.data` and `.string`!
- **Audio Stream**: `realtimeInput.audio` (`audio/pcm;rate=16000`, 16-bit little-endian mono PCM, ~100ms chunks = 3,200 bytes).
- **Video Stream**: `realtimeInput.video` (`image/jpeg`, `<=1024px`, quality `0.60`, processed at `MEDIA_RESOLUTION_LOW` on the Observer; a crisp `<=1600px` q=0.75 JPEG is retained locally for the Tier-2 Reasoner).
- **Setup Rules (prevents WS `1007` closes)**:
  - `generationConfig.responseModalities = ["AUDIO"]` (required by `gemini-4-live`; raw audio output bytes are discarded silently).
  - Do NOT pass `thinkingLevel` (`LOW`/`MEDIUM`/`HIGH`) on the Live Observer — default minimal thinking is required for `NON_BLOCKING` tool responses with `scheduling: "SILENT"`.
  - `proactivity: { "proactiveAudio": true, "proactiveVideo": true }` (never set `proactiveAudio: false` on Gemini 4 Live).
  - `contextWindowCompression: { "slidingWindow": {} }` removes the 2-min (audio+video) / 15-min (audio-only) session ceiling.
  - `sessionResumption: {}` (and `{ "handle": "<cachedHandle>" }` on reconnect) survives the ~10-min WebSocket cycle seamlessly via `sessionResumptionUpdate` and proactive `goAway` rollover.
- **Observer Tools (`behavior: "NON_BLOCKING"`)**:
  1. `inspect_screen(reason: String)` — triggered when the interviewer references visual content ("look at this function", "what's wrong on line 12?"). App takes a single-shot `SCScreenshotManager` JPEG, sends it via `realtimeInput.video`, caches the high-res JPEG, and replies with `scheduling: "SILENT"`.
  2. `delegate_to_reasoner(question, summary_context, interview_mode, needs_screen_snapshot, urgency)` — app replies immediately with `scheduling: "SILENT"` and launches a Tier-2 Reasoner SSE stream (attaching the cached high-res JPEG or capturing one on the spot if `needs_screen_snapshot == true`).
  3. `emit_ambient_whisper(headline, detail, category, ttl_seconds)` *(v0.0.3 Ambient Mode, gated by `LiveObserverConfig.enableProactiveWhispers`)* — emits a sub-second, non-disruptive micro-cue (`AmbientWhisper`, categories: `leadHook`, `edgeCase`, `complexity`, `metricRecall`, `storyCue`, `followUp`) onto the top-center Whisper Ribbon with client-side cooldown suppression (`>= 12s`, paused while Tier-2 streams, strictly honoring `.leetcode` zero-Global-Memory isolation).

---

## Ambient Presence State Machine (`v0.0.3` — Single-Panel Stealth Morphing)

All ambient stages live strictly inside the **single** `StealthPanel` (`windowCount == 1`, `cgSharingState == 0`, zero child windows, zero Accessibility permission):

| Stage | Layout Preset | Dimensions | Behavior |
|---|---|---|---|
| **0 · Hidden** | *(ordered out)* | `0×0` | Instant `0ms` panic-hide (`⌥⇧H`), cancels all ambient timers & exit guard. |
| **1 · Dormant Capsule** | `.ambientDormant` | `~236×36pt` | Default `.topCenter` resting presence (`8pt` below `NSScreen.visibleFrame.maxY`, aligned under webcam/notch). Shows emerald stealth dot, organic 5-bar waveform, active preset/model, idle ghost dimming (`0.45`), and zero-Accessibility `NSTrackingArea` hover-to-wake. |
| **2 · Ambient Whisper Ribbon** | `.ambientWhisper` | `~560×104pt` | Morphs smoothly (`0.20s`, top-center pinned, respecting Reduce Motion) straight down from the Dormant Capsule for `emit_ambient_whisper` micro-cues or Tier-2 `**Lead:**` streaming hooks (`PromptBuilderProtocol.extractLeadWhisper`). Auto-expands on fenced code/diffs (`containsCodeFence`) or `⌥⇧Z`; recedes automatically on TTL expiry or `⌥⇧W`. |
| **3 · Expanded Answer Stage** | `.standardHUD` / `.wideDiff` | `780×560pt` / `1040×620pt` | Full Markdown/code/diff surface with idle ghost dimming (`ghostDimDelaySeconds`, default `10s`) and optional auto-recede (`autoRecedeDelaySeconds`, default `25s`), strictly paused while hovered, focused, streaming, diffing, or showing Exit Guard. |

- **Presence Styles (`AmbientPresenceStyle`)**: `.ambientWhisperFirst` *(default)*, `.ambientAutoExpand`, and `.classicHUD`.
- **Surface Material (`AmbientSurfaceStyle`)**: `.matteObsidian` *(default)* or `.frostedGlass` (`NSVisualEffectView` `.hudWindow` hosted inside `StealthPanel`, `sharingType = .none`).

---

## Selectable Tier-2 Gemini Reasoner (`v1beta` REST)

- **Auth**: `x-goog-api-key: <API_KEY>` HTTP header.
- **Endpoints**:
  - `GET /v1beta/models?pageSize=100` — dynamically populates selectable Reasoner (`generateContent`) and Live Observer (`bidiGenerateContent`) catalogs.
  - `POST /v1beta/models/{modelId}:streamGenerateContent?alt=sse` — low-latency token streaming via `URLSession.bytes(for:)`.
  - `POST /v1beta/models/{modelId}:generateContent` — unary fallback.
- **Curated Presets (Gemini 4+ Only — `v0.0.4` Live-Verified)**:
  - `GeminiModel.isSupportedGemini4OrNewer(_:)` strictly enforces `major >= 4` plus Google's live unversioned `gemini-helium` alias (excluding retired `gemini-4-argon` and dropping all Gemini 1.x / 2.x / 3.x models). Legacy persisted `gemini-3.*` settings auto-migrate in `AppSettings.init(from:)`.
  - `gemini-4-hydrogen` *(Fast Daily Driver — `1M in / 64k out`, supports `LOW`, `MEDIUM`, `HIGH`, `XHIGH`; legacy `.minimal` maps safely to `LOW`)*
  - `gemini-4-helium` *(High-Velocity Everyday & Coding successor — `1M in / 64k out`, supports `LOW`, `MEDIUM`, `HIGH`, `XHIGH`; deduplicated against unversioned `gemini-helium` alias when both appear in `/v1beta/models`)*
  - `gemini-4-neon` *(Frontier Coding & Screen default — `1M in / 64k out`, supports `LOW`, `MEDIUM`, `HIGH`, `XHIGH`)*
  - `gemini-4-carbon` *(Deepest Deliberate Reasoning — `1M in / 32k out`, supports `LOW`, `MEDIUM`, `HIGH`)*
  - Live Observer: `gemini-4-live` (`131k in / 64k out`)
  - Plus automatic dynamic discovery of any newly released Gemini 4+/5+ models served by `GET /v1beta/models` (respecting `thinking: false` when reported).
- **Explicit Fallback Model Chain & Mode-Aware Routing**:
  - `AppSettings.fallbackModelChain` (default `["gemini-4-neon", "gemini-4-hydrogen"]`) and `GeminiRequest.fallbackModelIDs` allow users to configure the exact pre-first-token failover order in Maintenance Mode before entering locked Interview Mode (`GeminiModel.failoverLadder`: `gemini-4-carbon` → `gemini-4-neon` → `gemini-4-helium` → `gemini-4-hydrogen`).
- **Two Strictly Separated Operating Modes (`AppOperatingMode`)**:
  - **`.maintenance` (Standard Visible macOS Window via `MaintenanceWindowControlling`)**: Full workspace for API key management, fallback model chain configuration, specialized Interview Preset selection & overrides, Global/Local Memory, Context Document Library (`ContextDocumentKind`: `.cvResume`, `.researchDeck`, `.projectBrief`, `.architectureDoc`, `.notes` with SHA-256 update/replace detection and diff-aware promotion candidates), Prep Sessions, and Post-Interview Review.
  - **`.interview` (Locked Zero-Footprint Stealth HUD)**: Zero-leak `StealthPanel` (`sharingType = .none`, `.transient`, `hasShadow = false`, `.accessory`, zero Dock/Menu Bar) where API keys, settings, memory editing, and file uploads are strictly locked out; returning to Maintenance Mode requires an accident-proof guarded exit confirmation.
- **Specialized Interview Presets (`InterviewPresetKind` / `InterviewPresetProfile`)**:
  - `.leetcode` (*LeetCode / DSA*): **Zero Global Memory / Zero Prep Brief** (`usesGlobalMemory = false`, `usesPrepBrief = false`, `usesLiveLocalMemory = true`), `gemini-4-neon` primary, tailored Big-O / Edge Cases / Dry-Run / Follow-Up Scale / Debug Screen chips.
  - `.systemDesign` (*System Design*): Full memory + `gemini-4-carbon` (`high` thinking), Scale & Math / Bottlenecks / Failure Modes / Data Model chips.
  - `.behavioral` (*Behavioral / Leadership*): Full memory + `gemini-4-hydrogen` (`low` thinking), STAR framework + grounded impact chips.
  - `.researchDeepDive` (*Research & Project Deep Dive*): Full memory + uploaded research decks/docs + `gemini-4-carbon` (`high` thinking), Cite Metrics / Why Not Alt / Ablation / Limitations chips.
  - `.quant` (*Quant / Trading*): Zero Global Memory / CV (`usesGlobalMemory = false`) while preserving Active Prep Brief + Live Local Memory (`usesPrepBrief = true`), `gemini-4-carbon` (`high` thinking), Check Math / Fast Intuition / Market Making / Edge & Risk / Code / Sim chips.
  - `.general` (*General Technical*): Full memory + `gemini-4-hydrogen` balanced Q&A.
- **Multi-Screenshot Staging, Follow-Up Refinements & Diff-Aware Debug Mode**:
  - `PromptBuilderProtocol` supports multi-JPEG requests (`screenJPEGs: [Data]`), conversational follow-ups (`buildFollowUpRequest`, `RefinementPreset`: `debugScreen`, `optimize`, `edgeCases`, `shorter`, `spoken30s`), and debug-against-screen refinement (`buildDebugRefinementRequest` + `extractPrimaryCodeBlock` + `computeCodeDiff` returning `[CodeDiffLine]`).
- **`thinkingConfig` Safety Rules**:
  - Never combine `thinkingLevel` and `thinkingBudget` (HTTP 400).
  - Never send `MINIMAL` to `gemini-4-*` (HTTP 400 — `ThinkingLevel.resolvedAPILevel(for:)` enforces safe mapping to `LOW`).
  - Candidate parts with `"thought": true` are routed to `thoughtDelta` so internal reasoning never pollutes the spoken interview answer.

---

## Screen-Sharing Invisibility & Anti-Leak Engineering

1. **`StealthPanel: NSPanel`**:
   - `styleMask`: `[.borderless, .resizable, .nonactivatingPanel]`
   - `sharingType = .none` (`NSWindowSharingNone = 0`)
   - `collectionBehavior`: `[.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle, .canJoinAllApplications]`
     - **SDK-verified Mission Control / Exposé stealth rule** (`AppKit/NSWindow.h`, macOS 14.0+): `.transient` floats across Spaces while staying **hidden during Mission Control / Exposé**. NEVER combine `.transient` with `.stationary` or `.managed` (AppKit asserts mutual exclusivity among those three flags).
   - `level`: `.floating` (configurable to `.statusBar`), `hidesOnDeactivate = false`, `isOpaque = false`, `backgroundColor = .clear`
   - `canBecomeMain == false`, `canBecomeKey` dynamically toggled only during explicit text editing; `ignoresMouseEvents` toggled via `⌥⇧T`.
   - Supports keyboard-first repositioning (`nudge(dx:dy:)`, `cycleAnchorPreset()` / `setAnchorPreset(_:animated:)` across `StealthAnchorPreset`: `topCenter`, `topRight`, `topLeft`, `bottomRight`, `center`), multi-monitor routing (`moveToNextDisplay()` via `⌥⇧M`, `moveToDisplay(mode:)`), smooth single-panel morphing (`setLayoutPreset(_:animated:)` across `StealthLayoutPreset`: `ambientDormant`, `ambientWhisper`, `compactPill`, `standardHUD`, `wideDiff`), animated ghost dimming (`setOpacity(_:animated:duration:)`), and zero-Accessibility hover-to-wake (`onHoverChanged` via `NSTrackingArea`).
2. **Independent Multi-Display Routing (`DisplaySelectionMode` & `ScreenCaptureTargetMode`)**:
   - **HUD Display (`AppSettings.hudDisplayMode`, default `.followActive`)**: Independently places the Stealth HUD on the active display, built-in/primary camera display (`.primaryDisplay`), or a pinned hardware `CGDirectDisplayID` (`.specific(displayID:)`), while `⌥⇧M` cycles the HUD cleanly across connected monitors preserving relative anchor/clamping.
   - **Screen Capture Target (`AppSettings.captureDisplayMode`, default `.followInterviewApp`)**: Independently targets the display hosting the frontmost *non-InterviewMate* interview window (e.g., CoderPad/IDE on an external monitor while the HUD sits on the MacBook camera display!), `.primaryDisplay`, or a pinned `CGDirectDisplayID` — matching hardware `CGDirectDisplayID` directly between AppKit `NSScreen` and ScreenCaptureKit `SCDisplay`.
   - **Hot-Unplug Rescue**: On `NSApplication.didChangeScreenParametersNotification`, if a pinned or current display disconnects, both the HUD and capture target automatically rescue onto the primary/active display cleanly with zero offscreen traps.
3. **Process & Lifecycle Stealth**:
   - `Resources/Info.plist`: `LSUIElement = true` + `NSAudioCaptureUsageDescription` + `NSMicrophoneUsageDescription` + `NSSpeechRecognitionUsageDescription` + `NSScreenCaptureUsageDescription`.
   - `NSApp.setActivationPolicy(.accessory)` at Interview Mode entry (`.regular` in Maintenance Studio).
   - Pure AppKit `@main` `NSApplicationDelegate` with **zero** `NSStatusBar` Menu Bar icon and **zero** SwiftUI `WindowGroup` — launches into Maintenance Studio (`.regular`) and switches to zero-footprint `.accessory` on Interview Mode entry.
   - **Zero secondary system windows**: All settings, model selectors, context editors, and stealth audit views are rendered inline via `ZStack` inside `StealthPanel` (no `.sheet`, `.popover`, `.alert`, `.confirmationDialog`, `Menu`, `Picker(.menu)`, or `NSAlert`).
4. **Defense-in-Depth `StealthWindowGuard` & Self-Test**:
   - Observes `NSApp.windows` (KVO) and `NSWindow.didBecomeKeyNotification` / `didExposeNotification` / `willBeginSheetNotification` synchronously on the main thread to force `sharingType = .none` on every window owned by the app without 60–120 Hz update storms.
   - Zero-permission live audit via `CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID)` verifying every own-PID on-screen window reports `kCGWindowSharingState == 0`, plus optional visual capture self-test via `SCScreenshotManager`.

---

## Global Hotkeys (19 Carbon `RegisterEventHotKey` Shortcuts — Zero Accessibility Permission)

| Shortcut | Action |
|---|---|
| `⌥⇧H` | Toggle Stealth HUD visibility |
| `⌥⇧A` | Answer Now (manual Reasoner override from transcript/context) |
| `⌥⇧S` | Capture Screen & Analyze (single-shot JPEG -> Reasoner) |
| `⌥⇧L` | Toggle Listening (Live Observer or Local Speech) |
| `⌥⇧T` | Toggle Click-Through Mode (`ignoresMouseEvents`) |
| `⌥⇧C` | Clear Current Answer / Reset Turn |
| `⌥⇧←` / `⌥⇧→` / `⌥⇧↑` / `⌥⇧↓` | Nudge Stealth HUD position without touching mouse |
| `⌥⇧Space` | Cycle HUD Anchor Preset (`topCenter` / `topRight` / `topLeft` / `bottomRight` / `center`) |
| `⌥⇧M` | Move Stealth HUD to Next Display (multi-monitor jump) |
| `⌥⇧[` / `⌥⇧]` | Scroll Suggested Answer Up / Down (works even in Click-Through mode) |
| `⌥⇧V` | Ask Directly from Recent Audio Buffer (WAV) |
| `⌥⇧Z` | Toggle Ambient Capsule / Compact Pill ↔ Expanded HUD |
| `⌥⇧W` | Dismiss / Recall Ambient Whisper Ribbon |
| `⌥⇧Q` | Stage Screenshot for Multi-Screenshot Batch Q&A |
| `⌥⇧D` | Debug Screen Against Previous Answer (code diff refinement) |

---

## Module Boundaries

- **`Sources/InterviewMateCore/Contracts.swift`**: All core value types, errors, protocols, curated model presets, and `CoreServiceBundle` / `CoreServiceFactory`.
- **`Sources/InterviewMatePlatform/PlatformContracts.swift`**: All platform value types, protocols (`StealthWindowGuarding`, `StealthWindowControlling`, `RawAudioStreamServiceProtocol`, `ContinuousScreenWatcherProtocol`, `ContextMonitorServiceProtocol`, `LiveTranscriptionServiceProtocol`, `ScreenCaptureServiceProtocol`, `GlobalHotKeyServiceProtocol`, `PermissionsServiceProtocol`), and `PlatformServiceBundle` / `PlatformServiceFactory`.
- **`Sources/InterviewMateCore/CoreServiceBootstrap.swift`**: Wires real `GeminiAPIClient`, `GeminiLiveWebSocketClient`, `KeychainSecretStore`, `SettingsStore`, and `PromptBuilder` into `CoreServiceFactory.makeDefault()`.
- **`Sources/InterviewMatePlatform/PlatformServiceBootstrap.swift`**: Wires real `StealthWindowGuard`, `StealthWindowController`, `CoreAudioAndMicStreamService`, `ScreenCaptureKitWatcher`, `ScreenCaptureKitService`, `ContextMonitorService`, `LiveTranscriptionService`, `CarbonHotKeyService`, and `PermissionsService` into `PlatformServiceFactory.makeDefault()`.
- **`Sources/InterviewMateUI/` & `Sources/InterviewMateApp/`**: SwiftUI views, 4-stage Ambient HUD, Maintenance Studio, `InterviewSessionViewModel`, `InteractiveE2EHarness`, and thin `@main` launcher built strictly against protocol contracts.

---

## Build, `.pkg` / Homebrew Packaging & Verification CLI

### Build & Package from Source

```bash
# Run full unit test suite (164 tests: Core 73 + Platform 56 + App 35)
swift test

# Stage, clear extended attributes, inside-out codesign in /tmp, and atomically swap build/InterviewMate.app
./Scripts/bundle_app.sh release

# Build verified, non-relocatable macOS arm64 distribution installer -> dist/InterviewMate-v0.0.4-macos-arm64.pkg
./Scripts/package_pkg.sh --skip-build

# Render Homebrew Cask definition from release zip SHA-256
./Scripts/render_homebrew_cask.sh --version 0.0.4 --sha256 <zip-sha256> --output dist/interviewmate.rb
```

Optional signing environment variables:
- `CODESIGN_IDENTITY` (default `-` ad-hoc; pass `Apple Development: ...` to keep stable macOS TCC permissions across rebuilds).
- `INSTALLER_SIGN_IDENTITY` (optional Developer ID Installer certificate for `productbuild`).

### Verification & Preview CLI Flags

```bash
# 18-workflow real-app Interactive E2E harness (exercising all 19/19 Carbon hotkeys, real AppKit windows, PDFKit & FileMemoryStore)
build/InterviewMate.app/Contents/MacOS/InterviewMate --e2e-interactive-check

# Real WindowServer stealth audit on both Matte Obsidian and Frosted Glass surfaces (cgSharingState == 0)
build/InterviewMate.app/Contents/MacOS/InterviewMate --stealth-self-check --hold-seconds 2 --surface matte
build/InterviewMate.app/Contents/MacOS/InterviewMate --stealth-self-check --hold-seconds 2 --surface frosted

# Render @2x PNG UI previews (ambient-dormant, ambient-whisper, ambient-whisper-frosted, ambient-expanded-frosted, none, diff, compact, interview-exit-guard, maintenance-launch/models/context/prep/settings)
build/InterviewMate.app/Contents/MacOS/InterviewMate --render-preview /tmp/preview.png --drawer ambient-whisper
```

### Repository Layout

```text
Package.swift
LICENSE                     # MIT License
CONTRIBUTING.md             # Contributor setup, testing, and stealth/Gemini 4+ PR checklist
CHANGELOG.md
.github/
  PULL_REQUEST_TEMPLATE.md
  ISSUE_TEMPLATE/           # Structured Bug Report & Feature Request issue forms
  workflows/
    ci.yml                  # PR & main CI on macos-15 (swift test, Release .app, scripts & cask check)
    release.yml             # Tag-triggered macOS arm64 release (.pkg + .zip + SHA256SUMS + Homebrew Cask)
    pages.yml               # GitHub Pages deployment for site/
docs/
  ARCHITECTURE.md
  PROMPTS.md
  MEMORY_DESIGN.md
site/                       # Static editorial showcase webpage & @2x rendered assets
Resources/
  AppIcon.icns              # Continuous-squircle frosted-prism macOS app icon
  Info.plist                # CFBundleShortVersionString 0.0.4, CFBundleIconFile=AppIcon, LSUIElement=true
Scripts/
  bundle_app.sh             # /tmp staging, xattr cleanup, inside-out codesign, atomic .app swap
  package_pkg.sh            # Non-relocatable arm64 macOS 14+ distribution .pkg builder & verifier
  render_homebrew_cask.sh   # Reproducible Homebrew Cask generator (`interviewmate.rb`)
Sources/
  InterviewMateCore/
  InterviewMatePlatform/
  InterviewMateUI/
  InterviewMateApp/
Tests/
  InterviewMateCoreTests/     # 73 tests
  InterviewMatePlatformTests/ # 56 tests
  InterviewMateAppTests/      # 35 tests (164 total)
```
