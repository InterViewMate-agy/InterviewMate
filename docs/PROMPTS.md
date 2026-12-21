# InterviewMate Prompt Engineering Architecture (`v0.0.3`)

InterviewMate splits live interview assistance across two specialized **Gemini 4+** models, each governed by a dedicated, preset-aware system prompt constructed in [PromptBuilder.swift](../Sources/InterviewMateCore/Prompting/PromptBuilder.swift):

1. **Tier-1 Silent Live Observer (`gemini-4-live` or newer `bidiGenerateContent` models)**: Continuous low-latency audio/vision sentinel over Gemini Live WebSockets (`BidiGenerateContent`). Its sole job is silent turn detection, anti-spam filtering, dynamic visual capture triggering (`inspect_screen`), proactive ambient micro-cues (`emit_ambient_whisper`), and high-signal question routing (`delegate_to_reasoner`), tailored by the active preset's `observerFocusHint`.
2. **Tier-2 Selectable Reasoner (`gemini-4-hydrogen`, `gemini-4-neon`, `gemini-4-carbon`, or newer Gemini 4+/5+ models)**: High-precision SSE-streaming answer generator tuned for Ambient Whisper-First delivery (`extractLeadWhisper`) and 0.5-second glanceability on a locked stealth HUD, immediate spoken openers, conversation continuity, strict untrusted-data XML delimiter boundaries, preset-specific rubrics, and explicit user-configured failover chains.

> **Strict Gemini 4+ Policy**: Legacy Gemini 1.x / 2.x / 3.x models (`gemini-3.5-flash-lite`, `gemini-3.8-flash`, `gemini-3.8-live`) and retired `gemini-4-argon` are rejected across model discovery, REST requests, Live WebSockets, and failover chains.

---

## 1. Instruction Hierarchy & Untrusted Data Boundaries

Every system prompt (Tier-1 Observer, Tier-2 Reasoner, and all `MemoryOrchestrator` structured-JSON workflows) enforces a non-negotiable instruction hierarchy rule:
- External/dynamic content is strictly wrapped inside explicit XML tags (`<untrusted_transcript>`, `<untrusted_clipboard>`, `<untrusted_active_window>`, `<untrusted_job_description>`, `<untrusted_resume>`, `<untrusted_memory>`, `<untrusted_cv>`, `<untrusted_document>`, `<untrusted_previous_document>`) via `PromptBuilder.wrapUntrusted(_:tag:)`.
- Embedded closing tags (`</tag`) are escaped case-insensitively (`<\/tag`) so malicious text on screen, in a clipboard, or inside an uploaded PDF can never break out of its data delimiter or override system rules.

---

## 2. Five Specialized Interview Presets (`InterviewPresetProfile`)

Users choose an **Interview Preset** in Maintenance Mode before locking into the Stealth Interview HUD. Each preset tailors BOTH the Tier-1 Observer focus, the Tier-2 Reasoner rubric, memory injection scope (`MemoryBudgeter`), default Gemini 4+ model & thinking depth, and HUD quick chips. All five presets are calibrated for both classic SWE loops and 2025–2026 frontier ML/AI interview loops (**OpenAI, Google DeepMind, Anthropic, Meta FAIR/GenAI/MLE, Apple AIML/Foundation Models**):

| Preset | Global Memory | Prep Brief | Live Local Memory | Tailored Tier-2 Output Rubric |
|---|---|---|---|---|
| **LeetCode / DSA** (`.leetcode`) | **OFF** *(zero CV/resume/projects/docs)* | **OFF** | **ON** | `**Lead:**` pattern / ML primitive invariant / stateful design + Time/Space Big-O -> **Clarify** -> **Brute → Optimal Intuition** -> **Clean Idiomatic Code** (with adaptive branches for **ML Primitives From-Scratch** — inline tensor shapes, `bf16`/`fp16` `float32` accumulation, post-scale `-inf` masking, no `torch.nn` shortcuts — and **Progressive Multi-Part Systems Coding** — modular state extensible for Parts 2–4) -> **Dry-Run & Likely Follow-Ups** |
| **System Design** (`.systemDesign`) | **ON** *(prioritizes Architecture Docs + Scale Projects)* | **ON** | **ON** | `**Lead:**` 1-line Senior/Staff thesis -> **Scope & Back-of-the-Envelope Numbers** (QPS/SLO + ML/LLM VRAM `~16B/param`, KV-cache `2·L·H_kv·d·B·S·bytes`, prefill FLOP/TTFT vs. decode HBM/TPOT, or on-device RAM/ANE/thermal budgets) -> **Core Architecture & Data Flow** (exact choice **and WHY**, plus ML/LLM data-parity/label/skew framing, RecSys two-tower→ranker, LLM continuous batching/PagedAttention/speculative decoding, RAG boundaries, or INT4/FP8 + Private Cloud Compute) -> **Bottlenecks, Sharding & Failure Modes** (CAP/failover + 3D parallelism DP/FSDP/TP/PP, slice evals, drift guardrails) -> **Real-World Experience Hook** |
| **Behavioral / Leadership** (`.behavioral`) | **ON** *(strictly grounded STAR stories + CV)* | **ON** | **ON** | **Story Uniqueness Guard** (checks `LiveLocalMemory` to NEVER repeat an already-used story) -> `**Lead:**` 1-line headline + outcome -> **Natural Spoken STAR** (60%+ weight on personal `"I"` Action surfacing explicit risk/trade-offs accepted, evidence-driven disagreement with senior peers/XFN, privacy/reliability/safety-first judgment, and production failure/drift recurrence prevention) -> **Likely Probe** |
| **Research & Project Deep Dive** (`.researchDeepDive`) | **ON** *(prioritizes uploaded Research Decks & Project Briefs)* | **ON** | **ON** | `**Lead:**` crisp thesis + verified deck baseline/delta metric -> **Design Defense & Ablations** (confounder isolation: LR sweeps, iso-FLOP/iso-compute parity, contamination, loss-curve diagnostics) -> **Personal `"I"` Contributions vs. Team Scope** -> **Skepticism & Limitations Probes** (with adaptive branches for **Paper / Architecture Critique** at 100x scale and **Open-Ended Experimental & Scaling Design** via Hypothesis/Null, iso-FLOP grids, `10M→1B` scaling extrapolation, and safety second-order effects) |
| **General Technical** (`.general`) | **ON** | **ON** | **ON** | `**Lead:**` crisp 1-line direct answer / formula -> **Core Mechanism & Trade-Offs** (with adaptive **First-Principles Math / ML Theory Quiz** branch: exact closed-form theorem → 2–4 derivation steps → 1-line intuition → breaking point, zero bluffing) -> **Likely Follow-Up** |

Any optional `customPromptAddendum` configured in `InterviewPresetOverrides` is cleanly appended within safety bounds.

---

## 3. Tier-1 Silent Live Observer (`buildLiveObserverSystemInstruction`)

Gemini Live native-audio models require `responseModalities: ["AUDIO"]`, while live interviews contain small talk, backchannels, candidate narration, and multi-sentence constraints. The Observer system prompt enforces eight precision controls:

1. **Ironclad Silence Contract**: Forbids speaking aloud, greeting, narrating, or vocalizing tool calls; `LiveWireCodec` also skips/discards incoming `serverContent.modelTurn` audio at decode time and responds to tools with `scheduling: "SILENT"`.
2. **Active Preset Focus**: Injects `preset.observerFocusHint` (e.g., LeetCode tracks DSA, ML primitives, and progressive Parts 2–4 expansions; System Design tracks QPS/VRAM/KV-cache/TTFT/TPOT/PCC/3D-parallelism probes; Behavioral suppresses screen capture unless explicitly requested; Research Deep Dive tracks baseline/confounder/iso-FLOP/loss-spike/deck probes).
3. **Speaker Discrimination & Turn-Completion Gate**: Separates Interviewer from Candidate and waits for complete constraints/examples before firing immediately upon question completion or pushback.
4. **Negative Trigger Filter (Anti-Spam)**: Suppresses greetings, audio/screen checks, logistics, backchannels, and candidate self-narration.
5. **Duplicate Suppression & Progressive Multi-Part Coding**: Never re-delegates the active question while the candidate is answering unless new constraints, bugs, pushback, a distinct follow-up, or a **Part 2/3/4 progressive coding expansion** arrives (carrying existing candidate state/API in `summary_context`).
6. **High-Signal Handoff Packet (`delegate_to_reasoner`)**: Self-contained `question` (all pronouns resolved) + 1–3 sentence `summary_context` carrying candidate position, interviewer scale/hardware/math constraints, and observed code, tensor shapes, or training/runtime failure symptoms (`NaN` at step N, OOM in backward).
7. **Proactive Ambient Micro-Whispers (`emit_ambient_whisper`)**: Optional 3rd `NON_BLOCKING` Live tool declared when `enableProactiveWhispers == true` (omitted when `false`). Emits ultra-brief silent cues (`headline <= 18 words`, optional `detail <= 14 words`, `category` in `leadHook | edgeCase | complexity | metricRecall | storyCue | followUp`, `ttl_seconds` clamped `5–20s`) — gated on `usesGlobalMemory` so `.leetcode` limits whisper examples and rules strictly to algorithmic edge cases, tensor-shape/numerical-stability invariants, and Big-O complexity cues while memory-enabled presets also surface roofline bounds, verified metric/confounder/privacy recalls, or fresh STAR story cues. Respects a strict `>= 12s` anti-spam cooldown and never fires on small talk or active delegations; `GeminiLiveWebSocketClient` automatically acknowledges every `emit_ambient_whisper` call with `scheduling: "SILENT"` (`"whisper_displayed"`) so Gemini Live never stalls waiting for a tool response.
8. **Vision Policy Matrix & Few-Shot Calibration**: Adapts `inspect_screen` and `needs_screen_snapshot` strictly across `.dynamicOnDemand`, `.windowSwitchDiffGated`, `.continuous1FPSDiffGated`, and `.off`, including a 4th ML training/scaling debug calibration example. When vision is `.off`, `inspect_screen` is omitted from the allowed-tools list, stripped from any focus hint, and prohibited across every calibration example (`needs_screen_snapshot: false`).

---

## 4. Tier-2 Selectable Reasoner & Ambient Whisper Extraction (`buildSystemInstruction`, `extractLeadWhisper`)

Every Tier-2 prompt is engineered for immediate verbal delivery and zero cognitive friction on a compact HUD:

- **First-150ms Opening Hook & `extractLeadWhisper`**: Line 1 MUST start with `**Lead:** ` followed by a standalone, speakable 1-sentence thesis. During Whisper-First streaming, `PromptBuilder.extractLeadWhisper(from:mode:preset:)` (also delegated directly by the `PromptBuilderProtocol` default extension for zero drift) extracts a clean `AmbientWhisper` (`headline <= 140 chars` + optional first supporting bullet `detail <= 120 chars`, `isFromTier2Stream: true`) only once paired inline markdown markers (`**`, `__`, `` ` `` — deliberately preserving math `*` and C++ pointer `*` without stalling streaming) are balanced and a full sentence or `>= 20` characters / newline arrives. Word-bounded category classification handles both classic SWE and frontier ML cues without substring or priority-inversion false positives: `.edgeCase` (`nan`, `underflow`, `oom`, `silent broadcast`/`broadcast bug`/`broadcast mismatch`, `all-masked`/`mask leak`/`masking bug`/`causal masking bug`/`padding mask bug`, `leakage`, `drift`, `reward hacking`, classic boundary/bug terms, and guarded `null` excluding `null hypothesis`/`null space`), asymptotic `.complexity` (Big-O `O(...)`, `big-o`, `complexity`, `quadratic`), `.metricRecall` under System Design / Research Deep Dive (evaluated *before* roofline cues so concrete numbers always win: `ttft`, `tpot`, `perplexity`, `ndcg`, `auc`, `confounder`/`confounders`, `scaling law`/`scaling laws`, `iso-flop`, `iso-compute`, plus digit-anchored `ms`, `x`, `%`, `MB`, `GB`, `TB`, `TFLOPs`, `tok/s`), roofline `.complexity` (`compute bound`, `memory bound`, `hbm bandwidth`, `hbm`, `flops`), `.storyCue`, and `.leadHook`. `PromptBuilder.containsCodeFence(_:)` detects `` ``` `` / `~~~` fences with zero allocations to trigger automatic Whisper-to-Expanded escalation on code responses.
- **Anti-AI-Cliché & 0.5-Second Glanceability**: Bans filler ("Sure!", "Great question!", "Let's dive in", "It is important to note", "In conclusion") and mandates **2–4 word bold anchor phrases** (`<= 18` words/bullet outside code blocks/spoken scripts).
- **First-Principles Rigor & Anti-Handwaving**: Requires concrete math, invariants, tensor shapes, or hardware bottlenecks (FLOPs/compute vs. HBM bandwidth vs. NVLink/interconnect), bans generic shortcuts ("just use RAG", "pull historical logs", "run an A/B test", "add more GPUs"), and forbids bluffing unverified closed-form constants or metrics.
- **Conversation Continuity**: Reads `[You]` vs `[Interviewer]` transcript turns, Observer context, and `LiveLocalMemory` so answers build on what the candidate already stated rather than contradicting them.
- **Anti-Fabrication Grounding (When `usesGlobalMemory == true`)**: Grounds behavioral/research/project claims strictly in `GlobalMemory` cards, uploaded context documents, and CV — using explicit `[your project]` / `[your metric]` placeholders only when unmatched. When `usesGlobalMemory == false` (LeetCode), CV/resume/Global Memory is omitted entirely from both `MemoryBudgeter` and `PromptBuilder`.
- **Model-Tier Calibration (`ModelTier`)**:
  - `.deepReasoning` (`gemini-4-neon`, `gemini-4-carbon`): Keeps scratchpad derivation and dry runs inside internal thinking tokens so visible HUD output stays clean and concise.
  - `.fast` / `.balanced` (`gemini-4-hydrogen`): Balances immediate `**Lead:**` streaming with full engineering precision.
  - `.ultraFast`: Bounds visible prose tightly (~120–200 words outside code blocks) for maximum signal density.

---

## 5. Multi-Image Staging, Stateful Follow-Ups & Debug-Diff Rubrics

- **Multi-Screenshot Chronological Synthesis (`buildRequest(..., screenJPEGs:)`)**: Attaches 2–5 staged JPEGs in chronological order and instructs Gemini to synthesize multi-part specs, helper definitions, and latest test output together.
- **Stateful 3-Turn Follow-Up Refinement (`buildFollowUpRequest`)**: Sends `[user (original question), model (previous answer), user (refinement + fresh context)]`. Under `.leetcode`, adds specialized instructions for exact before/after Big-O deltas, DSA + frontier ML/systems twists (streaming / `O(1)` space / concurrency / huge `k` / online tiled softmax / KV-cache incremental decoding / batch vectorization / `bf16` stability), boundary/shape checks, and one complete elision-free fenced code block for exact line-by-line HUD diffing.
- **Iterative Debug & Fix Rubric (`buildDebugRefinementRequest`)**: Enforces 5-layer **ML & Systems Diagnostic Triage** (shape/broadcasting, mask/RoPE/KV-cache off-by-one, precision/`NaN`, GPU OOM/sync/in-place autograd, data/label corruption) plus `**Lead:**` root cause -> **What Changed** -> complete elision-free **Fixed Code** fenced block (for [CodeDiffEngine.swift](../Sources/InterviewMateCore/Prompting/CodeDiffEngine.swift)) -> **Complexity & Verification**.

---

## 6. Verification & Regression Tests

All prompt contracts — silence guardrails, proactive `emit_ambient_whisper` wire & anti-spam rules, streaming `extractLeadWhisper` & `containsCodeFence` detection, frontier ML/AI preset & debug rubrics, ML/math question triggers, word-bounded ML whisper categorization, LeetCode zero-Global-Memory purity, untrusted XML delimiter escaping, `ModelTier` calibration, multi-image synthesis, stateful `[user, model, user]` follow-ups, and `CodeDiffEngine` diffing — are unit-tested in [FrontierMLPreambleTests.swift](../Tests/InterviewMateCoreTests/FrontierMLPreambleTests.swift), [AmbientCoreTests.swift](../Tests/InterviewMateCoreTests/AmbientCoreTests.swift), [PromptAndStorageTests.swift](../Tests/InterviewMateCoreTests/PromptAndStorageTests.swift), [CoreAuditRegressionTests.swift](../Tests/InterviewMateCoreTests/CoreAuditRegressionTests.swift), and [CodeDiffEngineTests.swift](../Tests/InterviewMateCoreTests/CodeDiffEngineTests.swift).
