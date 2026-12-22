import Foundation
import XCTest
@testable import InterviewMateCore

final class QuantPresetTests: XCTestCase {

    // MARK: - 1. Quant Preset Profile & Contracts

    func testQuantPresetProfileDefaultsQuickChipsAndGemini4Compliance() {
        XCTAssertEqual(InterviewPresetKind.allCases.count, 6)
        XCTAssertTrue(InterviewPresetKind.allCases.contains(.quant))

        let quant = InterviewPresetProfile.builtIn(for: .quant)
        XCTAssertEqual(quant.kind, .quant)
        XCTAssertEqual(quant.displayName, "Quant / Trading")
        XCTAssertEqual(quant.shortName, "Quant")
        XCTAssertEqual(quant.interviewMode, .general)
        XCTAssertEqual(quant.answerStyle, .deepTechnical)
        XCTAssertFalse(quant.usesGlobalMemory)
        XCTAssertTrue(quant.usesPrepBrief)
        XCTAssertTrue(quant.usesLiveLocalMemory)
        XCTAssertEqual(quant.defaultPrimaryModelID, "gemini-4-carbon")
        XCTAssertEqual(quant.defaultFallbackChain, ["gemini-4-neon", "gemini-4-hydrogen"])
        XCTAssertEqual(quant.defaultThinkingLevel, .high)
        XCTAssertTrue(GeminiModel.isSupportedGemini4OrNewer(quant.defaultPrimaryModelID))

        XCTAssertEqual(quant.quickChips.count, 5)
        XCTAssertEqual(Set(quant.quickChips.map(\.id)).count, 5)
        XCTAssertEqual(
            quant.quickChips.map(\.label),
            ["Check Math", "Fast Intuition", "Market Making", "Edge & Risk", "Code / Sim"]
        )
        XCTAssertTrue(quant.observerFocusHint.contains("probability/expected-value"))
        XCTAssertTrue(quant.observerFocusHint.contains("market-making"))
        XCTAssertFalse(quant.observerFocusHint.contains("inspect_screen"))
    }

    // MARK: - 2. Quant Memory Policy: Zero Global/CV Clutter, Preserves Prep Brief + Live Local

    func testQuantPresetStripsGlobalMemoryAndCVWhilePreservingPrepBriefAndLiveMemory() {
        let budgeter = MemoryBudgeter()
        let builder = PromptBuilder()
        let quant = InterviewPresetProfile.builtIn(for: .quant)

        let global = GlobalMemory(
            cvText: "QUANT_HIDDEN_CV_MARKER",
            coreTechStack: ["C++", "Python"],
            targetLevel: "Senior Quant",
            projects: [
                ProjectMemoryCard(
                    name: "QUANT_HIDDEN_GLOBAL_PROJECT",
                    summary: "Hidden biography project",
                    metrics: ["99.9%"]
                ),
            ],
            stories: [
                StoryMemoryCard(title: "QUANT_HIDDEN_STAR_STORY", action: "Led migration"),
            ],
            technicalNotes: [
                TechnicalNoteCard(topic: "QUANT_HIDDEN_TECH_NOTE", keyPoints: ["Hidden technical note"]),
            ],
            permanentFacts: ["QUANT_HIDDEN_FACT"],
            documents: [
                ContextDocumentRecord(
                    kind: .researchDeck,
                    title: "QUANT_HIDDEN_DECK_TITLE",
                    filename: "deck.pdf",
                    contentHash: "abc123",
                    extractedText: "QUANT_HIDDEN_DECK_BODY"
                ),
            ]
        )
        let session = InterviewSessionMemory(
            companyName: "Jane Street",
            roleTitle: "Quant Trader",
            roundMode: .general,
            status: .live,
            prepTopics: ["Martingales", "Market Making"],
            prepBrief: PrepBrief(
                topicCheatsheets: [
                    TopicCheatsheet(
                        topic: "QUANT_PREP_STOPPING_TIMES",
                        keyAngles: ["First-step conditioning & Optional Stopping Theorem"]
                    ),
                ],
                customPrepNotes: "QUANT_PREP_NOTE_KELLY"
            ),
            liveMemory: LiveLocalMemory(
                candidateCommitments: ["QUANT_LIVE_COMMITMENT_MARKOV"],
                interviewerConstraints: ["QUANT_LIVE_CONSTRAINT_BIASED_COIN"]
            )
        )

        let memContext = budgeter.buildPromptContext(
            global: global,
            session: session,
            mode: .general,
            activeQuery: "Expected flips for HTH with biased coin p",
            preset: quant
        )

        for forbidden in [
            "QUANT_HIDDEN_CV_MARKER",
            "QUANT_HIDDEN_GLOBAL_PROJECT",
            "QUANT_HIDDEN_STAR_STORY",
            "QUANT_HIDDEN_TECH_NOTE",
            "QUANT_HIDDEN_DECK_TITLE",
            "QUANT_HIDDEN_DECK_BODY",
            "QUANT_HIDDEN_FACT",
            "Senior Quant",
        ] {
            XCTAssertFalse(memContext.reasonerBlock.contains(forbidden), "Quant reasonerBlock leaked \(forbidden)")
            XCTAssertFalse(memContext.observerDigest.contains(forbidden), "Quant observerDigest leaked \(forbidden)")
        }

        XCTAssertTrue(memContext.reasonerBlock.contains("QUANT_PREP_STOPPING_TIMES"))
        XCTAssertTrue(memContext.reasonerBlock.contains("QUANT_PREP_NOTE_KELLY"))
        XCTAssertTrue(memContext.reasonerBlock.contains("QUANT_LIVE_COMMITMENT_MARKOV"))
        XCTAssertTrue(memContext.reasonerBlock.contains("QUANT_LIVE_CONSTRAINT_BIASED_COIN"))
        XCTAssertTrue(memContext.observerDigest.contains("Martingales"))
        XCTAssertTrue(memContext.observerDigest.contains("QUANT_LIVE_COMMITMENT_MARKOV"))

        // Also verify PromptBuilder strips CV/JD even if unfiltered InterviewContext was passed
        let richCtx = InterviewContext(
            roleTitle: "Quant Researcher",
            companyName: "Citadel",
            resumeSummary: "QUANT_CTX_RESUME_MUST_NOT_LEAK",
            jobDescription: "QUANT_CTX_JD_MUST_NOT_LEAK"
        )
        let reasonerSystem = builder.buildSystemInstruction(
            context: richCtx,
            memoryContext: memContext,
            preset: quant
        )
        XCTAssertTrue(reasonerSystem.contains("PURE QUANTITATIVE & MATHEMATICAL FOCUS (GLOBAL MEMORY DISABLED)"))
        XCTAssertTrue(reasonerSystem.contains("### Interview Memory Context (Prep + Live Session)"))
        XCTAssertTrue(reasonerSystem.contains("QUANT_PREP_STOPPING_TIMES"))
        XCTAssertTrue(reasonerSystem.contains("QUANT_LIVE_COMMITMENT_MARKOV"))
        XCTAssertFalse(reasonerSystem.contains("QUANT_CTX_RESUME_MUST_NOT_LEAK"))
        XCTAssertFalse(reasonerSystem.contains("QUANT_CTX_JD_MUST_NOT_LEAK"))

        let observerOff = builder.buildLiveObserverSystemInstruction(
            context: richCtx,
            visionTriggerMode: .off,
            memoryContext: memContext,
            preset: quant
        )
        XCTAssertTrue(observerOff.contains("ACTIVE INTERVIEW PRESET FOCUS (Quant / Trading)"))
        XCTAssertTrue(observerOff.contains("GLOBAL MEMORY DISABLED (Quant / Trading purity)"))
        XCTAssertFalse(observerOff.contains("QUANT_CTX_RESUME_MUST_NOT_LEAK"))
        XCTAssertFalse(observerOff.contains("needs_screen_snapshot: true"))
        XCTAssertFalse(observerOff.contains("(`inspect_screen`,"))

        // Defense-in-depth: even if an unfiltered MemoryPromptContext produced under .general (containing Layer 3
        // Global Memory + CV + Docs) is passed directly to PromptBuilder under .quant, Layer 3 must be stripped
        // while Layer 1 + Layer 2 (Prep + Live) survive.
        let unfilteredMemContext = budgeter.buildPromptContext(
            global: global,
            session: session,
            mode: .general,
            activeQuery: "QUANT_HIDDEN_GLOBAL_PROJECT QUANT_HIDDEN_TECH_NOTE QUANT_HIDDEN_DECK_TITLE",
            preset: .builtIn(for: .general)
        )
        XCTAssertTrue(unfilteredMemContext.reasonerBlock.contains("QUANT_HIDDEN_GLOBAL_PROJECT"))

        let defenseReasoner = builder.buildSystemInstruction(
            context: richCtx,
            memoryContext: unfilteredMemContext,
            preset: quant
        )
        XCTAssertTrue(defenseReasoner.contains("QUANT_LIVE_COMMITMENT_MARKOV"))
        XCTAssertTrue(defenseReasoner.contains("QUANT_PREP_STOPPING_TIMES"))
        XCTAssertFalse(defenseReasoner.contains("QUANT_HIDDEN_GLOBAL_PROJECT"))
        XCTAssertFalse(defenseReasoner.contains("QUANT_HIDDEN_DECK_TITLE"))
        XCTAssertFalse(defenseReasoner.contains("QUANT_HIDDEN_CV_MARKER"))

        let defenseObserver = builder.buildLiveObserverSystemInstruction(
            context: richCtx,
            visionTriggerMode: .off,
            memoryContext: unfilteredMemContext,
            preset: quant
        )
        XCTAssertTrue(defenseObserver.contains("QUANT_LIVE_COMMITMENT_MARKOV"))
        XCTAssertTrue(defenseObserver.contains("Martingales"))
        XCTAssertFalse(defenseObserver.contains("QUANT_HIDDEN_GLOBAL_PROJECT"))
        XCTAssertFalse(defenseObserver.contains("QUANT_HIDDEN_FACT"))
    }

    // MARK: - 3. Quant Rubric, Follow-Up, Question Triggers & Whisper Categorization

    func testQuantRubricFollowUpLeadInsAndWhisperClassification() {
        let builder = PromptBuilder()
        let quant = InterviewPresetProfile.builtIn(for: .quant)

        let system = builder.buildSystemInstruction(
            context: InterviewContext(),
            memoryContext: nil,
            preset: quant
        )
        for anchor in [
            "Setup & First-Principles Derivation",
            "first-step conditioning / absorbing Markov chains",
            "martingales & Optional Stopping",
            "Itô's Lemma / SDEs",
            "Sanity Check (`n=1, 2`, Symmetry & Limits)",
            "Adverse Selection / Winner's Curse",
            "Inventory Skew",
            "Kelly / Fractional-Kelly",
            "Gauss-Markov violations",
            "cointegration",
            "Bonferroni/FDR",
            "cache-line locality & false sharing",
            "Monte Carlo variance reduction",
            "Likely Perturbation",
        ] {
            XCTAssertTrue(system.contains(anchor), "Quant rubric missing '\(anchor)'")
        }

        // Quant follow-up specialization
        let prev = SuggestedAnswer(
            question: "Expected flips to see HTH with a fair coin?",
            answerText: "**Lead:** Expected flips for HTH is 10 via absorbing Markov states.",
            modelID: "gemini-4-carbon",
            mode: .general
        )
        let followUp = builder.buildFollowUpRequest(
            backend: .geminiDeveloper,
            previousAnswer: prev,
            followUpPrompt: "Now suppose the coin has bias p != 1/2",
            transcript: [],
            context: InterviewContext(),
            model: GeminiModel.find(id: "gemini-4-carbon"),
            thinkingLevel: .high,
            includeThoughts: true,
            temperature: 0.2,
            screenJPEGs: [],
            clipboard: nil,
            activeWindow: nil,
            memoryContext: nil,
            preset: quant
        )
        XCTAssertTrue(followUp.messages.last?.text?.contains("Quant Follow-Up Specialization") == true)

        // Quant question lead-ins (no '?' in ASR transcript, followed by non-question turn so Step-2 lead-in wins)
        let mmTranscript = [
            TranscriptSegment(speaker: .interviewer, text: "Make me a market on the sum of two standard six-sided dice", isFinal: true),
            TranscriptSegment(speaker: .interviewer, text: "Take your time.", isFinal: true),
        ]
        XCTAssertEqual(
            builder.detectLatestQuestion(from: mmTranscript),
            "Make me a market on the sum of two standard six-sided dice"
        )
        let evTranscript = [
            TranscriptSegment(speaker: .interviewer, text: "What is the expected number of rolls to see all six faces", isFinal: true),
            TranscriptSegment(speaker: .interviewer, text: "Take your time.", isFinal: true),
        ]
        XCTAssertEqual(
            builder.detectLatestQuestion(from: evTranscript),
            "What is the expected number of rolls to see all six faces"
        )

        // Quant whisper classification: traps -> .edgeCase, pricing/EV/bps/bid-ask -> .metricRecall, SDE drift/neutral -> .leadHook
        let trapWhisper = builder.extractLeadWhisper(
            from: "**Lead:** Widen the quote to protect against adverse selection from informed flow.\n",
            mode: .general,
            preset: quant
        )
        XCTAssertEqual(trapWhisper?.category, .edgeCase)

        let curlyTrapWhisper = builder.extractLeadWhisper(
            from: "**Lead:** Shade your bid downward to account for the winner\u{2019}s curse in first-price auctions.\n",
            mode: .general,
            preset: quant
        )
        XCTAssertEqual(curlyTrapWhisper?.category, .edgeCase)

        let biasWhisper = builder.extractLeadWhisper(
            from: "**Lead:** Guard against multiple testing and look-ahead bias in cross-sectional backtests.\n",
            mode: .general,
            preset: quant
        )
        XCTAssertEqual(biasWhisper?.category, .edgeCase)

        let regimeDriftWhisper = builder.extractLeadWhisper(
            from: "**Lead:** Re-estimate covariance exponentially to defend against regime drift.\n",
            mode: .general,
            preset: quant
        )
        XCTAssertEqual(regimeDriftWhisper?.category, .edgeCase)

        let pricingWhisper = builder.extractLeadWhisper(
            from: "**Lead:** Fair value is 7.0 with a 15 bps spread and half-Kelly sizing.\n",
            mode: .general,
            preset: quant
        )
        XCTAssertEqual(pricingWhisper?.category, .metricRecall)

        let bidAskWhisper = builder.extractLeadWhisper(
            from: "**Lead:** Compute the bid-ask midpoint weighted by top-of-book depth.\n",
            mode: .general,
            preset: quant
        )
        XCTAssertEqual(bidAskWhisper?.category, .metricRecall)

        // Standard GBM / Itô SDE drift under .quant must NOT be falsely classified as .edgeCase
        let gbmDriftWhisper = builder.extractLeadWhisper(
            from: "**Lead:** Under GBM, Itô's Lemma shifts log-price drift to μ - σ²/2.\n",
            mode: .general,
            preset: quant
        )
        XCTAssertEqual(gbmDriftWhisper?.category, .leadHook)

        // Bare "drift" under non-Quant ML presets still classifies as .edgeCase
        let mlDriftWhisper = builder.extractLeadWhisper(
            from: "**Lead:** Monitor online KL divergence to catch silent off-policy drift.\n",
            mode: .systemDesign,
            preset: .builtIn(for: .systemDesign)
        )
        XCTAssertEqual(mlDriftWhisper?.category, .edgeCase)

        let neutralQuantWhisper = builder.extractLeadWhisper(
            from: "**Lead:** By symmetry every passenger except the first faces the same reduced state.\n",
            mode: .general,
            preset: quant
        )
        XCTAssertEqual(neutralQuantWhisper?.category, .leadHook)

        // Quant trap words scoped to .quant should not hijack unrelated General Technical leads
        let nonQuantSystemWhisper = builder.extractLeadWhisper(
            from: "**Lead:** Model state transitions cleanly without non-stationary assumptions.\n",
            mode: .general,
            preset: .builtIn(for: .general)
        )
        XCTAssertEqual(nonQuantSystemWhisper?.category, .leadHook)
    }
}
