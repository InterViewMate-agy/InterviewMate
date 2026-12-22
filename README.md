<p align="center">
  <img src="site/assets/logo.png" width="64" height="64" alt="InterviewMate logo" />
</p>

<h1 align="center">InterviewMate</h1>

<p align="center">
  <strong>An ambient macOS interview copilot that stays invisible on screen shares.</strong><br/>
  Prepare in a dedicated studio. Switch into a quiet, webcam-aligned stealth overlay when the call starts.
</p>

<p align="center">
  <code>macOS 14.0+</code> · <code>Apple Silicon (arm64)</code> · <code>Gemini 4+</code> · <code>MIT License</code> · <code>Zero Screen-Share / Menu Bar / Dock Footprint</code>
</p>

---

## How It Works

### 1. Prepare Before the Call — Maintenance Studio

Set up your Gemini API key, choose an interview preset, upload your CV or research decks, configure fallback models, and assign displays in a normal macOS window before joining the call.

<p align="center">
  <img src="site/assets/v3-maintenance-launch.png" width="760" alt="Maintenance Studio Launcher with specialized interview presets and Ambient Presence setup" />
</p>

---

### 2. Stay Invisible During the Call — Ambient Presence Under Your Webcam

Entering **Stealth Interview Mode** closes Maintenance Studio, locks all settings behind a 1.5-second Hold-to-Exit guard, and anchors a zero-footprint overlay beneath your camera that stays completely invisible on Zoom, Meet, Teams, Slack, Discord, and OBS.

#### Resting Capsule (`236×36`)
Quietly monitors the conversation below your webcam, dims softly when idle, and wakes on hover.

<p align="center">
  <img src="site/assets/v3-ambient-dormant.png" width="236" alt="Dormant Ambient Capsule beneath the webcam" />
</p>

#### Whisper Ribbon (`560×104` — Matte Obsidian or Frosted Glass)
Surfaces a 1-line opening thesis or proactive micro-cue (missed edge case, Big-O check, or metric recall) so you can start answering immediately while maintaining natural eye contact, then recedes automatically.

<p align="center">
  <img src="site/assets/v3-ambient-whisper.png" width="560" alt="Matte Obsidian Ambient Whisper Ribbon" />
</p>

<p align="center">
  <img src="site/assets/v3-ambient-whisper-frosted.png" width="560" alt="Frosted Glass Ambient Whisper Ribbon" />
</p>

#### Expanded Stealth HUD (`780×560`)
Expands seamlessly when an answer includes code, diffs, or deeper trade-offs — with 1-click refinement chips tailored to your interview round.

<p align="center">
  <img src="site/assets/v3-interview-leetcode.png" width="760" alt="Expanded Locked Stealth HUD during a LeetCode interview" />
</p>

---

## Built for Real Technical, ML & Quant Interviews

- **LeetCode / DSA & ML Coding** — Algorithms, from-scratch NumPy/PyTorch ML primitives, and progressive multi-part systems coding with zero CV clutter.
- **System Design** — Distributed systems, LLM serving/VRAM/KV-cache math, RecSys, and on-device architectures.
- **Behavioral & Leadership** — Resume-grounded STAR stories with automatic story-uniqueness tracking.
- **Research & Project Deep Dive** — Grounded defense of uploaded papers/decks, ablations, critiques, and experimental design.
- **Quant / Trading** — Probability, expected value, martingales, market making & adverse selection, game theory, econometrics/time-series, and low-latency C++/Monte Carlo coding (zero CV clutter, preserves Prep Briefs).
- **General Technical** — Concise technical Q&A and first-principles math / ML theory derivations.

---

## Install (`v0.0.4`)

Requires **macOS 14.0+** (`14.2+` recommended), **Apple Silicon**, and a **Google Gemini 4+ API key** (supports `gemini-4-hydrogen`, `gemini-4-helium`, `gemini-4-neon`, `gemini-4-carbon`, `gemini-4-live`, and live `/v1beta/models` discovery).

### Homebrew (Recommended)

```bash
brew install --cask InterViewMate-agy/tap/interviewmate
xattr -dr com.apple.quarantine /Applications/InterviewMate.app
```

*(Upgrade anytime with `brew upgrade --cask interviewmate`.)*

### macOS Installer (`.pkg`)

Alternatively, download **`InterviewMate-v0.0.4-macos-arm64.pkg`** from [GitHub Releases](https://github.com/InterViewMate-agy/InterviewMate/releases/latest) to install into `/Applications/InterviewMate.app`:

```bash
sudo installer -pkg InterviewMate-v0.0.4-macos-arm64.pkg -target /
sudo xattr -dr com.apple.quarantine /Applications/InterviewMate.app
open /Applications/InterviewMate.app
```

*(Prefer the GUI installer? Clear quarantine on the downloaded `.pkg` first with `xattr -d com.apple.quarantine InterviewMate-v0.0.4-macos-arm64.pkg && open InterviewMate-v0.0.4-macos-arm64.pkg` — or approve via **System Settings → Privacy & Security → Open Anyway**. A portable `.zip` archive is also published on Releases.)*

### Essential Shortcuts

| Shortcut | Action |
|---|---|
| `⌥⇧H` | Instant hide / show Stealth HUD |
| `⌥⇧Z` | Expand / collapse Ambient HUD |
| `⌥⇧W` | Dismiss / recall Whisper Ribbon |
| `⌥⇧S` | Capture screen & solve |
| `⌥⇧D` | Debug screen & show code diff |
| `⌥⇧M` | Move HUD to next display |

See [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md#global-hotkeys-19-carbon-registereventhotkey-shortcuts--zero-accessibility-permission) for all 19 global shortcuts.

---

## Documentation

All technical architecture, prompt engineering, memory internals, build instructions, and verification workflows live in `docs/`:

- **[Architecture, Stealth & Build Guide](docs/ARCHITECTURE.md)** — WindowServer exclusion, CoreAudio Process Tap, Ambient morphing, Gemini 4+ protocol, multi-display routing, source builds, `.pkg` packaging, and QA CLI tools.
- **[Prompt Engineering & Frontier ML Preambles](docs/PROMPTS.md)** — Tier-1 Observer & Tier-2 Reasoner rubrics, preset calibration, and prompt-injection boundaries.
- **[Memory System Design](docs/MEMORY_DESIGN.md)** — Local-first Global + Local Memory, Context Document Library, token budgeting, and human-confirmed promotions.
- **[Contributing Guide](CONTRIBUTING.md)** — Local build/test/E2E/stealth checklist, PR workflow, and CI invariants.
- **[Changelog](CHANGELOG.md)** — Release history.

---

## License

Released under the [MIT License](LICENSE).
