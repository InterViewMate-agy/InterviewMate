import Foundation
import XCTest
@testable import InterviewMateCore

final class FrontierMLPreambleTests: XCTestCase {

    // MARK: - 1. Core First-Principles Rigor, Anti-Handwaving & Global-Memory Gating (L1)

    func testCoreTier2PreambleIncludesFirstPrinciplesRigorAndGatesMetricPlaceholderOnMemory() {
        let builder = PromptBuilder()
        let generalSystem = builder.buildSystemInstruction(context: InterviewContext())

        XCTAssertTrue(generalSystem.contains("FIRST-PRINCIPLES RIGOR & ANTI-HANDWAVING"))
        XCTAssertTrue(generalSystem.contains("HBM memory bandwidth"))
        XCTAssertTrue(generalSystem.contains("NVLink/interconnect"))
        XCTAssertTrue(generalSystem.contains("just use RAG"))
        XCTAssertTrue(generalSystem.contains("pull historical logs"))
        XCTAssertTrue(generalSystem.contains("NEVER bluff"))
        XCTAssertTrue(generalSystem.contains("[your metric]"))

        // L1: LeetCode preset (usesGlobalMemory == false) must have zero `[your metric]` placeholder tension
        let lcSystem = builder.buildSystemInstruction(
            context: InterviewContext(),
            modelTier: .deepReasoning,
            memoryContext: nil,
            preset: InterviewPresetProfile.builtIn(for: .leetcode)
        )
        XCTAssertTrue(lcSystem.contains("FIRST-PRINCIPLES RIGOR & ANTI-HANDWAVING"))
        XCTAssertTrue(lcSystem.contains("NEVER bluff unverified closed-form constants, asymptotic bounds, or numeric invariants"))
        XCTAssertFalse(lcSystem.contains("[your metric]"))
    }

    // MARK: - 2. All 5 Preset Rubrics & Mode Rubrics (Frontier ML/AI Coverage)

    func testLeetCodePresetCoversMLPrimitivesFromScratchProgressiveMultiPartAndZeroGlobalMemory() {
        let builder = PromptBuilder()
        let lcPreset = InterviewPresetProfile.builtIn(for: .leetcode)
        let richContext = InterviewContext(
            roleTitle: "Research Engineer",
            companyName: "Anthropic",
            resumeSummary: "SECRET_RESUME_LINE_FOR_LEETCODE_CHECK",
            jobDescription: "SECRET_JD_LINE_FOR_LEETCODE_CHECK"
        )
        let system = builder.buildSystemInstruction(
            context: richContext,
            modelTier: .deepReasoning,
            memoryContext: nil,
            preset: lcPreset
        )

        // Preserves classic DSA anchors
        XCTAssertTrue(system.contains("Brute → Optimal Intuition"))
        XCTAssertTrue(system.contains("Dry-Run & Likely Follow-Ups"))
        // Adds ML Primitives From-Scratch & Progressive Multi-Part Systems Coding
        XCTAssertTrue(system.contains("ML Primitives From-Scratch"))
        XCTAssertTrue(system.contains("FlashAttention"))
        XCTAssertTrue(system.contains("RoPE"))
        XCTAssertTrue(system.contains("float32"))
        XCTAssertTrue(system.contains("1/√d_k"))
        XCTAssertTrue(system.contains("torch.autograd.Function"))
        XCTAssertTrue(system.contains("Progressive Multi-Part Systems Coding"))
        XCTAssertTrue(system.contains("Parts 2–4"))
        // Zero Global Memory purity preserved
        XCTAssertFalse(system.contains("SECRET_RESUME_LINE_FOR_LEETCODE_CHECK"))
        XCTAssertFalse(system.contains("SECRET_JD_LINE_FOR_LEETCODE_CHECK"))

        // Follow-up request under LeetCode includes frontier ML/systems twists
        let previous = SuggestedAnswer(
            question: "Implement scaled dot-product attention from scratch",
            answerText: "**Lead:** Compute QK^T / sqrt(d_k) with max-subtracted softmax.",
            modelID: "gemini-4-neon",
            mode: .coding
        )
        let followUp = builder.buildFollowUpRequest(
            backend: .geminiDeveloper,
            previousAnswer: previous,
            followUpPrompt: "Extend to incremental KV-cache decoding in bf16.",
            transcript: [],
            context: richContext,
            model: GeminiModel.find(id: "gemini-4-neon"),
            thinkingLevel: .medium,
            includeThoughts: false,
            temperature: 0.2,
            screenJPEGs: [],
            clipboard: nil,
            activeWindow: nil,
            memoryContext: nil,
            preset: lcPreset
        )
        let followUpPrompt = followUp.messages.last?.text ?? ""
        XCTAssertTrue(followUpPrompt.contains("LeetCode Follow-Up Specialization"))
        XCTAssertTrue(followUpPrompt.contains("online/tiled softmax"))
        XCTAssertTrue(followUpPrompt.contains("KV-cache incremental decoding"))
        XCTAssertTrue(followUpPrompt.contains("bf16/fp16 stability"))
    }

    func testSystemDesignPresetCoversVRAMKVCacheParallelismOnDevicePCCAndEvals() {
        let builder = PromptBuilder()
        let sysPreset = InterviewPresetProfile.builtIn(for: .systemDesign)
        let system = builder.buildSystemInstruction(
            context: InterviewContext(roleTitle: "Staff ML Engineer", companyName: "Meta"),
            modelTier: .deepReasoning,
            memoryContext: nil,
            preset: sysPreset
        )

        // Preserves classic distributed system anchors
        XCTAssertTrue(system.contains("Scope & Back-of-the-Envelope Numbers"))
        XCTAssertTrue(system.contains("Core Architecture & Data Flow"))
        XCTAssertTrue(system.contains("**and WHY**"))
        XCTAssertTrue(system.contains("Bottlenecks, Sharding & Failure Modes"))
        // Frontier ML / LLM / On-Device System Design coverage
        XCTAssertTrue(system.contains("AdamW ~16B/param"))
        XCTAssertTrue(system.contains("2·L·H_kv·d·B·S·bytes"))
        XCTAssertTrue(system.contains("TTFT"))
        XCTAssertTrue(system.contains("TPOT"))
        XCTAssertTrue(system.contains("offline-online feature skew"))
        XCTAssertTrue(system.contains("Two-Tower"))
        XCTAssertTrue(system.contains("PagedAttention"))
        XCTAssertTrue(system.contains("speculative decoding"))
        XCTAssertTrue(system.contains("Private Cloud Compute (PCC)"))
        XCTAssertTrue(system.contains("SmoothQuant"))
        XCTAssertTrue(system.contains("3D parallelism"))
        XCTAssertTrue(system.contains("1F1B"))
        XCTAssertTrue(system.contains("slice-based offline evals"))
    }

    func testResearchDeepDivePresetCoversConfoundersPaperCritiqueAndIsoFLOPScalingDesign() {
        let builder = PromptBuilder()
        let resPreset = InterviewPresetProfile.builtIn(for: .researchDeepDive)
        let system = builder.buildSystemInstruction(
            context: InterviewContext(roleTitle: "Research Scientist", companyName: "Google DeepMind"),
            modelTier: .deepReasoning,
            memoryContext: nil,
            preset: resPreset
        )

        XCTAssertTrue(system.contains("Design Defense & Ablations"))
        XCTAssertTrue(system.contains("iso-compute/iso-FLOP"))
        XCTAssertTrue(system.contains("benchmark contamination"))
        XCTAssertTrue(system.contains("Paper / Architecture Critique"))
        XCTAssertTrue(system.contains("MoE routing collapse"))
        XCTAssertTrue(system.contains("SSM associative recall"))
        XCTAssertTrue(system.contains("DPO off-policy drift"))
        XCTAssertTrue(system.contains("reward hacking"))
        XCTAssertTrue(system.contains("Open-Ended Experimental & Scaling Design"))
        XCTAssertTrue(system.contains("Null Hypothesis"))
        XCTAssertTrue(system.contains("10M→1B"))
        XCTAssertTrue(system.contains("safety/alignment"))
    }

    func testBehavioralAndGeneralPresetsAndDebugTriageRubric() {
        let builder = PromptBuilder()

        // Behavioral sharpening
        let behSystem = builder.buildSystemInstruction(
            context: InterviewContext(roleTitle: "Senior MLE", companyName: "Apple"),
            modelTier: .balanced,
            memoryContext: nil,
            preset: InterviewPresetProfile.builtIn(for: .behavioral)
        )
        XCTAssertTrue(behSystem.contains("Story Uniqueness Guard"))
        XCTAssertTrue(behSystem.contains("risk & trade-off accepted"))
        XCTAssertTrue(behSystem.contains("evidence-driven disagreement"))
        XCTAssertTrue(behSystem.contains("privacy/reliability/safety-first"))
        XCTAssertTrue(behSystem.contains("recurrence-prevention"))

        // General Technical first-principles math / ML theory branch
        let genSystem = builder.buildSystemInstruction(
            context: InterviewContext(),
            modelTier: .balanced,
            memoryContext: nil,
            preset: InterviewPresetProfile.builtIn(for: .general)
        )
        XCTAssertTrue(genSystem.contains("Core Mechanism & Trade-Offs"))
        XCTAssertTrue(genSystem.contains("First-Principles Math / ML Theory Quiz"))
        XCTAssertTrue(genSystem.contains("SVD/QR/Cholesky/PSD"))
        XCTAssertTrue(genSystem.contains("AdamW decoupled weight decay"))
        XCTAssertTrue(genSystem.contains("PPO/DPO/GRPO"))
        XCTAssertTrue(genSystem.contains("breaking point"))

        // Debug & Fix 5-layer ML & Systems Diagnostic Triage
        let prev = SuggestedAnswer(
            question: "Fix training NaN in attention.py",
            answerText: "**Lead:** Subtract max before softmax.",
            modelID: "gemini-4-neon",
            mode: .coding
        )
        let debugReq = builder.buildDebugRefinementRequest(
            backend: .geminiDeveloper,
            previousAnswer: prev,
            followUpNote: "Loss hits NaN at step 400 in fp16.",
            currentScreenJPEGs: [Data([0xFF, 0xD8, 0xFF])],
            transcript: [],
            context: InterviewContext(interviewMode: .coding),
            model: GeminiModel.find(id: "gemini-4-neon"),
            thinkingLevel: .medium,
            includeThoughts: false,
            temperature: 0.2,
            clipboard: nil,
            activeWindow: nil,
            memoryContext: nil,
            preset: InterviewPresetProfile.builtIn(for: .leetcode)
        )
        let debugPrompt = debugReq.messages.last?.text ?? ""
        XCTAssertTrue(debugPrompt.contains("ML & Systems Diagnostic Triage"))
        XCTAssertTrue(debugPrompt.contains("silent broadcasting"))
        XCTAssertTrue(debugPrompt.contains("causal/left-padding mask"))
        XCTAssertTrue(debugPrompt.contains("fp16"))
        XCTAssertTrue(debugPrompt.contains("in-place autograd corruption"))
        XCTAssertTrue(debugPrompt.contains("data/tokenizer/label corruption"))
        XCTAssertTrue(debugPrompt.contains("CodeDiffEngine"))
    }

    // MARK: - 3. Tier-1 Observer: Progressive Multi-Part, H4 Vision-Off Consistency & L1 LeetCode Purity

    func testObserverPromptEnforcesVisionOffToolConsistencyProgressiveMultiPartAndLeetCodePurity() {
        let builder = PromptBuilder()
        let lcPreset = InterviewPresetProfile.builtIn(for: .leetcode)
        let resPreset = InterviewPresetProfile.builtIn(for: .researchDeepDive)
        let ctx = InterviewContext(
            roleTitle: "Research Engineer",
            companyName: "OpenAI",
            resumeSummary: "SECRET_OBSERVER_CV_TOKEN"
        )

        // Dynamic vision ON -> includes progressive multi-part coding + ML debug calibration example #4
        let observerOn = builder.buildLiveObserverSystemInstruction(
            context: ctx,
            visionTriggerMode: .dynamicOnDemand,
            memoryContext: nil,
            preset: lcPreset
        )
        XCTAssertTrue(observerOn.contains("Progressive multi-part coding (Part 2/3/4)"))
        XCTAssertTrue(observerOn.contains("tensor shapes"))
        XCTAssertTrue(observerOn.contains("NaN"))
        XCTAssertTrue(observerOn.contains("4. ML code/loss-curve debug cue"))
        XCTAssertTrue(observerOn.contains("attention.py"))
        XCTAssertTrue(observerOn.contains("NEVER cite CV, resume, past projects, or Global Memory"))
        XCTAssertFalse(observerOn.contains("SECRET_OBSERVER_CV_TOKEN"))
        // L1: LeetCode observer whisper examples must omit STAR story / metric recall cues
        XCTAssertFalse(observerOn.contains("STAR story cue"))
        XCTAssertFalse(observerOn.contains("metric/confounder/privacy"))

        // Research Deep Dive observer DOES include metric/confounder/privacy & STAR story whisper cues
        let resObserver = builder.buildLiveObserverSystemInstruction(
            context: ctx,
            visionTriggerMode: .dynamicOnDemand,
            memoryContext: nil,
            preset: resPreset
        )
        XCTAssertTrue(resObserver.contains("metric/confounder/privacy"))
        XCTAssertTrue(resObserver.contains("STAR story cue"))

        // H4: Across ALL built-in presets with Vision OFF, ZERO conflicting inspect_screen commands or needs_screen_snapshot: true!
        for kind in InterviewPresetKind.allCases {
            let preset = InterviewPresetProfile.builtIn(for: kind)
            let observerOff = builder.buildLiveObserverSystemInstruction(
                context: ctx,
                visionTriggerMode: .off,
                memoryContext: nil,
                preset: preset
            )
            XCTAssertTrue(observerOff.contains("4. ML training/scaling debug probe while Vision is OFF"))
            XCTAssertTrue(observerOff.contains("NEVER call `inspect_screen`"))
            XCTAssertFalse(observerOff.contains("needs_screen_snapshot: true"), "Preset \(kind) leaked needs_screen_snapshot: true")
            XCTAssertFalse(observerOff.contains("Request inspect_screen"), "Preset \(kind) leaked Request inspect_screen")
            XCTAssertFalse(observerOff.contains("Call inspect_screen"), "Preset \(kind) leaked Call inspect_screen")
            XCTAssertFalse(observerOff.contains("(`inspect_screen`,"), "Preset \(kind) listed inspect_screen in allowed tools when OFF")
        }

        // H4 defense-in-depth: even a custom preset with an explicit `Call inspect_screen` sentence is sanitized when Vision is OFF
        let customPresetWithInspect = InterviewPresetProfile(
            kind: .general,
            displayName: "Custom",
            shortName: "Custom",
            tagline: "Custom",
            interviewMode: .general,
            answerStyle: .conciseBullets,
            usesGlobalMemory: true,
            usesPrepBrief: true,
            usesLiveLocalMemory: true,
            defaultPrimaryModelID: "gemini-4-hydrogen",
            defaultFallbackChain: ["gemini-4-neon"],
            defaultThinkingLevel: .low,
            quickChips: [],
            observerFocusHint: "Track ML math questions. Call inspect_screen whenever a diagram appears."
        )
        let customOff = builder.buildLiveObserverSystemInstruction(
            context: ctx,
            visionTriggerMode: .off,
            memoryContext: nil,
            preset: customPresetWithInspect
        )
        XCTAssertTrue(customOff.contains("Track ML math questions."))
        XCTAssertFalse(customOff.contains("Call inspect_screen"))
    }

    // MARK: - 4. H1: Isolated ML & Math Question Detection Lead-Ins + Non-Hijacking Regressions

    func testDetectLatestQuestionCatchesIsolatedMLAndMathImperativesAndBlocksInflectedOrBackchannelHijacks() {
        let builder = PromptBuilder()

        // Each prompt exercises ONE specific lead-in cleanly (no overlapping verbs)
        let prompts: [String] = [
            "Derive the gradient of cross-entropy with softmax logits.",
            "Prove that the Hessian of logistic loss is positive semidefinite.",
            "Calculate the KV-cache memory in GB for Llama-70B at 32k context.",
            "Estimate the MFU on an 8xH100 node running bf16 prefill.",
            "Walk us through a plan isolating router load balance from capacity.",
            "Diagnose why our 7B run hits divergence every 500 steps.",
            "Why does AdamW decouple weight decay from adaptive scaling.",
            "What happens if we mask attention logits before scaling by root d_k.",
            "What happens when sequence length doubles under FlashAttention.",
            "How many HBM reads does naive attention perform per layer.",
        ]

        for prompt in prompts {
            let transcript = [
                TranscriptSegment(speaker: .interviewer, text: "Let's move to the next topic.", isFinal: true),
                TranscriptSegment(speaker: .interviewer, text: prompt, isFinal: true),
                TranscriptSegment(speaker: .interviewer, text: "Take your time.", isFinal: true),
            ]
            XCTAssertEqual(
                builder.detectLatestQuestion(from: transcript),
                prompt,
                "Expected detectLatestQuestion to select ML/math prompt: '\(prompt)'"
            )
        }

        // H1 Regressions: inflected words & declarative backchannels MUST NOT hijack an earlier real prompt!
        let realQuestion = "Design a distributed rate limiter."
        let nonHijackingTrailingRemarks: [String] = [
            "That is a proven pattern in production.",
            "Those derived features are already cached.",
            "Your rough estimates look completely reasonable.",
            "We calculated those numbers yesterday.",
            "The team diagnosed that issue last week.",
            "Thanks for the walk through.",
            "That ablation sounds solid to me.",
            "Loss spikes happen occasionally in training.",
        ]

        for trailing in nonHijackingTrailingRemarks {
            let transcript = [
                TranscriptSegment(speaker: .interviewer, text: realQuestion, isFinal: true),
                TranscriptSegment(speaker: .interviewer, text: trailing, isFinal: true),
            ]
            XCTAssertEqual(
                builder.detectLatestQuestion(from: transcript),
                realQuestion,
                "Trailing remark '\(trailing)' must NOT hijack earlier prompt '\(realQuestion)'"
            )
        }
    }

    // MARK: - 5. H2 + H3 + M1 + M2: Whisper Classification Precision & False-Positive Regressions

    func testMLWhisperClassificationRespectsMetricPriorityNarrowedEdgeCasesAndPunctuationBoundaries() {
        let builder = PromptBuilder()
        let lcPreset = InterviewPresetProfile.builtIn(for: .leetcode)
        let sysPreset = InterviewPresetProfile.builtIn(for: .systemDesign)
        let resPreset = InterviewPresetProfile.builtIn(for: .researchDeepDive)
        let genPreset = InterviewPresetProfile.builtIn(for: .general)

        // 5A. Narrowed ML edge-case cues still classify as `.edgeCase`
        let edgeLeads = [
            "**Lead:** Subtract max logits before exp to avoid fp16 NaN and underflow.\n",
            "**Lead:** Avoid silent broadcasting when reshaping query tensors.\n",
            "**Lead:** Guard broadcast mismatch before computing attention logits.\n",
            "**Lead:** Handle all-masked rows cleanly to prevent softmax NaN.\n",
            "**Lead:** Fix the causal masking bug and padding mask bug in decoding.\n",
            "**Lead:** Guard null pointer dereference before traversing child nodes.\n",
            "**Lead:** Prevent label leakage across time-series folds.\n",
            "**Lead:** Checkpoint activations to stop backward OOM on long sequences.\n",
            "**Lead:** Add KL penalty to block off-policy drift and reward hacking.\n",
        ]
        for lead in edgeLeads {
            let w = builder.extractLeadWhisper(from: lead, mode: .coding, preset: lcPreset)
            XCTAssertEqual(w?.category, .edgeCase, "Expected .edgeCase for: \(lead)")
        }

        // 5B. H3 Regressions: normal uses of "mask", "broadcast", and "null hypothesis / null space" MUST NOT hijack `.edgeCase`!
        let bitmaskWhisper = builder.extractLeadWhisper(
            from: "**Lead:** Bitmask DP using a bit mask tracks visited states in O(2^n).\n",
            mode: .coding,
            preset: lcPreset
        )
        XCTAssertEqual(bitmaskWhisper?.category, .complexity)

        let causalMaskNormal = builder.extractLeadWhisper(
            from: "**Lead:** Apply causal attention mask cleanly during decoder forward pass.\n",
            mode: .general,
            preset: genPreset
        )
        XCTAssertEqual(causalMaskNormal?.category, .leadHook)

        let pubSubBroadcast = builder.extractLeadWhisper(
            from: "**Lead:** Use Redis Pub/Sub broadcast to fan out updates across shards.\n",
            mode: .systemDesign,
            preset: sysPreset
        )
        XCTAssertEqual(pubSubBroadcast?.category, .leadHook)

        let sparkBroadcastJoin = builder.extractLeadWhisper(
            from: "**Lead:** Spark broadcast joins keep small dimension tables in executor memory.\n",
            mode: .systemDesign,
            preset: sysPreset
        )
        XCTAssertEqual(sparkBroadcastJoin?.category, .leadHook)

        let nullHypothesisResearch = builder.extractLeadWhisper(
            from: "**Lead:** State the Null Hypothesis and isolate confounders before running ablations.\n",
            mode: .general,
            preset: resPreset
        )
        XCTAssertEqual(nullHypothesisResearch?.category, .metricRecall)

        let nullSpaceLinearAlg = builder.extractLeadWhisper(
            from: "**Lead:** Project vectors onto the null space using SVD.\n",
            mode: .general,
            preset: genPreset
        )
        XCTAssertEqual(nullSpaceLinearAlg?.category, .leadHook)

        // 5C. H2 Regressions: Concrete VRAM / KV-cache / bandwidth / MFU metrics MUST classify as `.metricRecall`, NOT `.complexity`!
        let hardwareMetricLeads: [(String, InterviewPresetProfile)] = [
            ("**Lead:** Training 70B requires 140GB VRAM for bf16 weights.\n", sysPreset),
            ("**Lead:** Keep KV-cache under 16GB at 32k context.\n", sysPreset),
            ("**Lead:** Sustains 400 MB/s bandwidth across the storage bus.\n", sysPreset),
            ("**Lead:** Kernel reaches 52% MFU across the training cluster.\n", resPreset),
            // Individual isolated ML metric words & digit units
            ("**Lead:** Chunked prefill keeps TTFT flat.\n", sysPreset),
            ("**Lead:** Speculative decoding keeps TPOT predictable.\n", sysPreset),
            ("**Lead:** Serving weights fit within 16GB memory.\n", sysPreset),
            ("**Lead:** Distributed checkpoint stream writes 2TB snapshots.\n", sysPreset),
            ("**Lead:** Tensor core kernel sustains 120 TFLOPs steady state.\n", sysPreset),
            ("**Lead:** Decoder sustains 85 tok/s per user.\n", sysPreset),
            ("**Lead:** Evaluation cut perplexity cleanly.\n", resPreset),
            ("**Lead:** Ranker lifted NDCG across tail queries.\n", resPreset),
            ("**Lead:** Classifier improved AUC across evaluation slices.\n", resPreset),
            ("**Lead:** Control confounders across runs.\n", resPreset),
            ("**Lead:** Fit scaling laws on small models before extrapolating.\n", resPreset),
            ("**Lead:** Run an iso-FLOP comparison across candidate architectures.\n", resPreset),
            ("**Lead:** Hold iso-compute constant across all baselines.\n", resPreset),
        ]
        for (lead, preset) in hardwareMetricLeads {
            let w = builder.extractLeadWhisper(from: lead, mode: preset.interviewMode, preset: preset)
            XCTAssertEqual(w?.category, .metricRecall, "Expected .metricRecall for: \(lead)")
        }

        // 5D. True asymptotic / qualitative roofline complexity cues classify as `.complexity`
        let complexityLeads = [
            "**Lead:** Autoregressive decode is HBM bandwidth bound rather than compute bound.\n",
            "**Lead:** Dense self-attention incurs quadratic activation cost as context grows.\n",
            "**Lead:** Prefill saturates tensor core FLOPs while decode stays memory-bound.\n",
        ]
        for lead in complexityLeads {
            let w = builder.extractLeadWhisper(from: lead, mode: .systemDesign, preset: sysPreset)
            XCTAssertEqual(w?.category, .complexity, "Expected .complexity for: \(lead)")
        }

        // 5E. M2 + M1 + Substring Non-False-Positive Guards:
        // - Horizontal / auto-scaling (M2)
        // - Punctuation-separated numbered prose: "Phase 1. MS SQL", "step 2, GB region", "Option 1. X handles", "foo10%" (M1)
        // - Substring words: "finance" (nan), "room"/"bloom" (oom), "rgb" (gb), "faucet" (auc), "unmask" (mask)
        let neutralLeads = [
            "**Lead:** Use horizontal scaling and auto-scaling behind a stateless proxy.\n",
            "**Lead:** Phase 1. MS SQL stores tenant metadata cleanly.\n",
            "**Lead:** In step 2, GB region handles failover routing.\n",
            "**Lead:** Option 1. X handles user authentication cleanly.\n",
            "**Lead:** Marker foo10% stays opaque to router logic.\n",
            "**Lead:** Finance teams prefer deterministic ledger reconciliation in this room.\n",
            "**Lead:** Bloom filters narrow candidate routing over standard RGB streams cleanly.\n",
            "**Lead:** Open the faucet slowly to unmask steady HTTP traffic across regions.\n",
        ]
        for lead in neutralLeads {
            let wSys = builder.extractLeadWhisper(from: lead, mode: .systemDesign, preset: sysPreset)
            XCTAssertEqual(wSys?.category, .leadHook, "False positive under .systemDesign for: \(lead)")
            let wGen = builder.extractLeadWhisper(from: lead, mode: .general, preset: genPreset)
            XCTAssertEqual(wGen?.category, .leadHook, "False positive under .general for: \(lead)")
        }
    }

    // MARK: - 6. M3: Default PromptBuilderProtocol Extension Matches PromptBuilder With Zero Drift

    func testDefaultPromptBuilderProtocolExtensionDelegatesToPromptBuilderWithoutDrift() throws {
        let defaultBuilder = FrontierDefaultExtensionPromptBuilder()
        let concreteBuilder = PromptBuilder()
        let sysPreset = InterviewPresetProfile.builtIn(for: .systemDesign)

        let markdown = "**Lead:** Keep KV-cache under 16GB and sustain 400 MB/s bandwidth.\n- **Verify:** Phase 1. MS SQL holds metadata.\n"
        let defaultWhisper = try XCTUnwrap(defaultBuilder.extractLeadWhisper(from: markdown, mode: .systemDesign, preset: sysPreset))
        let concreteWhisper = try XCTUnwrap(concreteBuilder.extractLeadWhisper(from: markdown, mode: .systemDesign, preset: sysPreset))
        XCTAssertEqual(defaultWhisper.headline, concreteWhisper.headline)
        XCTAssertEqual(defaultWhisper.detail, concreteWhisper.detail)
        XCTAssertEqual(defaultWhisper.category, concreteWhisper.category)
        XCTAssertEqual(defaultWhisper.ttlSeconds, concreteWhisper.ttlSeconds)
        XCTAssertEqual(defaultWhisper.isFromTier2Stream, concreteWhisper.isFromTier2Stream)
        XCTAssertEqual(defaultWhisper.category, .metricRecall)
        XCTAssertTrue(defaultBuilder.containsCodeFence("Summary\r\n```python\npass\n```"))
        XCTAssertFalse(defaultBuilder.containsCodeFence("Inline `O(n)` without block fence"))
    }

    // MARK: - 7. Contracts Preset Hints Upgraded Without Mutating IDs, Chip IDs, or Defaults

    func testContractsPresetObserverHintsUpgradedWhilePreservingIDsChipIDsAndDefaults() {
        let lc = InterviewPresetProfile.builtIn(for: .leetcode)
        XCTAssertEqual(lc.displayName, "LeetCode / DSA")
        XCTAssertEqual(lc.shortName, "LeetCode")
        XCTAssertFalse(lc.usesGlobalMemory)
        XCTAssertEqual(lc.defaultPrimaryModelID, "gemini-4-neon")
        XCTAssertEqual(lc.quickChips.map(\.id), ["leetcode-debug", "leetcode-optimize", "leetcode-edge", "leetcode-trace", "leetcode-followup"])
        XCTAssertTrue(lc.observerFocusHint.contains("algorithmic problem statements"))
        XCTAssertTrue(lc.observerFocusHint.contains("ML primitive implementations"))
        XCTAssertTrue(lc.observerFocusHint.contains("Parts 2-4"))
        XCTAssertFalse(lc.observerFocusHint.contains("inspect_screen"))

        let sys = InterviewPresetProfile.builtIn(for: .systemDesign)
        XCTAssertEqual(sys.displayName, "System Design")
        XCTAssertEqual(sys.defaultPrimaryModelID, "gemini-4-carbon")
        XCTAssertEqual(sys.quickChips.map(\.id), ["sys-scale", "sys-bottleneck", "sys-failure", "sys-schema", "sys-30s"])
        XCTAssertTrue(sys.observerFocusHint.contains("VRAM/KV-cache"))
        XCTAssertTrue(sys.observerFocusHint.contains("3D parallelism"))

        let beh = InterviewPresetProfile.builtIn(for: .behavioral)
        XCTAssertEqual(beh.displayName, "Behavioral / Leadership")
        XCTAssertEqual(beh.defaultPrimaryModelID, "gemini-4-hydrogen")
        XCTAssertEqual(beh.quickChips.map(\.id), ["beh-30s", "beh-metrics", "beh-action", "beh-probe", "beh-short"])
        XCTAssertTrue(beh.observerFocusHint.contains("privacy/safety"))

        let res = InterviewPresetProfile.builtIn(for: .researchDeepDive)
        XCTAssertEqual(res.displayName, "Research & Project Deep Dive")
        XCTAssertEqual(res.defaultPrimaryModelID, "gemini-4-carbon")
        XCTAssertEqual(res.quickChips.map(\.id), ["res-metrics", "res-alts", "res-ablation", "res-limits", "res-pitch"])
        XCTAssertTrue(res.observerFocusHint.contains("iso-FLOP"))
        XCTAssertFalse(res.observerFocusHint.contains("inspect_screen"))

        let gen = InterviewPresetProfile.builtIn(for: .general)
        XCTAssertEqual(gen.displayName, "General Technical")
        XCTAssertEqual(gen.defaultPrimaryModelID, "gemini-4-hydrogen")
        XCTAssertEqual(gen.quickChips.map(\.id), ["gen-debug", "gen-deeper", "gen-edge", "gen-short", "gen-30s"])
        XCTAssertTrue(gen.observerFocusHint.contains("first-principles math/ML theory"))
    }
}

private struct FrontierDefaultExtensionPromptBuilder: PromptBuilderProtocol {
    func buildSystemInstruction(context: InterviewContext) -> String { "" }
    func buildLiveObserverSystemInstruction(context: InterviewContext, visionTriggerMode: VisionTriggerMode) -> String { "" }
    func buildRequest(
        backend: APIBackend,
        question: String?,
        transcript: [TranscriptSegment],
        context: InterviewContext,
        model: GeminiModel,
        thinkingLevel: ThinkingLevel,
        includeThoughts: Bool,
        temperature: Double,
        screenJPEG: Data?,
        audioWAV: Data?,
        clipboard: ClipboardContext?,
        activeWindow: ActiveWindowContext?
    ) -> GeminiRequest {
        GeminiRequest(backend: backend, modelID: model.id, messages: [])
    }
    func buildDelegatedReasonerRequest(
        backend: APIBackend,
        delegated: DelegatedQuestion,
        transcript: [TranscriptSegment],
        context: InterviewContext,
        model: GeminiModel,
        thinkingLevel: ThinkingLevel,
        includeThoughts: Bool,
        temperature: Double,
        screenJPEG: Data?,
        clipboard: ClipboardContext?,
        activeWindow: ActiveWindowContext?
    ) -> GeminiRequest {
        GeminiRequest(backend: backend, modelID: model.id, messages: [])
    }
    func detectLatestQuestion(from transcript: [TranscriptSegment]) -> String? { nil }
}
