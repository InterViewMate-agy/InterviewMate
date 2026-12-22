# Changelog

All notable changes to InterviewMate are documented in this file.

## [Unreleased]

### Added
- **Opt-In Gemini 4 KV-Cache Prefix Prefill (`GeminiAPIClient`, `MemoryBudgeter`, `PromptBuilder`, `MaintenanceStudioView`)**: Separated session-invariant `staticReasonerBlock` (preserving up to ~4,800 tokens of full CV, uploaded Research Decks, Projects, STAR Stories, and Prep Brief in deterministic query-independent order) from volatile per-turn `LiveLocalMemory` (deferred to the `user` turn) and kept `systemInstruction` 100% byte-identical across Turn 1, Follow-Up, and Debug turns. Added unary + SSE `/v1beta/interactions` transport with `cachedContentTokenCount` telemetry, expired-anchor full-message retry, and transparent same-model/backup fallback, exposed behind a locked Maintenance Studio → Models & Fallback toggle (**KV-Cache Prefix Prefill (Lower Cost)**, off by default to preserve lowest ~1.7s TTFT; ~40–50% lower input cost when enabled).
- **Human-Paced Preset Preambles & Cognitive-Time HUD (`PromptBuilder`, `HumanReadingPacer`, `MarkdownBlockView`, `AnswerStreamView`)**: Redesigned the base readability contract and all 6 interview presets (`.leetcode`, `.systemDesign`, `.behavioral`, `.researchDeepDive`, `.quant`, `.general`) around collaborative human interview pacing (clarify boundaries/scope first → plain-English high-level idea + check-in → step-by-step plan/code/derivation → dry-run & twist, zero dense prose paragraphs). Added visual numbered stage badges + a quiet horizontal Stage Jump Bar in `AnswerStreamView`, and `HumanReadingPacer` content-aware dwell scaling so Expanded HUD auto-recede (`25s → up to 180s`), ghost-dim delay (`10s → up to 45s`), and 2-line Whisper TTL (`12s → up to 22s`) respect live divided-attention human reading time.
- **Surface-Aware Screen Input (`InterviewScreenSurface`, `ScreenCaptureKitService`, `ContextMonitorService`)**: Added automatic browser-tab & app surface detection for Google Colab/Jupyter notebooks, Google Docs, CoderPad/CodePad/HackerRank/LeetCode sandboxes, Excalidraw/Miro/FigJam whiteboards, and local IDEs; added lightweight same-app browser tab-title polling + pre-capture active-window refresh so tab switches (Meet → Colab → Google Docs → CodePad) never stay stale; and raised single-shot Reasoner screenshot capture resolution from `1600px` (`0.78`) to `2048px` (`0.84`) for sharp small-font tracebacks and split-pane code.

### Changed
- **CI Runner Split & `gemini-helium` Alias Matching (`.github/workflows/ci.yml`, `.github/workflows/release.yml`, `Scripts/bundle_app.sh`, `InterviewSessionViewModel`)**: Split shell/JS/plist/Homebrew Cask static validation onto `ubuntu-latest` (running on all PRs and pushes), added `SWIFT_ARCH` support and `lipo -archs` verification to `bundle_app.sh`, and routed trusted owner-only macOS `arm64` build/test/release jobs onto an isolated ephemeral self-hosted Apple Silicon VM runner (`[self-hosted, macOS, ARM64, interviewmate-ci]`); matched Google's served `gemini-helium` model version against requested `gemini-4-helium` so no false fallback notice appears.

### Security
- **Untrusted Tag Escaping (`PromptBuilder`)**: Hardened `wrapUntrusted(_:tag:)` closing-tag escaping to neutralize whitespace-padded, zero-width/control-character, fullwidth-delimiter, and HTML-entity closing-tag variants while preserving normal text.
- **Non-Blocking Memory Store File Open (`FileMemoryStore`)**: Added `O_NONBLOCK` on `open(..., O_RDONLY | O_NOFOLLOW)` (clearing `O_NONBLOCK` after `S_IFREG` verification) so a planted FIFO cannot block `loadGlobalMemory` or session loads indefinitely while holding the file-store lock.
- **Clipboard Privacy & Bounds Hardening (`ContextMonitorService`, `DocumentImportService`)**: Expanded ignored sensitive/transient pasteboard UTI markers (`1Password`, `TransientPasteboardType`, `TypeIt4Me`, pasteboard generator, `KeeWeb`), added `changeCount` TOCTOU re-checks around pasteboard reads, re-based non-zero-`startIndex` `Data` slices and clamped negative `maxCharacters`, and prevented `Int.max` overflow in bounded document reads.
- **Release Tag Verification (`.github/workflows/release.yml`)**: Validated `inputs.tag` and checked out `refs/tags/<tag>` on manual `workflow_dispatch` runs, asserting `HEAD` matches the resolved tag commit before building and publishing release assets.

### Fixed
- **Gemini 4+ Streaming & Live Session Reliability**: Surfaced in-band HTTP 200 SSE/JSON `error` payloads in `GeminiAPIClient` so pre-output fallback triggers cleanly; guarded `GeminiLiveWebSocketClient` proactive rollover error/exit paths with `sessionGeneration`; emitted silent `toolResponse` auto-acknowledgements for empty `delegate_to_reasoner` payloads and unsupported tool calls in `LiveWireCodec`.
- **Audio, Vision & Stealth Concurrency Safety**: Compacted consumed bytes in `PCMChunkAccumulator` instead of retaining slices across long sessions; bounded extreme finite/non-finite ring-buffer sample rates and capacities; atomically displaced prior streams/sessions in `CoreAudioAndMicStreamService`, `LiveTranscriptionService`, `DynamicScreenWatcher`, and `ContextMonitorService`; guarded `FrameDiffGate` against backward wall-clock jumps; preserved `pendingFrameTarget` dimensions across mid-morph anchor snaps and display reconfiguration in `StealthWindowController`; and updated `StealthWindowGuard` and `ScreenCaptureKitService` self-audit/window-exclusion checks.
- **ViewModel Persistence, Mode Locks & Live Observer Epochs**: Added generation/barrier serialization, top-of-task cancellation checks, and `deletedIDs` tracking across settings/session persistence and `flushPendingSaves()`, preserving unrelated session saves on delete and draining prior writes before scratch entry; isolated Maintenance vs. Interview stealth audits via `stealthAuditEpoch`; propagated listening epochs across Live Observer `inspect_screen` awaits; aligned follow-up thinking-level clamping and preset capture modes; and routed remaining Settings/Metadata toggles through `operatingMode == .maintenance` guards.

## [v0.0.4] — 2026-12-21

Homebrew distribution, full live Gemini 4+ model selection (including `gemini-4-helium`), MIT open-source licensing, and GitHub contribution workflow.

### Homebrew Cask Support (`brew install`)
- **One-Command Install**: Published Homebrew Cask support via `InterViewMate-agy/homebrew-tap` (`brew install --cask InterViewMate-agy/tap/interviewmate && xattr -dr com.apple.quarantine /Applications/InterviewMate.app`) with automatic SHA-256 verification, `macos >= :sonoma` / `arch: :arm64` guards, clean `/Applications/InterviewMate.app` installation (no `sudo` required), and `zap` uninstall paths.
- **Reproducible Cask Generation**: Added `Scripts/render_homebrew_cask.sh` and wired `.github/workflows/release.yml` to generate, syntax-check (`ruby -c`), upload `interviewmate.rb` as a GitHub Actions workflow artifact, and optionally sync `InterViewMate-agy/homebrew-tap` when `HOMEBREW_TAP_TOKEN` is configured.

### Complete Live Gemini 4+ Model Catalog & Selection
- **Verified Live Gemini API Models**: Audited `generativelanguage.googleapis.com/v1beta/models` and added **`gemini-4-helium`** (`Gemini 4 Helium`, `1M -> 64k`, `LOW`/`MEDIUM`/`HIGH`/`XHIGH` thinking) as a first-class curated Gemini 4+ model alongside `gemini-4-hydrogen`, `gemini-4-neon`, `gemini-4-carbon`, and `gemini-4-live` (keeping retired `gemini-4-argon` blocked).
- **Alias & Dynamic Discovery Support**: Recognized Google's live unversioned `gemini-helium` alias cleanly (deduplicating against `gemini-4-helium` when both appear in `/v1beta/models`, while surfacing `gemini-helium` if `gemini-4-helium` is absent), calibrated live output token limits (`64k` on Hydrogen/Helium/Neon/Live, `32k` on Carbon), and respected `thinking: false` on dynamically discovered future Gemini 4+/5+ models.
- **Upgraded Models & Fallback UI**: Auto-syncs live Gemini 4+ models from the Gemini API (`/v1beta/models`) when opening Maintenance Studio → Models & Fallback, displays exact canonical model IDs, token windows (`1M in / 64k out`), and `API` badges on dynamically discovered models, and switches the Fallback Chain quick-add chips into a scrollable bar so any number of discovered models remain accessible without clipping.

### MIT License & GitHub Contribution Workflow
- **MIT License**: Licensed the project under the standard [MIT License](LICENSE).
- **GitHub Contribution Workflow**: Added [`.github/workflows/ci.yml`](.github/workflows/ci.yml) (`macos-15` PR & `main` CI running `swift test`, Release `.app` bundle + `codesign`, shell/JS validation, and Homebrew Cask rendering), [`CONTRIBUTING.md`](CONTRIBUTING.md), [`.github/PULL_REQUEST_TEMPLATE.md`](.github/PULL_REQUEST_TEMPLATE.md), and structured GitHub Issue Forms under `.github/ISSUE_TEMPLATE/`.

## [v0.0.3] — 2026-12-21

Ambient Presence, Frontier ML & Quant Preambles release (`InterviewMate-v0.0.3-macos-arm64.pkg` + `.zip`), transforming Locked Interview Mode into a calm, webcam-aligned, progressive stealth surface.

### 4-Stage Ambient Presence & Top-Center Camera-Axis Morphing
- **Single-Panel Progressive Morphing**: Smoothly transitions strictly inside the single hardened `StealthPanel` (`windowCount == 1`, `cgSharingState == 0`, zero child windows) across **Dormant Capsule (`236×36pt`)** → **Ambient Whisper Ribbon (`560×104pt`)** → **Expanded Answer Stage (`780×560pt` / `1040×620pt` Wide Diff)** → **Auto-Recede**, keeping `midX` and `maxY` pinned `8pt` below the MacBook notch / webcam (`StealthAnchorPreset.topCenter`) while respecting macOS Reduce Motion (`⌥⇧H` panic-hide stays instantaneous `0ms`).
- **Presence Styles (`AmbientPresenceStyle`)**: Choose **Ambient Whisper** *(default — Whisper-First with automatic code/diff escalation)*, **Ambient Auto-Expand**, or **Classic HUD** in Maintenance Studio → Settings.
- **Zero-Accessibility Hover-to-Wake (`NSTrackingArea`)**: Native AppKit hover tracking inside `StealthPanel` smoothly lifts ghost opacity on pointer entry without requiring macOS Accessibility permissions, automatically suspending whenever Click-Through (`⌥⇧T`) or Hide (`⌥⇧H`) is active.
- **Ghost Dimming & Respectful Pause Locks**: Quietly dims opacity (`0.45`) after idle inactivity (`ghostDimDelaySeconds`) and optionally auto-recedes (`autoRecedeDelaySeconds`), strictly pausing whenever hovered, focused in Quick Ask, actively streaming, viewing Code Diff, or displaying the 1.5s Hold-to-Exit guard.

### Proactive `gemini-4-live` Micro-Whispers & Streaming `Lead:` Extraction
- **3rd `NON_BLOCKING` Observer Tool (`emit_ambient_whisper`)**: Surfaces rate-limited (`>= 12s` cooldown) sub-second micro-cues (`Lead`, `Edge Case`, `Big-O`, `Metric`, `Story`, `Follow-Up`) with automatic `SILENT` tool responses and strict `.leetcode` zero-Global-Memory isolation.
- **Streaming Lead-First Reveal**: Extracts balanced `**Lead:**` hooks and supporting anchor bullets from Tier-2 Reasoner streams in real time onto the Whisper Ribbon, automatically escalating to the Expanded HUD when fenced code blocks (`containsCodeFence`) or debug diffs arrive.
- **19th Carbon Global Hotkey (`⌥⇧W`)**: Dismisses or recalls the latest Ambient Whisper Ribbon without touching the mouse; `⌥⇧Z` expands/collapses the Ambient HUD.

### Optional Frosted Glass Stealth Surface & Maintenance Controls
- **Surface Material (`AmbientSurfaceStyle`)**: Keep **Matte Obsidian** *(default)* or toggle **Frosted Glass** (`NSVisualEffectView` `.hudWindow` hosted inside `StealthPanel`, verified `cgSharingState == 0`, `.transient`, `hasShadow == false`).
- **Maintenance Studio Ambient Settings**: Configure Presence Style, Surface Material, Proactive Whispers & cooldown, Ghost Dimming, Auto-Recede, Auto-Expand on Code/Diff, and Top-Center camera anchoring before locking into Interview Mode.

### Frontier ML & Quant Preambles, macOS Installer (`.pkg`) & Strict E2E Verification
- **Frontier ML & Quant Interview Preambles (6 Presets)**: Calibrated all 6 presets, Tier-1 Observer, and 5-layer ML Debug Triage against OpenAI, Google DeepMind, Anthropic, Meta (FAIR/GenAI/MLE), Apple (AIML), and top quantitative trading/research loops (Jane Street, Citadel, Optiver, SIG, Two Sigma, D.E. Shaw, HRT, Jump). Added the dedicated **Quant / Trading (`.quant`)** preset (`Prep + Live Only` memory boundary, `gemini-4-carbon` primary + screen routing, probability/EV/Markov/martingales/Itô SDEs, `n=1,2` sanity checks, market making/adverse selection/Kelly sizing, econometrics/backtest hygiene, and low-latency C++/Python Monte Carlo coding).
- **macOS Distribution Installer (`.pkg`)**: Added `Scripts/package_pkg.sh` building a non-relocatable `arm64` macOS 14.0+ distribution `.pkg` installing cleanly into `/Applications/InterviewMate.app`, published alongside `.zip` and `SHA256SUMS.txt` via `.github/workflows/release.yml`.
- **Strict Real-App Interactive E2E & Unit Suite**: Added `--e2e-interactive-check` exercising **18 real-app interactive end-to-end workflows** (all **19/19** Carbon global hotkeys, **163/163** unit tests across Core 72 + Platform 56 + App 35) across mounted AppKit windows, real PDF/Markdown document import, Interview Mode locking, Ambient 4-stage morphing, hover-to-wake, whisper cooldown/recall, LeetCode & Quant zero-CV isolation, Hold-to-Exit Guard, and Frosted Glass WindowServer stealth verification.

## [v0.0.2] — 2026-12-13

Major architecture, workflow, and visual refinement release (`InterviewMate-v0.0.2-macos-arm64.zip`).

### Dual-Mode Separation: Maintenance Studio vs. Locked Stealth Interview Mode
- **Maintenance Studio (`AppOperatingMode.maintenance`)**: Launches in a calm, standard macOS window (`NSApplication.ActivationPolicy.regular`) with a 210pt obsidian sidebar (**Launch**, **Models & Fallback**, **Context & Docs**, **Prep & Review**, **Settings**) for pre-call setup and post-interview review.
- **Locked Interview Mode (`AppOperatingMode.interview`)**: Enters zero-footprint stealth (`NSWindow.sharingType = .none`, `.transient`, `hasShadow = false`, `.accessory`, zero Menu Bar/Dock/child windows) with all API key, model, preset, memory, and file-upload mutations strictly locked out.
- **Accident-Proof 1.5s Hold-to-Exit Guard**: Returning from Locked Interview Mode to Maintenance Studio requires holding an inline exit control for 1.5 seconds (releasing early resets smoothly), preventing accidental disclosure of a visible window mid-interview.

### Gemini 4+ Only Policy & Explicit Fallback Model Chain
- **Gemini 4+ Enforcement**: Dropped all legacy Gemini 1.x / 2.x / 3.x models and retired `gemini-4-argon` via `GeminiModel.isSupportedGemini4OrNewer(_:)`, auto-migrating persisted settings to `gemini-4-hydrogen`, `gemini-4-neon`, `gemini-4-carbon`, and `gemini-4-live` (and upgrading legacy `.minimal` thinking to `"LOW"`).
- **User-Configurable Fallback Model Chain**: Configure, add, remove, and reorder your exact pre-first-token failover chain in Maintenance Mode before entering locked stealth (`AppSettings.fallbackModelChain`, default `gemini-4-neon` → `gemini-4-hydrogen`), plus safe read-only fallback stepping during live calls.

### 5 Specialized Interview Presets
- **LeetCode / DSA (`.leetcode`)**: Pure algorithm & coding rubric with **zero Global Memory / zero Prep Brief clutter** (`usesGlobalMemory = false`), defaulting to `gemini-4-neon` with tailored chips (`Debug Screen`, `Optimize Big-O`, `Edge Cases`, `Dry-Run Trace`, `Follow-Up Scale`).
- **System Design (`.systemDesign`)**, **Behavioral / Leadership (`.behavioral` with live story-uniqueness guard)**, **Research & Project Deep Dive (`.researchDeepDive`)**, and **General Technical (`.general`)**, each with dedicated prompts, memory boundaries, model defaults, and quick refinement chips.

### Context Document Library & Diff-Aware Updates
- Upload and replace `.pdf`, `.md`, and `.txt` **CV / Resume**, **Research Decks**, **Project Briefs**, **Architecture Docs**, and **Notes** in Maintenance Mode (`GlobalMemory.documents`) with `CryptoKit` SHA-256 content-hash tracking.
- Diff-aware `extractContextUpdatesFromDocument` compares updated documents against previous revisions to propose `.pending` Global Memory cards without ever auto-mutating permanent memory.

### Multi-Display HUD & Screen Capture Routing (`⌥⇧M`)
- Configure **Stealth HUD Display** (`Follow Active`, `Primary / Camera`, or a pinned hardware monitor) independently from **Screen Capture Target** (`Follow Interview App` capturing the frontmost non-InterviewMate monitor, `Primary`, or a pinned monitor) with automatic hot-unplug rescue.
- Added global hotkey #18: **`⌥⇧M` — Move HUD to Next Display** (works even in Click-Through or Compact Pill mode).

### Brand Identity & Editorial Showcase Site
- Designed a new frosted-glass prism **"M"** + emerald stealth dot macOS app icon (`Resources/AppIcon.icns`) and Retina website marks (`site/assets/logo.svg`, `logo.png`, `favicon.png`, `apple-touch-icon.png`).
- Redesigned the GitHub Pages showcase site (`site/`) with calm editorial restraint, generous whitespace, interactive 5-view screenshot showcase, 5-preset explorer, and streamlined `v0.0.2` install & shortcuts guide.

## [0.0.1] - 2026-12-13

Initial public macOS Apple Silicon (`arm64`) release (`InterviewMate-v0.0.1-macos-arm64.zip`).

### Screen-Sharing Invisibility & Zero-Footprint Stealth
- **WindowServer Exclusion (`cgSharingState == 0`)**: `StealthPanel` initializes deferred (`defer: true`) and hard-locks `NSWindow.sharingType = .none`, verified live via `--stealth-self-check` (`CGWindowListCopyWindowInfo`) and `StealthWindowGuard`.
- **Zero OS Chrome Footprint**: Runs as an `.accessory` agent (`LSUIElement = true`) with **zero** Dock icon, **zero** Menu Bar (`NSStatusItem`) icon, **zero** `⌘Tab` presence, **zero** WindowServer drop shadow (`hasShadow = false`), and hidden from Mission Control / Exposé via `NSWindow.CollectionBehavior.transient`.
- **Zero Child Windows**: 100% inline SwiftUI `ZStack` drawers (**Models**, **Memory**, **Settings**, **Stealth Audit**) with no native `.sheet`, `.popover`, `.alert`, `.confirmationDialog`, `Menu`, or `Picker` windows.
- **No Persistent Purple Screen-Capture Pill by Default**: Captures interviewer system audio via macOS 14.2+ CoreAudio Process Taps (`AudioHardwareCreateProcessTap`, falling back to `SCStream` audio-only on macOS 14.0–14.1) paired with **Dynamic On-Demand** single-shot `SCScreenshotManager` vision (`VisionTriggerMode`: `.dynamicOnDemand`, `.windowSwitchDiffGated`, `.continuous1FPSDiffGated`, `.off`).

### Two-Tier Selectable Gemini Engine & Prompt Harness
- **Tier 1 — Silent Live Observer (`gemini-4-live` / `gemini-3.8-live`)**: Continuous 16 kHz PCM audio + event-driven JPEG vision over Gemini Live WebSocket (`v1beta BidiGenerateContent`) with `slidingWindow` context compression, `sessionResumption` + proactive `goAway` rollover, silent audio-output discard, anti-spam negative trigger filtering, and `NON_BLOCKING` `inspect_screen` + `delegate_to_reasoner` tools.
- **Tier 2 — Mode-Routed Selectable Reasoners**: Native `URLSession` SSE streaming (`x-goog-api-key` supporting both `AIza…` and `AQ.…` Google AI Studio keys plus optional Vertex AI Express backend), separating **Fast Verbal** (`gemini-3.5-flash-lite` / `gemini-3.8-flash`) from **Deep Coding / Screen** (`gemini-4-neon` / `gemini-4-hydrogen` / `gemini-4-carbon`), dynamic `/v1beta/models` catalog discovery, and custom model IDs.
- **Automatic Pre-First-Token Failover Ladder**: Seamless step-down failover (`gemini-4-carbon` → `gemini-4-neon` → `gemini-4-hydrogen` → `gemini-3.8-flash` → `gemini-3.5-flash-lite`) on transient HTTP 429 / 5xx / network failures before token 1 (never mid-stream or on auth errors), annotated with an inline fallback badge.
- **Multi-Screenshot Staging, Stateful Follow-Ups & Debug Diff**: Stage up to 5 screenshots in RAM (`⌥⇧Q`, zero disk writes), refine answers via true 3-turn `[user, model, user]` follow-ups and 1-click chips (**Debug**, **Optimize**, **Edge Cases**, **Shorter**, **30s Spoken**), and inspect green/red line-numbered `CodeDiffEngine` diffs (`⌥⇧D`).
- **Local Speech Fallback**: 1-click toggle to on-device macOS `SFSpeechRecognizer` (with 50s rolling rotation) for zero Live WebSocket cost.

### Global + Local Interview Memory System
- **Local-First Private Storage (`0700`)**: Atomic JSON persistence under `~/Library/Application Support/InterviewMate/Memory/` with resilient decoding and legacy `InterviewContext` migration.
- **Global Profile + Stealth-Safe CV Import**: Reusable Projects, STAR Stories, Technical Notes, Core Stack, Target Level, and Permanent Facts, plus native Apple `PDFKit` `.pdf` / `.md` / `.txt` import (inline drag-and-drop/paste anytime; native `NSOpenPanel` strictly gated to pre-call setup).
- **Prep Sessions, 0 ms Async Live Memory & Confirmed Promotion**: Structured Gemini JSON Schema `PrepBrief` generation, off-critical-path `gemini-3.5-flash-lite` live session extraction (`candidateCommitments`, `interviewerConstraints`, `qaTakeaways`, `unsavedFactsMentioned`), 3-layer token-budgeted prompt injection (`<= 450t` Observer / `<= 2,200t` Reasoner), and human-confirmed Local → Global promotion (Global Memory is never mutated automatically).

### Calm Minimalist HUD & 17 Carbon Global Hotkeys
- **Calm Matte-Obsidian UI**: Quiet 40pt header, 70%+ answer focus, 28pt collapsed live caption bar, unified 38pt composer, and 44pt floating **Compact Pill Mode** (`⌥⇧Z`).
- **17 Accessibility-Free Global Hotkeys**: Carbon `RegisterEventHotKey` controls for Show/Hide (`⌥⇧H`), Compact Pill (`⌥⇧Z`), Click-Through (`⌥⇧T`), Listen (`⌥⇧L`), Answer (`⌥⇧A`), Recent 20s Audio (`⌥⇧V`), Screen Solve (`⌥⇧S`), Stage Screenshot (`⌥⇧Q`), Debug Diff (`⌥⇧D`), Clear (`⌥⇧C`), Hands-Free Scroll (`⌥⇧[` / `⌥⇧]`), Nudge (`⌥⇧←/→/↑/↓`), and Anchor Snap (`⌥⇧Space`).

### Hardening & Reliability
- Lock-free CoreAudio HAL IOProc dispatch onto dedicated serial worker queues, per-speaker stereo mixing in `.both` mode, `CMBlockBuffer` lifetime safety, and non-deadlocking Speech recognition callbacks with exponential error backoff.
- Process-wide weak-token Carbon hotkey registry preventing trampoline UAF and off-main HIToolbox teardown.
- Bounded SSE/WebSocket framing, `NSLock`-free/actor-safe async cancellation, password-manager concealed clipboard skipping, symlink/FIFO-safe single-open `fstat` document import with PDF page/character caps, and atomic inside-out `.app` bundle signing in `Scripts/bundle_app.sh`.

### System Requirements
- **macOS 14.0+** (macOS 14.2+ recommended for CoreAudio Process Tap zero-indicator system audio)
- **Apple Silicon (`arm64`)**
- **Google Gemini API Key** (Google AI Studio `AIza…` / `AQ.…`, stored in macOS Keychain or `GEMINI_API_KEY`)
