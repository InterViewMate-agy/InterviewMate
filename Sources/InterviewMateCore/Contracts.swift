import Foundation

// MARK: - API Backend & Reasoning Model Catalog

public enum APIBackend: String, Codable, Sendable, CaseIterable, Hashable {
    /// Standard Google AI Studio / Gemini Developer API (`generativelanguage.googleapis.com/v1beta`).
    /// Supports both legacy `AIza...` and 2026 `AQ....` AI Studio API keys via `x-goog-api-key`.
    case geminiDeveloper
    /// Optional Google Cloud Vertex AI Express Mode (`aiplatform.googleapis.com/v1beta1`).
    case vertexExpress

    public var displayName: String {
        switch self {
        case .geminiDeveloper: return "Gemini API (AI Studio)"
        case .vertexExpress: return "Vertex AI Express"
        }
    }

    public var restBaseURLString: String {
        switch self {
        case .geminiDeveloper:
            return "https://generativelanguage.googleapis.com/v1beta"
        case .vertexExpress:
            return "https://aiplatform.googleapis.com/v1beta1/publishers/google"
        }
    }

    public var liveWebSocketURLString: String {
        switch self {
        case .geminiDeveloper:
            return "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"
        case .vertexExpress:
            return "wss://aiplatform.googleapis.com/ws/google.cloud.aiplatform.v1beta1.LlmBidiService/BidiGenerateContent"
        }
    }

    public func liveSetupModelName(for modelID: String) -> String {
        let stripped = GeminiModel.canonicalModelID(modelID)
        switch self {
        case .geminiDeveloper:
            return "models/\(stripped)"
        case .vertexExpress:
            return "publishers/google/models/\(stripped)"
        }
    }
}

public enum ThinkingLevel: String, Codable, Sendable, CaseIterable, Hashable {
    case auto
    case minimal
    case low
    case medium
    case high
    case xhigh

    public var displayName: String {
        switch self {
        case .auto: return "Auto"
        case .minimal: return "Minimal"
        case .low: return "Low"
        case .medium: return "Medium"
        case .high: return "High"
        case .xhigh: return "X-High"
        }
    }

    /// Upgrades legacy `.minimal` thinking (removed in Gemini 4+) to `.low`.
    public var normalizedForGemini4: ThinkingLevel {
        self == .minimal ? .low : self
    }

    /// Maps this thinking level to a valid v1beta `thinkingConfig.thinkingLevel` wire value
    /// for Gemini 4+ models, upgrading legacy `.minimal` to `"LOW"` to avoid HTTP 400 errors.
    public func resolvedAPILevel(for modelID: String, preferLowLatency: Bool = false) -> String? {
        let normalized = GeminiModel.canonicalModelID(modelID).lowercased()
        let isGemini4Plus = GeminiModel.isSupportedGemini4OrNewer(normalized)
        let supportsXHigh = normalized.hasPrefix("gemini-4-hydrogen")
            || normalized.hasPrefix("gemini-4-helium")
            || normalized == "gemini-helium"
            || normalized.hasPrefix("gemini-helium-")
            || normalized.hasPrefix("gemini-4-neon")
            || (GeminiModel.parsedMajorVersion(of: normalized) ?? 0) >= 5

        switch self {
        case .auto:
            guard preferLowLatency else { return nil }
            return isGemini4Plus ? "LOW" : nil
        case .minimal:
            return isGemini4Plus ? "LOW" : nil
        case .low:
            return isGemini4Plus ? "LOW" : nil
        case .medium:
            return isGemini4Plus ? "MEDIUM" : nil
        case .high:
            return isGemini4Plus ? "HIGH" : nil
        case .xhigh:
            if supportsXHigh { return "XHIGH" }
            return isGemini4Plus ? "HIGH" : nil
        }
    }
}

public enum ModelTier: String, Codable, Sendable, Hashable {
    case ultraFast
    case fast
    case balanced
    case deepReasoning
    case liveObserver
    case custom

    public var displayName: String {
        switch self {
        case .ultraFast: return "Ultra-Fast"
        case .fast: return "Fast"
        case .balanced: return "Balanced"
        case .deepReasoning: return "Deep Reasoning"
        case .liveObserver: return "Live Observer"
        case .custom: return "Custom"
        }
    }
}

public struct GeminiModel: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let displayName: String
    public let description: String
    public let tier: ModelTier
    public let inputTokenLimit: Int?
    public let outputTokenLimit: Int?
    public let supportedThinkingLevels: [ThinkingLevel]
    public let defaultThinkingLevel: ThinkingLevel
    public let isCuratedPreset: Bool
    public let supportsLiveAPI: Bool

    public init(
        id: String,
        displayName: String,
        description: String,
        tier: ModelTier,
        inputTokenLimit: Int? = nil,
        outputTokenLimit: Int? = nil,
        supportedThinkingLevels: [ThinkingLevel] = [.auto],
        defaultThinkingLevel: ThinkingLevel = .auto,
        isCuratedPreset: Bool = false,
        supportsLiveAPI: Bool = false
    ) {
        self.id = id
        self.displayName = displayName
        self.description = description
        self.tier = tier
        self.inputTokenLimit = inputTokenLimit
        self.outputTokenLimit = outputTokenLimit
        self.supportedThinkingLevels = supportedThinkingLevels
        self.defaultThinkingLevel = defaultThinkingLevel
        self.isCuratedPreset = isCuratedPreset
        self.supportsLiveAPI = supportsLiveAPI
    }

    public static let defaultModelID = "gemini-4-hydrogen"
    public static let defaultReasonerModelID = "gemini-4-hydrogen"
    public static let defaultScreenAnalysisModelID = "gemini-4-neon"
    public static let deepReasoningModelID = "gemini-4-carbon"
    public static let defaultLiveObserverModelID = "gemini-4-live"

    /// Trims whitespace and strips leading `publishers/google/models/` or `models/` resource prefixes.
    public static func canonicalModelID(_ raw: String) -> String {
        var normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = normalized.range(of: "publishers/google/models/", options: .caseInsensitive),
           range.lowerBound == normalized.startIndex {
            normalized = String(normalized[range.upperBound...])
        } else if let range = normalized.range(of: "models/", options: .caseInsensitive),
                  range.lowerBound == normalized.startIndex {
            normalized = String(normalized[range.upperBound...])
        }
        return normalized.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Extracts the major numeric generation from a `gemini-<major>...` model identifier.
    public static func parsedMajorVersion(of modelID: String) -> Int? {
        let normalized = canonicalModelID(modelID).lowercased()
        guard normalized.hasPrefix("gemini-") else { return nil }
        let suffix = normalized.dropFirst("gemini-".count)
        let digits = suffix.prefix { $0.isNumber }
        guard !digits.isEmpty else { return nil }
        return Int(digits)
    }

    /// Strict Gemini 4+ policy: accepts `gemini-<major>...` where `major >= 4`
    /// plus Google's live unversioned Gemini 4+ element alias (`gemini-helium`),
    /// excluding retired `gemini-4-argon` and all Gemini 1.x / 2.x / 3.x models.
    public static func isSupportedGemini4OrNewer(_ id: String) -> Bool {
        let normalized = canonicalModelID(id).lowercased()
        if normalized == "gemini-4-argon" || normalized.hasPrefix("gemini-4-argon-") {
            return false
        }
        if normalized == "gemini-helium" || normalized.hasPrefix("gemini-helium-") {
            return true
        }
        guard let major = parsedMajorVersion(of: normalized) else { return false }
        return major >= 4
    }

    /// Ordered Gemini 4+ Reasoner failover ladder from highest reasoning tier down to fast daily drivers.
    public static let failoverLadder: [String] = [
        "gemini-4-carbon",
        "gemini-4-neon",
        "gemini-4-helium",
        "gemini-4-hydrogen",
    ]

    /// Returns the ordered Gemini 4+ fallback model IDs to try if `modelID` hits quota/rate-limit/transient failure.
    public static func failoverChain(startingFrom modelID: String) -> [String] {
        let normalized = canonicalModelID(modelID).lowercased()
        let ladderKey = (normalized == "gemini-helium") ? "gemini-4-helium" : normalized
        if let index = failoverLadder.firstIndex(of: ladderKey) {
            return Array(failoverLadder.dropFirst(index + 1))
        }
        return ["gemini-4-neon", "gemini-4-helium", "gemini-4-hydrogen"].filter { $0 != ladderKey }
    }

    public static let curatedPresets: [GeminiModel] = [
        GeminiModel(
            id: "gemini-4-hydrogen",
            displayName: "Gemini 4 Hydrogen",
            description: "Fast Gemini 4 daily driver with 1M context for rapid verbal & live Q&A (Free & Paid).",
            tier: .fast,
            inputTokenLimit: 1_048_576,
            outputTokenLimit: 65_536,
            supportedThinkingLevels: [.auto, .low, .medium, .high, .xhigh],
            defaultThinkingLevel: .low,
            isCuratedPreset: true,
            supportsLiveAPI: false
        ),
        GeminiModel(
            id: "gemini-4-helium",
            displayName: "Gemini 4 Helium",
            description: "High-velocity Gemini 4 model succeeding Hydrogen for fast coding & everyday Q&A (Free & Paid).",
            tier: .fast,
            inputTokenLimit: 1_048_576,
            outputTokenLimit: 65_536,
            supportedThinkingLevels: [.auto, .low, .medium, .high, .xhigh],
            defaultThinkingLevel: .low,
            isCuratedPreset: true,
            supportsLiveAPI: false
        ),
        GeminiModel(
            id: "gemini-4-neon",
            displayName: "Gemini 4 Neon",
            description: "Frontier Gemini 4 intelligence optimized for algorithms, coding, and screen analysis (Paid).",
            tier: .deepReasoning,
            inputTokenLimit: 1_048_576,
            outputTokenLimit: 65_536,
            supportedThinkingLevels: [.auto, .low, .medium, .high, .xhigh],
            defaultThinkingLevel: .medium,
            isCuratedPreset: true,
            supportsLiveAPI: false
        ),
        GeminiModel(
            id: "gemini-4-carbon",
            displayName: "Gemini 4 Carbon",
            description: "Strongest deliberate Gemini 4 reasoning model for system design, research, quant & hard coding (Paid).",
            tier: .deepReasoning,
            inputTokenLimit: 1_048_576,
            outputTokenLimit: 32_768,
            supportedThinkingLevels: [.auto, .low, .medium, .high],
            defaultThinkingLevel: .medium,
            isCuratedPreset: true,
            supportsLiveAPI: false
        ),
    ]

    public static let curatedLivePresets: [GeminiModel] = [
        GeminiModel(
            id: "gemini-4-live",
            displayName: "Gemini 4 Live",
            description: "Real-time bidirectional audio+vision Observer with proactive detection and non-blocking tools.",
            tier: .liveObserver,
            inputTokenLimit: 131_072,
            outputTokenLimit: 65_536,
            supportedThinkingLevels: [.auto],
            defaultThinkingLevel: .auto,
            isCuratedPreset: true,
            supportsLiveAPI: true
        ),
    ]

    public static func find(id: String, in catalog: [GeminiModel] = curatedPresets + curatedLivePresets) -> GeminiModel {
        let stripped = canonicalModelID(id)
        if let existing = catalog.first(where: { $0.id == stripped }) {
            return existing
        }
        let lower = stripped.lowercased()
        let supportsXHigh = lower.hasPrefix("gemini-4-hydrogen")
            || lower.hasPrefix("gemini-4-helium")
            || lower == "gemini-helium"
            || lower.hasPrefix("gemini-helium-")
            || lower.hasPrefix("gemini-4-neon")
            || (parsedMajorVersion(of: lower) ?? 0) >= 5
        return GeminiModel(
            id: stripped,
            displayName: stripped,
            description: "Custom or dynamically discovered Gemini model.",
            tier: lower.contains("helium") || lower.contains("hydrogen") ? .fast : .custom,
            supportedThinkingLevels: supportsXHigh ? [.auto, .low, .medium, .high, .xhigh] : [.auto, .low, .medium, .high],
            defaultThinkingLevel: .auto,
            isCuratedPreset: false,
            supportsLiveAPI: lower.contains("live")
        )
    }
}

// MARK: - Gemini REST Client Payloads & Protocol

public struct InlineMediaPart: Codable, Sendable, Equatable {
    public let mimeType: String
    public let data: Data

    public init(mimeType: String, data: Data) {
        self.mimeType = mimeType
        self.data = data
    }

    public static func jpeg(_ data: Data) -> InlineMediaPart {
        InlineMediaPart(mimeType: "image/jpeg", data: data)
    }

    public static func wav(_ data: Data) -> InlineMediaPart {
        InlineMediaPart(mimeType: "audio/wav", data: data)
    }
}

public enum GeminiRole: String, Codable, Sendable {
    case user
    case model
}

public struct GeminiMessage: Codable, Sendable, Equatable {
    public let role: GeminiRole
    public let text: String?
    public let attachments: [InlineMediaPart]

    public init(role: GeminiRole, text: String? = nil, attachments: [InlineMediaPart] = []) {
        self.role = role
        self.text = text
        self.attachments = attachments
    }
}

public struct GeminiRequest: Sendable, Equatable {
    public let backend: APIBackend
    public let modelID: String
    public let systemInstruction: String?
    public let messages: [GeminiMessage]
    public let temperature: Double?
    public let maxOutputTokens: Int?
    public let thinkingLevel: ThinkingLevel
    public let includeThoughts: Bool
    public let responseMimeType: String?
    public let responseJsonSchema: Data?
    public let fallbackModelIDs: [String]?
    public let previousInteractionID: String?
    public let preferInteractionsAPI: Bool
    /// When `true` and `previousInteractionID` is sent to `/v1beta/interactions`, prior
    /// turns in `messages` are already anchored on the server, so only the final `user`
    /// turn is transmitted (if `previousInteractionID` expires and retries without it,
    /// full `messages` are automatically resent).
    public let historyAnchoredByPreviousInteraction: Bool

    public init(
        backend: APIBackend = .geminiDeveloper,
        modelID: String,
        systemInstruction: String? = nil,
        messages: [GeminiMessage],
        temperature: Double? = nil,
        maxOutputTokens: Int? = 4096,
        thinkingLevel: ThinkingLevel = .auto,
        includeThoughts: Bool = false,
        responseMimeType: String? = nil,
        responseJsonSchema: Data? = nil,
        fallbackModelIDs: [String]? = nil,
        previousInteractionID: String? = nil,
        preferInteractionsAPI: Bool = false,
        historyAnchoredByPreviousInteraction: Bool = false
    ) {
        self.backend = backend
        self.modelID = modelID
        self.systemInstruction = systemInstruction
        self.messages = messages
        if let temperature, temperature.isFinite {
            self.temperature = min(max(temperature, 0.0), 2.0)
        } else {
            self.temperature = nil
        }
        self.maxOutputTokens = maxOutputTokens
        self.thinkingLevel = thinkingLevel
        self.includeThoughts = includeThoughts
        self.responseMimeType = responseMimeType
        self.responseJsonSchema = responseJsonSchema
        self.fallbackModelIDs = fallbackModelIDs
        let trimmedInteraction = previousInteractionID?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.previousInteractionID = (trimmedInteraction?.isEmpty == false) ? trimmedInteraction : nil
        self.preferInteractionsAPI = preferInteractionsAPI
        self.historyAnchoredByPreviousInteraction = historyAnchoredByPreviousInteraction
    }

    public func withInteractionsCache(
        previousInteractionID: String?,
        preferInteractionsAPI: Bool,
        historyAnchoredByPreviousInteraction: Bool = false
    ) -> GeminiRequest {
        GeminiRequest(
            backend: backend,
            modelID: modelID,
            systemInstruction: systemInstruction,
            messages: messages,
            temperature: temperature,
            maxOutputTokens: maxOutputTokens,
            thinkingLevel: thinkingLevel,
            includeThoughts: includeThoughts,
            responseMimeType: responseMimeType,
            responseJsonSchema: responseJsonSchema,
            fallbackModelIDs: fallbackModelIDs,
            previousInteractionID: previousInteractionID,
            preferInteractionsAPI: preferInteractionsAPI,
            historyAnchoredByPreviousInteraction: historyAnchoredByPreviousInteraction
        )
    }
}

public struct GeminiUsage: Codable, Sendable, Equatable {
    public let promptTokenCount: Int?
    public let candidatesTokenCount: Int?
    public let thoughtsTokenCount: Int?
    public let totalTokenCount: Int?
    public let cachedContentTokenCount: Int?

    public init(
        promptTokenCount: Int? = nil,
        candidatesTokenCount: Int? = nil,
        thoughtsTokenCount: Int? = nil,
        totalTokenCount: Int? = nil,
        cachedContentTokenCount: Int? = nil
    ) {
        self.promptTokenCount = promptTokenCount
        self.candidatesTokenCount = candidatesTokenCount
        self.thoughtsTokenCount = thoughtsTokenCount
        self.totalTokenCount = totalTokenCount
        self.cachedContentTokenCount = cachedContentTokenCount
    }
}

public struct GeminiStreamChunk: Sendable, Equatable {
    public let textDelta: String
    public let thoughtDelta: String
    public let finishReason: String?
    public let usage: GeminiUsage?
    public let modelVersion: String?
    public let interactionID: String?

    public init(
        textDelta: String = "",
        thoughtDelta: String = "",
        finishReason: String? = nil,
        usage: GeminiUsage? = nil,
        modelVersion: String? = nil,
        interactionID: String? = nil
    ) {
        self.textDelta = textDelta
        self.thoughtDelta = thoughtDelta
        self.finishReason = finishReason
        self.usage = usage
        self.modelVersion = modelVersion
        self.interactionID = interactionID
    }
}

public struct GeminiResponse: Sendable, Equatable {
    public let text: String
    public let thoughts: String
    public let finishReason: String?
    public let usage: GeminiUsage?
    public let modelVersion: String?
    public let interactionID: String?

    public init(
        text: String,
        thoughts: String = "",
        finishReason: String? = nil,
        usage: GeminiUsage? = nil,
        modelVersion: String? = nil,
        interactionID: String? = nil
    ) {
        self.text = text
        self.thoughts = thoughts
        self.finishReason = finishReason
        self.usage = usage
        self.modelVersion = modelVersion
        self.interactionID = interactionID
    }
}

public enum GeminiClientError: Error, LocalizedError, Sendable, Equatable {
    case missingAPIKey
    case invalidURL
    case unauthorized(String)
    case rateLimited(String)
    case httpError(statusCode: Int, status: String?, message: String)
    case decodingError(String)
    case networkError(String)
    case liveConnectionClosed(code: Int, reason: String?)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "Gemini API key is missing. Add your key in Settings."
        case .invalidURL:
            return "Failed to construct a valid Gemini API URL."
        case .unauthorized(let message):
            return "Gemini API authentication failed: \(message)"
        case .rateLimited(let message):
            return "Gemini API rate limit reached: \(message)"
        case .httpError(let statusCode, let status, let message):
            if let status {
                return "Gemini API error (\(statusCode) \(status)): \(message)"
            }
            return "Gemini API error (\(statusCode)): \(message)"
        case .decodingError(let message):
            return "Failed to decode Gemini response: \(message)"
        case .networkError(let message):
            return "Network error communicating with Gemini: \(message)"
        case .liveConnectionClosed(let code, let reason):
            if let reason, !reason.isEmpty {
                return "Live Observer WebSocket closed (\(code)): \(reason)"
            }
            return "Live Observer WebSocket closed (code \(code))."
        case .cancelled:
            return "Request cancelled."
        }
    }
}

public protocol GeminiClientProtocol: Sendable {
    func listModels(apiKey: String, backend: APIBackend) async throws -> [GeminiModel]
    func generateContent(_ request: GeminiRequest, apiKey: String) async throws -> GeminiResponse
    func streamGenerateContent(_ request: GeminiRequest, apiKey: String) -> AsyncThrowingStream<GeminiStreamChunk, Error>
}

public extension GeminiClientProtocol {
    func listModels(apiKey: String) async throws -> [GeminiModel] {
        try await listModels(apiKey: apiKey, backend: .geminiDeveloper)
    }
}

// MARK: - Operating Mode & Specialized Interview Presets

public enum AppOperatingMode: String, Codable, Sendable, Equatable, Hashable {
    case maintenance
    case interview

    public var displayName: String {
        switch self {
        case .maintenance: return "Maintenance"
        case .interview: return "Interview"
        }
    }
}

public enum InterviewPresetKind: String, Codable, Sendable, CaseIterable, Identifiable, Hashable {
    case leetcode
    case systemDesign
    case behavioral
    case researchDeepDive
    case quant
    case general

    public var id: String { rawValue }

    public var displayName: String {
        InterviewPresetProfile.builtIn(for: self).displayName
    }

    public var shortName: String {
        InterviewPresetProfile.builtIn(for: self).shortName
    }
}

public struct PresetQuickChip: Identifiable, Codable, Sendable, Equatable, Hashable {
    public let id: String
    public let label: String
    public let promptText: String
    public let requiresFreshScreen: Bool
    public let isDebugAction: Bool

    public init(
        id: String,
        label: String,
        promptText: String,
        requiresFreshScreen: Bool = false,
        isDebugAction: Bool = false
    ) {
        self.id = id
        self.label = label
        self.promptText = promptText
        self.requiresFreshScreen = requiresFreshScreen
        self.isDebugAction = isDebugAction
    }
}

public struct InterviewPresetOverrides: Codable, Sendable, Equatable, Hashable {
    public var primaryModelID: String?
    public var fallbackModelChain: [String]?
    public var thinkingLevel: ThinkingLevel?
    public var customPromptAddendum: String?
    public var usesGlobalMemory: Bool?

    public init(
        primaryModelID: String? = nil,
        fallbackModelChain: [String]? = nil,
        thinkingLevel: ThinkingLevel? = nil,
        customPromptAddendum: String? = nil,
        usesGlobalMemory: Bool? = nil
    ) {
        self.primaryModelID = primaryModelID
        self.fallbackModelChain = fallbackModelChain
        self.thinkingLevel = thinkingLevel
        self.customPromptAddendum = customPromptAddendum
        self.usesGlobalMemory = usesGlobalMemory
    }
}

public struct InterviewPresetProfile: Identifiable, Codable, Sendable, Equatable, Hashable {
    public var id: String { kind.rawValue }
    public let kind: InterviewPresetKind
    public let displayName: String
    public let shortName: String
    public let tagline: String
    public let interviewMode: InterviewMode
    public let answerStyle: AnswerStyle
    public let usesGlobalMemory: Bool
    public let usesPrepBrief: Bool
    public let usesLiveLocalMemory: Bool
    public let defaultPrimaryModelID: String
    public let defaultFallbackChain: [String]
    public let defaultThinkingLevel: ThinkingLevel
    public let quickChips: [PresetQuickChip]
    public let observerFocusHint: String
    public let customPromptAddendum: String?

    public init(
        kind: InterviewPresetKind,
        displayName: String,
        shortName: String,
        tagline: String,
        interviewMode: InterviewMode,
        answerStyle: AnswerStyle,
        usesGlobalMemory: Bool,
        usesPrepBrief: Bool,
        usesLiveLocalMemory: Bool,
        defaultPrimaryModelID: String,
        defaultFallbackChain: [String],
        defaultThinkingLevel: ThinkingLevel,
        quickChips: [PresetQuickChip],
        observerFocusHint: String,
        customPromptAddendum: String? = nil
    ) {
        self.kind = kind
        self.displayName = displayName
        self.shortName = shortName
        self.tagline = tagline
        self.interviewMode = interviewMode
        self.answerStyle = answerStyle
        self.usesGlobalMemory = usesGlobalMemory
        self.usesPrepBrief = usesPrepBrief
        self.usesLiveLocalMemory = usesLiveLocalMemory
        self.defaultPrimaryModelID = defaultPrimaryModelID
        self.defaultFallbackChain = defaultFallbackChain
        self.defaultThinkingLevel = defaultThinkingLevel
        self.quickChips = quickChips
        self.observerFocusHint = observerFocusHint
        self.customPromptAddendum = customPromptAddendum
    }

    public func applying(_ overrides: InterviewPresetOverrides?) -> InterviewPresetProfile {
        guard let overrides else { return self }
        let resolvedPrimary: String
        if let candidate = overrides.primaryModelID {
            let canonical = GeminiModel.canonicalModelID(candidate)
            resolvedPrimary = GeminiModel.isSupportedGemini4OrNewer(canonical) ? canonical : defaultPrimaryModelID
        } else {
            resolvedPrimary = defaultPrimaryModelID
        }
        let resolvedFallback: [String]
        if let chain = overrides.fallbackModelChain {
            let primaryLower = resolvedPrimary.lowercased()
            let sanitized = AppSettings.sanitizeFallbackChain(chain)
            let filtered = sanitized.filter { $0.lowercased() != primaryLower }
            resolvedFallback = filtered.isEmpty && !chain.isEmpty && sanitized.isEmpty ? defaultFallbackChain : filtered
        } else {
            resolvedFallback = defaultFallbackChain
        }
        return InterviewPresetProfile(
            kind: kind,
            displayName: displayName,
            shortName: shortName,
            tagline: tagline,
            interviewMode: interviewMode,
            answerStyle: answerStyle,
            usesGlobalMemory: overrides.usesGlobalMemory ?? usesGlobalMemory,
            usesPrepBrief: usesPrepBrief,
            usesLiveLocalMemory: usesLiveLocalMemory,
            defaultPrimaryModelID: resolvedPrimary,
            defaultFallbackChain: resolvedFallback,
            defaultThinkingLevel: (overrides.thinkingLevel ?? defaultThinkingLevel).normalizedForGemini4,
            quickChips: quickChips,
            observerFocusHint: observerFocusHint,
            customPromptAddendum: overrides.customPromptAddendum ?? customPromptAddendum
        )
    }

    public static func builtIn(for kind: InterviewPresetKind) -> InterviewPresetProfile {
        switch kind {
        case .leetcode:
            return InterviewPresetProfile(
                kind: .leetcode,
                displayName: "LeetCode / DSA",
                shortName: "LeetCode",
                tagline: "Pure algorithm & coding focus with zero CV clutter, optimal Big-O, edge cases, and fast debug diffs.",
                interviewMode: .coding,
                answerStyle: .conciseBullets,
                usesGlobalMemory: false,
                usesPrepBrief: false,
                usesLiveLocalMemory: true,
                defaultPrimaryModelID: "gemini-4-neon",
                defaultFallbackChain: ["gemini-4-hydrogen", "gemini-4-carbon"],
                defaultThinkingLevel: .medium,
                quickChips: [
                    PresetQuickChip(
                        id: "leetcode-debug",
                        label: "Debug Screen",
                        promptText: RefinementPreset.debugScreen.promptText,
                        requiresFreshScreen: true,
                        isDebugAction: true
                    ),
                    PresetQuickChip(
                        id: "leetcode-optimize",
                        label: "Optimize Big-O",
                        promptText: "Optimize this algorithm's time and/or space complexity further. State before/after Big-O and provide the complete updated code block."
                    ),
                    PresetQuickChip(
                        id: "leetcode-edge",
                        label: "Edge Cases",
                        promptText: "Check boundary inputs (empty, single element, duplicates, overflow, cycles, off-by-one) and ML/systems traps (tensor broadcasting, all-masked rows, fp16/bf16 NaN stability, concurrency) against this solution and show minimal guard fixes."
                    ),
                    PresetQuickChip(
                        id: "leetcode-trace",
                        label: "Dry-Run Trace",
                        promptText: "Give a crisp 4–6 step state trace on a tricky non-trivial test case so I can narrate correctness cleanly."
                    ),
                    PresetQuickChip(
                        id: "leetcode-followup",
                        label: "Follow-Up Scale",
                        promptText: "Solve the most likely coding follow-up constraint (streaming input, O(1) extra space, concurrency, 100x bounds, incremental KV-cache, or batch/bf16 vectorization) with clean complete code."
                    ),
                ],
                observerFocusHint: "Focus strictly on algorithmic problem statements, ML primitive implementations (tensor shapes, dtype, masks, stability), progressive multi-part coding expansions (Parts 2-4), constraints (N, time/space bounds), test failures, and complexity follow-ups. Prioritize code, prompts, and failing tests when screen vision is enabled."
            )

        case .systemDesign:
            return InterviewPresetProfile(
                kind: .systemDesign,
                displayName: "System Design",
                shortName: "SysDesign",
                tagline: "High-scale architecture, back-of-the-envelope math, storage trade-offs, bottlenecks, and failure modes.",
                interviewMode: .systemDesign,
                answerStyle: .deepTechnical,
                usesGlobalMemory: true,
                usesPrepBrief: true,
                usesLiveLocalMemory: true,
                defaultPrimaryModelID: "gemini-4-carbon",
                defaultFallbackChain: ["gemini-4-neon", "gemini-4-hydrogen"],
                defaultThinkingLevel: .high,
                quickChips: [
                    PresetQuickChip(
                        id: "sys-scale",
                        label: "Scale & Math",
                        promptText: "Add crisp back-of-the-envelope QPS, bandwidth, storage, and p99 latency numbers — plus VRAM, KV-cache GB, TTFT/TPOT, and prefill vs. decode hardware bounds if ML/LLM-scoped."
                    ),
                    PresetQuickChip(
                        id: "sys-bottleneck",
                        label: "Bottlenecks",
                        promptText: "Identify the top 3 scaling bottlenecks (hot partitions, write amplification, thundering herd; or HBM bandwidth, NVLink TP/FSDP communication, feature skew, and stragglers) and exact mitigations."
                    ),
                    PresetQuickChip(
                        id: "sys-failure",
                        label: "Failure Modes",
                        promptText: "Address multi-AZ failover, partial network partitions, idempotency, consistency/durability trade-offs, plus ML drift/eval guardrails, checkpoint recovery, and fallback heuristics where relevant."
                    ),
                    PresetQuickChip(
                        id: "sys-schema",
                        label: "Data Model & API",
                        promptText: "Give the concrete API endpoints, storage schema, partitioning key, and indexing strategy."
                    ),
                    PresetQuickChip(
                        id: "sys-30s",
                        label: "30s Summary",
                        promptText: RefinementPreset.spoken30s.promptText
                    ),
                ],
                observerFocusHint: "Track scale and hardware targets (QPS, DAU, retention, p99 SLOs, VRAM/KV-cache GB, TTFT/TPOT, on-device RAM/PCC privacy), consistency/data-parity requirements, whiteboard diagrams, and interviewer pushback on bottlenecks, 3D parallelism, evals, or failure modes."
            )

        case .behavioral:
            return InterviewPresetProfile(
                kind: .behavioral,
                displayName: "Behavioral / Leadership",
                shortName: "Behavioral",
                tagline: "Resume-grounded STAR stories emphasizing personal 'I' decisions, measurable impact, and crisp spoken delivery.",
                interviewMode: .behavioral,
                answerStyle: .starFramework,
                usesGlobalMemory: true,
                usesPrepBrief: true,
                usesLiveLocalMemory: true,
                defaultPrimaryModelID: "gemini-4-hydrogen",
                defaultFallbackChain: ["gemini-4-neon"],
                defaultThinkingLevel: .low,
                quickChips: [
                    PresetQuickChip(
                        id: "beh-30s",
                        label: "30s Spoken",
                        promptText: RefinementPreset.spoken30s.promptText
                    ),
                    PresetQuickChip(
                        id: "beh-metrics",
                        label: "Sharper Impact",
                        promptText: "Tighten the Result section using only grounded metrics from my profile (never invent numbers) and highlight measurable business or engineering impact."
                    ),
                    PresetQuickChip(
                        id: "beh-action",
                        label: "My 'I' Decisions",
                        promptText: "Refocus the Action bullets specifically on my personal 'I' decisions, explicit risk/trade-offs I accepted, evidence-driven alignment with senior researchers or XFN, and privacy/reliability/safety judgment."
                    ),
                    PresetQuickChip(
                        id: "beh-probe",
                        label: "Likely Probe",
                        promptText: "Anticipate the interviewer's sharpest follow-up ('what would you do differently?' or 'what went wrong?') and draft a 3-bullet response."
                    ),
                    PresetQuickChip(
                        id: "beh-short",
                        label: "Shorter",
                        promptText: RefinementPreset.shorter.promptText
                    ),
                ],
                observerFocusHint: "Listen for behavioral themes (conflict, ambiguity, production drift/failure root cause, ownership, evidence-driven disagreement with senior peers/XFN, privacy/safety judgment) and probing follow-ups about personal role or outcomes. Never trigger screen capture unless explicitly asked."
            )

        case .researchDeepDive:
            return InterviewPresetProfile(
                kind: .researchDeepDive,
                displayName: "Research & Project Deep Dive",
                shortName: "Deep Dive",
                tagline: "Deep technical defense of your research decks, architecture docs, ablations, metrics, and design alternatives.",
                interviewMode: .general,
                answerStyle: .deepTechnical,
                usesGlobalMemory: true,
                usesPrepBrief: true,
                usesLiveLocalMemory: true,
                defaultPrimaryModelID: "gemini-4-carbon",
                defaultFallbackChain: ["gemini-4-neon", "gemini-4-hydrogen"],
                defaultThinkingLevel: .high,
                quickChips: [
                    PresetQuickChip(
                        id: "res-metrics",
                        label: "Cite Metrics",
                        promptText: "Ground the response with the exact verified metrics, benchmarks, and results from my project cards and uploaded research documents (never fabricate numbers)."
                    ),
                    PresetQuickChip(
                        id: "res-alts",
                        label: "Why Not Alt?",
                        promptText: "Compare our chosen approach against the top 2 alternative architectures/baselines and explain the decisive technical trade-offs."
                    ),
                    PresetQuickChip(
                        id: "res-ablation",
                        label: "Ablation / Eval",
                        promptText: "Explain how we evaluated quality, isolated confounders (LR sweeps, iso-FLOP/iso-compute parity, benchmark contamination), and validated statistical, scaling-law, or production significance."
                    ),
                    PresetQuickChip(
                        id: "res-limits",
                        label: "Limitations & Next",
                        promptText: "State the clearest known limitation or failure case honestly and outline the highest-leverage next iteration."
                    ),
                    PresetQuickChip(
                        id: "res-pitch",
                        label: "30s Pitch",
                        promptText: RefinementPreset.spoken30s.promptText
                    ),
                ],
                observerFocusHint: "Track deep technical probes into the candidate's past projects, papers, decks, architecture critiques, baselines, confounders, iso-FLOP scaling-law experiment design, ablations, loss spikes, and production metrics. Prioritize slides, loss curves, and diagrams when screen vision is enabled."
            )

        case .quant:
            return InterviewPresetProfile(
                kind: .quant,
                displayName: "Quant / Trading",
                shortName: "Quant",
                tagline: "Probability, expected value, market making, game theory, stochastic calculus, statistics, and low-latency quant coding.",
                interviewMode: .general,
                answerStyle: .deepTechnical,
                usesGlobalMemory: false,
                usesPrepBrief: true,
                usesLiveLocalMemory: true,
                defaultPrimaryModelID: "gemini-4-carbon",
                defaultFallbackChain: ["gemini-4-neon", "gemini-4-hydrogen"],
                defaultThinkingLevel: .high,
                quickChips: [
                    PresetQuickChip(
                        id: "quant-verify",
                        label: "Check Math",
                        promptText: "Re-verify every algebraic, probability, and expectation step from scratch. Test small cases (n=1, n=2, p=0, p=1/2) and symmetry checks to catch any sign, factor, or off-by-one error."
                    ),
                    PresetQuickChip(
                        id: "quant-intuition",
                        label: "Fast Intuition",
                        promptText: "Give the cleanest symmetry, linearity-of-expectation, first-step conditioning, or martingale insight so I can explain the answer aloud in 20 seconds."
                    ),
                    PresetQuickChip(
                        id: "quant-mm",
                        label: "Market Making",
                        promptText: "Frame this as a live market-making quote: fair value, bid/ask spread width, adverse selection (informed flow), inventory skew, and exact Bayesian update rule when hit or lifted."
                    ),
                    PresetQuickChip(
                        id: "quant-edge",
                        label: "Edge & Risk",
                        promptText: "Identify tail risk, variance/Kelly sizing, extreme-parameter limits (p->0, N->infinity), or statistical traps (multiple testing, look-ahead bias, autocorrelation, non-stationarity, overfitting)."
                    ),
                    PresetQuickChip(
                        id: "quant-sim",
                        label: "Code / Sim",
                        promptText: "Provide clean Python/NumPy Monte Carlo verification (with variance reduction if helpful) or low-latency C++ implementation with exact complexity and sanity output."
                    ),
                ],
                observerFocusHint: "Focus strictly on probability/expected-value setups, stopping-time/Markov/martingale puzzles, market-making quotes and adverse-selection updates, game-theory/auction rules, statistics/regression/time-series/stochastic-calculus prompts, and low-latency quant coding constraints. Track mid-question parameter perturbations and follow-up twists."
            )

        case .general:
            return InterviewPresetProfile(
                kind: .general,
                displayName: "General Technical",
                shortName: "General",
                tagline: "Balanced all-round technical Q&A with resume grounding, crisp trade-offs, and optional screen analysis.",
                interviewMode: .general,
                answerStyle: .conciseBullets,
                usesGlobalMemory: true,
                usesPrepBrief: true,
                usesLiveLocalMemory: true,
                defaultPrimaryModelID: "gemini-4-hydrogen",
                defaultFallbackChain: ["gemini-4-neon"],
                defaultThinkingLevel: .low,
                quickChips: [
                    PresetQuickChip(
                        id: "gen-debug",
                        label: "Debug Screen",
                        promptText: RefinementPreset.debugScreen.promptText,
                        requiresFreshScreen: true,
                        isDebugAction: true
                    ),
                    PresetQuickChip(
                        id: "gen-deeper",
                        label: "Go Deeper",
                        promptText: "Provide one level deeper of concrete first-principles math, tensor/hardware mechanics, internals, and breaking-point trade-offs."
                    ),
                    PresetQuickChip(
                        id: "gen-edge",
                        label: "Edge Cases",
                        promptText: RefinementPreset.edgeCases.promptText
                    ),
                    PresetQuickChip(
                        id: "gen-short",
                        label: "Shorter",
                        promptText: RefinementPreset.shorter.promptText
                    ),
                    PresetQuickChip(
                        id: "gen-30s",
                        label: "30s Spoken",
                        promptText: RefinementPreset.spoken30s.promptText
                    ),
                ],
                observerFocusHint: "Track technical questions, first-principles math/ML theory derivations, debugging/diagnostic probes, follow-ups, and visual prompts across coding, architecture, and conceptual engineering topics."
            )
        }
    }
}

// MARK: - Pipeline, Vision & Interview Domain Models

public enum AssistantPipelineMode: String, Codable, Sendable, CaseIterable, Hashable {
    case liveObserver
    case classicLocalSpeech

    public var displayName: String {
        switch self {
        case .liveObserver: return "Live AI Observer"
        case .classicLocalSpeech: return "Local Speech"
        }
    }

    public var summary: String {
        switch self {
        case .liveObserver:
            return "Gemini Live WebSocket continuously tracks audio + dynamic screen context and triggers your Reasoner."
        case .classicLocalSpeech:
            return "Local macOS speech recognition with manual or auto-triggered Reasoner calls (no Live WS cost)."
        }
    }
}

public enum VisionTriggerMode: String, Codable, Sendable, CaseIterable, Hashable {
    case dynamicOnDemand
    case windowSwitchDiffGated
    case continuous1FPSDiffGated
    case off

    public var displayName: String {
        switch self {
        case .dynamicOnDemand: return "Dynamic On-Demand"
        case .windowSwitchDiffGated: return "Window Switch"
        case .continuous1FPSDiffGated: return "Continuous 1 FPS"
        case .off: return "Vision Off"
        }
    }

    public var summary: String {
        switch self {
        case .dynamicOnDemand:
            return "Zero persistent screen stream. Single-shot capture only when Observer calls inspect_screen or you press ⌥⇧S."
        case .windowSwitchDiffGated:
            return "Single-shot diff-gated capture only when you switch apps/windows (no continuous stream)."
        case .continuous1FPSDiffGated:
            return "Opt-in 1 FPS diff-gated screen watch (triggers macOS screen capture indicator)."
        case .off:
            return "0% ScreenCaptureKit usage. Uses audio plus optional Clipboard / Active Window text only."
        }
    }

    public var usesPersistentScreenStream: Bool {
        self == .continuous1FPSDiffGated
    }
}

public enum InterviewMode: String, Codable, Sendable, CaseIterable, Hashable {
    case general
    case coding
    case systemDesign
    case behavioral
    case screenAnalysis

    public var displayName: String {
        switch self {
        case .general: return "General"
        case .coding: return "Coding"
        case .systemDesign: return "System Design"
        case .behavioral: return "Behavioral"
        case .screenAnalysis: return "Screen Q&A"
        }
    }
}

public enum AnswerStyle: String, Codable, Sendable, CaseIterable, Hashable {
    case conciseBullets
    case spokenScript
    case starFramework
    case deepTechnical

    public var displayName: String {
        switch self {
        case .conciseBullets: return "Concise Bullets"
        case .spokenScript: return "Spoken Script"
        case .starFramework: return "STAR Story"
        case .deepTechnical: return "Deep Technical"
        }
    }
}

public enum TranscriptSpeaker: String, Codable, Sendable, Hashable {
    case interviewer
    case candidate
    case unknown

    public var displayName: String {
        switch self {
        case .interviewer: return "Interviewer"
        case .candidate: return "You"
        case .unknown: return "Audio"
        }
    }
}

public struct TranscriptSegment: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public let speaker: TranscriptSpeaker
    public var text: String
    public let timestamp: Date
    public var isFinal: Bool

    public init(
        id: UUID = UUID(),
        speaker: TranscriptSpeaker,
        text: String,
        timestamp: Date = Date(),
        isFinal: Bool = false
    ) {
        self.id = id
        self.speaker = speaker
        self.text = text
        self.timestamp = timestamp
        self.isFinal = isFinal
    }
}

public struct ClipboardContext: Codable, Sendable, Equatable {
    public let text: String
    public let capturedAt: Date
    public let sourceAppName: String?

    public init(text: String, capturedAt: Date = Date(), sourceAppName: String? = nil) {
        self.text = text
        self.capturedAt = capturedAt
        self.sourceAppName = sourceAppName
    }
}

public struct ActiveWindowContext: Codable, Sendable, Equatable {
    public let appName: String
    public let bundleIdentifier: String?
    public let windowTitle: String?
    public let capturedAt: Date

    public init(
        appName: String,
        bundleIdentifier: String? = nil,
        windowTitle: String? = nil,
        capturedAt: Date = Date()
    ) {
        self.appName = appName
        self.bundleIdentifier = bundleIdentifier
        self.windowTitle = windowTitle
        self.capturedAt = capturedAt
    }
}

public struct InterviewContext: Codable, Sendable, Equatable {
    public var roleTitle: String
    public var companyName: String
    public var resumeSummary: String
    public var jobDescription: String
    public var customInstructions: String
    public var interviewMode: InterviewMode
    public var answerStyle: AnswerStyle

    public init(
        roleTitle: String = "",
        companyName: String = "",
        resumeSummary: String = "",
        jobDescription: String = "",
        customInstructions: String = "",
        interviewMode: InterviewMode = .general,
        answerStyle: AnswerStyle = .conciseBullets
    ) {
        self.roleTitle = roleTitle
        self.companyName = companyName
        self.resumeSummary = resumeSummary
        self.jobDescription = jobDescription
        self.customInstructions = customInstructions
        self.interviewMode = interviewMode
        self.answerStyle = answerStyle
    }

    public static let `default` = InterviewContext()
}

public struct CodeDiffLine: Identifiable, Codable, Sendable, Equatable, Hashable {
    public enum Kind: String, Codable, Sendable, Equatable, Hashable {
        case unchanged
        case added
        case removed
    }

    public let id: Int
    public let kind: Kind
    public let text: String
    public let oldLineNumber: Int?
    public let newLineNumber: Int?

    public init(
        id: Int,
        kind: Kind,
        text: String,
        oldLineNumber: Int? = nil,
        newLineNumber: Int? = nil
    ) {
        self.id = id
        self.kind = kind
        self.text = text
        self.oldLineNumber = oldLineNumber
        self.newLineNumber = newLineNumber
    }
}

public enum RefinementPreset: String, Codable, Sendable, CaseIterable, Hashable {
    case debugScreen
    case optimize
    case edgeCases
    case shorter
    case spoken30s

    public var displayName: String {
        switch self {
        case .debugScreen: return "Debug Screen"
        case .optimize: return "Optimize"
        case .edgeCases: return "Edge Cases"
        case .shorter: return "Shorter"
        case .spoken30s: return "30s Spoken"
        }
    }

    public var promptText: String {
        switch self {
        case .debugScreen:
            return "Inspect the current code, error, or failing test on screen against the previous solution. Diagnose the exact bug, explain the root cause briefly, and provide the corrected complete code block."
        case .optimize:
            return "Optimize the previous solution for better time and/or space complexity. State the before/after Big-O and provide the updated code block."
        case .edgeCases:
            return "Identify subtle edge cases, failure modes, and boundary inputs for the previous answer, and show any minimal guard fixes needed."
        case .shorter:
            return "Compress the previous answer into 3–4 crisp, high-signal bullets that I can scan in 5 seconds."
        case .spoken30s:
            return "Rewrite the previous answer as a natural, confident 30-second spoken explanation I can say verbatim to the interviewer."
        }
    }

    public var requiresFreshScreen: Bool {
        self == .debugScreen
    }
}

public struct SuggestedAnswer: Identifiable, Sendable, Equatable {
    public let id: UUID
    public var question: String
    public var answerText: String
    public var thoughtSummary: String
    public let modelID: String
    public let mode: InterviewMode
    public let createdAt: Date
    public var isStreaming: Bool
    public var latencyMs: Int?
    public var usage: GeminiUsage?
    public let hasScreenAttachment: Bool
    public let hasAudioAttachment: Bool
    public let triggeredByObserver: Bool
    public var fallbackNotice: String?
    public var attachedScreenCount: Int
    public var isDebugRefinement: Bool
    public var codeDiffLines: [CodeDiffLine]
    public var interactionID: String?
    public var interactionContextHash: String?

    public init(
        id: UUID = UUID(),
        question: String,
        answerText: String = "",
        thoughtSummary: String = "",
        modelID: String,
        mode: InterviewMode,
        createdAt: Date = Date(),
        isStreaming: Bool = true,
        latencyMs: Int? = nil,
        usage: GeminiUsage? = nil,
        hasScreenAttachment: Bool = false,
        hasAudioAttachment: Bool = false,
        triggeredByObserver: Bool = false,
        fallbackNotice: String? = nil,
        attachedScreenCount: Int = 0,
        isDebugRefinement: Bool = false,
        codeDiffLines: [CodeDiffLine] = [],
        interactionID: String? = nil,
        interactionContextHash: String? = nil
    ) {
        self.id = id
        self.question = question
        self.answerText = answerText
        self.thoughtSummary = thoughtSummary
        self.modelID = modelID
        self.mode = mode
        self.createdAt = createdAt
        self.isStreaming = isStreaming
        self.latencyMs = latencyMs
        self.usage = usage
        let resolvedCount = attachedScreenCount > 0 ? attachedScreenCount : (hasScreenAttachment ? 1 : 0)
        self.hasScreenAttachment = hasScreenAttachment || resolvedCount > 0
        self.hasAudioAttachment = hasAudioAttachment
        self.triggeredByObserver = triggeredByObserver
        self.fallbackNotice = fallbackNotice
        self.attachedScreenCount = resolvedCount
        self.isDebugRefinement = isDebugRefinement
        self.codeDiffLines = codeDiffLines
        self.interactionID = interactionID
        self.interactionContextHash = interactionContextHash
    }
}

public enum AudioSourceMode: String, Codable, Sendable, CaseIterable, Hashable {
    case interviewerOnly
    case microphoneOnly
    case both

    public var displayName: String {
        switch self {
        case .interviewerOnly: return "Interviewer Only"
        case .microphoneOnly: return "Mic Only"
        case .both: return "System + Mic"
        }
    }
}

public enum DisplaySelectionMode: Codable, Sendable, Equatable, Hashable {
    case followActive
    case primaryDisplay
    case specific(displayID: UInt32)

    public var displayName: String {
        switch self {
        case .followActive: return "Follow Active Display"
        case .primaryDisplay: return "Primary Display"
        case .specific(let displayID): return "Display #\(displayID)"
        }
    }
}

public enum ScreenCaptureTargetMode: Codable, Sendable, Equatable, Hashable {
    case followInterviewApp
    case primaryDisplay
    case specific(displayID: UInt32)

    public var displayName: String {
        switch self {
        case .followInterviewApp: return "Follow Interview App"
        case .primaryDisplay: return "Primary Display"
        case .specific(let displayID): return "Display #\(displayID)"
        }
    }
}

// MARK: - Ambient Presence & Whisper Contracts (v0.0.3)

public enum AmbientPresenceStyle: String, Codable, Sendable, CaseIterable, Identifiable, Hashable {
    case ambientWhisperFirst
    case ambientAutoExpand
    case classicHUD

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .ambientWhisperFirst: return "Ambient Whisper"
        case .ambientAutoExpand: return "Ambient Auto-Expand"
        case .classicHUD: return "Classic HUD"
        }
    }

    public var subtitle: String {
        switch self {
        case .ambientWhisperFirst:
            return "Starts as a tiny camera-line capsule, reveals 1–2 line Lead whispers first, and auto-expands for code or diffs."
        case .ambientAutoExpand:
            return "Starts as a tiny camera-line capsule, expands smoothly on every streaming answer, and recedes when idle."
        case .classicHUD:
            return "Opens directly into the full Stealth HUD with manual ⌥⇧Z collapse."
        }
    }
}

public enum AmbientSurfaceStyle: String, Codable, Sendable, CaseIterable, Identifiable, Hashable {
    case matteObsidian
    case frostedGlass

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .matteObsidian: return "Matte Obsidian"
        case .frostedGlass: return "Frosted Glass"
        }
    }

    public var subtitle: String {
        switch self {
        case .matteObsidian:
            return "High-contrast smoked obsidian canvas optimized for legibility over bright IDEs."
        case .frostedGlass:
            return "Subtle translucent macOS HUD backdrop (NSVisualEffectView) inside the single stealth panel."
        }
    }
}

public struct AmbientSettings: Codable, Sendable, Equatable, Hashable {
    public var presenceStyle: AmbientPresenceStyle
    public var surfaceStyle: AmbientSurfaceStyle
    public var enableProactiveWhispers: Bool
    public var whisperCooldownSeconds: Double
    public var ghostDimEnabled: Bool
    public var ghostDimDelaySeconds: Double
    public var ghostOpacity: Double
    public var autoRecedeEnabled: Bool
    public var autoRecedeDelaySeconds: Double
    public var autoExpandOnCodeOrDiff: Bool
    public var defaultAnchorTopCenter: Bool

    public init(
        presenceStyle: AmbientPresenceStyle = .ambientWhisperFirst,
        surfaceStyle: AmbientSurfaceStyle = .matteObsidian,
        enableProactiveWhispers: Bool = true,
        whisperCooldownSeconds: Double = 12.0,
        ghostDimEnabled: Bool = true,
        ghostDimDelaySeconds: Double = 10.0,
        ghostOpacity: Double = 0.45,
        autoRecedeEnabled: Bool = true,
        autoRecedeDelaySeconds: Double = 25.0,
        autoExpandOnCodeOrDiff: Bool = true,
        defaultAnchorTopCenter: Bool = true
    ) {
        self.presenceStyle = presenceStyle
        self.surfaceStyle = surfaceStyle
        self.enableProactiveWhispers = enableProactiveWhispers
        self.whisperCooldownSeconds = AppSettings.sanitizeFinite(whisperCooldownSeconds, range: 5.0...60.0, fallback: 12.0)
        self.ghostDimEnabled = ghostDimEnabled
        self.ghostDimDelaySeconds = AppSettings.sanitizeFinite(ghostDimDelaySeconds, range: 3.0...120.0, fallback: 10.0)
        self.ghostOpacity = AppSettings.sanitizeFinite(ghostOpacity, range: 0.2...0.85, fallback: 0.45)
        self.autoRecedeEnabled = autoRecedeEnabled
        self.autoRecedeDelaySeconds = AppSettings.sanitizeFinite(autoRecedeDelaySeconds, range: 8.0...300.0, fallback: 25.0)
        self.autoExpandOnCodeOrDiff = autoExpandOnCodeOrDiff
        self.defaultAnchorTopCenter = defaultAnchorTopCenter
    }

    public static let `default` = AmbientSettings()

    private enum CodingKeys: String, CodingKey {
        case presenceStyle
        case surfaceStyle
        case enableProactiveWhispers
        case whisperCooldownSeconds
        case ghostDimEnabled
        case ghostDimDelaySeconds
        case ghostOpacity
        case autoRecedeEnabled
        case autoRecedeDelaySeconds
        case autoExpandOnCodeOrDiff
        case defaultAnchorTopCenter
    }

    public init(from decoder: Decoder) throws {
        let defaults = AmbientSettings.default
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.presenceStyle = (try? c.decodeIfPresent(AmbientPresenceStyle.self, forKey: .presenceStyle)) ?? defaults.presenceStyle
        self.surfaceStyle = (try? c.decodeIfPresent(AmbientSurfaceStyle.self, forKey: .surfaceStyle)) ?? defaults.surfaceStyle
        self.enableProactiveWhispers = (try? c.decodeIfPresent(Bool.self, forKey: .enableProactiveWhispers)) ?? defaults.enableProactiveWhispers
        self.whisperCooldownSeconds = AppSettings.sanitizeFinite(
            (try? c.decodeIfPresent(Double.self, forKey: .whisperCooldownSeconds)) ?? defaults.whisperCooldownSeconds,
            range: 5.0...60.0,
            fallback: defaults.whisperCooldownSeconds
        )
        self.ghostDimEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .ghostDimEnabled)) ?? defaults.ghostDimEnabled
        self.ghostDimDelaySeconds = AppSettings.sanitizeFinite(
            (try? c.decodeIfPresent(Double.self, forKey: .ghostDimDelaySeconds)) ?? defaults.ghostDimDelaySeconds,
            range: 3.0...120.0,
            fallback: defaults.ghostDimDelaySeconds
        )
        self.ghostOpacity = AppSettings.sanitizeFinite(
            (try? c.decodeIfPresent(Double.self, forKey: .ghostOpacity)) ?? defaults.ghostOpacity,
            range: 0.2...0.85,
            fallback: defaults.ghostOpacity
        )
        self.autoRecedeEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .autoRecedeEnabled)) ?? defaults.autoRecedeEnabled
        self.autoRecedeDelaySeconds = AppSettings.sanitizeFinite(
            (try? c.decodeIfPresent(Double.self, forKey: .autoRecedeDelaySeconds)) ?? defaults.autoRecedeDelaySeconds,
            range: 8.0...300.0,
            fallback: defaults.autoRecedeDelaySeconds
        )
        self.autoExpandOnCodeOrDiff = (try? c.decodeIfPresent(Bool.self, forKey: .autoExpandOnCodeOrDiff)) ?? defaults.autoExpandOnCodeOrDiff
        self.defaultAnchorTopCenter = (try? c.decodeIfPresent(Bool.self, forKey: .defaultAnchorTopCenter)) ?? defaults.defaultAnchorTopCenter
    }
}

public enum AmbientWhisperCategory: String, Codable, Sendable, CaseIterable, Hashable {
    case leadHook
    case edgeCase
    case complexity
    case metricRecall
    case storyCue
    case followUp

    public var displayName: String {
        switch self {
        case .leadHook: return "Lead"
        case .edgeCase: return "Edge Case"
        case .complexity: return "Big-O"
        case .metricRecall: return "Metric"
        case .storyCue: return "Story"
        case .followUp: return "Follow-Up"
        }
    }
}

public struct AmbientWhisper: Identifiable, Codable, Sendable, Equatable, Hashable {
    public let id: UUID
    public let headline: String
    public let detail: String?
    public let category: AmbientWhisperCategory
    public let ttlSeconds: Double
    public let isFromTier2Stream: Bool
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        headline: String,
        detail: String? = nil,
        category: AmbientWhisperCategory = .leadHook,
        ttlSeconds: Double = 10.0,
        isFromTier2Stream: Bool = false,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.headline = headline
        self.detail = detail
        self.category = category
        self.ttlSeconds = AppSettings.sanitizeFinite(ttlSeconds, range: 3.0...60.0, fallback: 10.0)
        self.isFromTier2Stream = isFromTier2Stream
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case headline
        case detail
        case category
        case ttlSeconds
        case isFromTier2Stream
        case createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        self.headline = (try? c.decodeIfPresent(String.self, forKey: .headline)) ?? ""
        self.detail = (try? c.decodeIfPresent(String.self, forKey: .detail)) ?? nil
        self.category = (try? c.decodeIfPresent(AmbientWhisperCategory.self, forKey: .category)) ?? .leadHook
        self.ttlSeconds = AppSettings.sanitizeFinite(
            (try? c.decodeIfPresent(Double.self, forKey: .ttlSeconds)) ?? 10.0,
            range: 3.0...60.0,
            fallback: 10.0
        )
        self.isFromTier2Stream = (try? c.decodeIfPresent(Bool.self, forKey: .isFromTier2Stream)) ?? false
        self.createdAt = (try? c.decodeIfPresent(Date.self, forKey: .createdAt)) ?? Date()
    }
}

public struct AppSettings: Codable, Sendable, Equatable {
    public var apiBackend: APIBackend
    public var pipelineMode: AssistantPipelineMode
    public var selectedModelID: String
    public var screenAnalysisModelID: String
    public var enableModeAwareModelRouting: Bool
    public var fallbackModelChain: [String]
    public var selectedPreset: InterviewPresetKind
    public var presetOverrides: [String: InterviewPresetOverrides]
    public var liveObserverModelID: String
    public var visionTriggerMode: VisionTriggerMode
    public var liveScreenFPS: Double
    public var screenDiffThreshold: Double
    public var autoDelegateFromObserver: Bool
    public var includeClipboardContext: Bool
    public var includeActiveWindowContext: Bool
    public var thinkingLevel: ThinkingLevel
    public var includeThoughts: Bool
    public var temperature: Double
    public var audioSourceMode: AudioSourceMode
    public var preferOnDeviceSpeech: Bool
    public var speechLocaleIdentifier: String
    public var hudOpacity: Double
    public var hudDisplayMode: DisplaySelectionMode
    public var captureDisplayMode: ScreenCaptureTargetMode
    public var autoSuggestOnQuestion: Bool
    public var enableAsyncLiveMemoryUpdates: Bool
    /// Opt-in Gemini 4 `/v1beta/interactions` KV-cache prefix prefill + warm-up anchor.
    /// Off by default for lowest live TTFT (~1.7s on `:streamGenerateContent`); enable for
    /// ~40-50% lower input cost and server-anchored multi-turn history (+~0.6s TTFT).
    public var enablePrefixCachePrefill: Bool
    public var context: InterviewContext
    public var ambient: AmbientSettings

    public static let defaultFallbackModelChain: [String] = [
        "gemini-4-neon",
        "gemini-4-hydrogen",
    ]

    public init(
        apiBackend: APIBackend = .geminiDeveloper,
        pipelineMode: AssistantPipelineMode = .liveObserver,
        selectedModelID: String = GeminiModel.defaultModelID,
        screenAnalysisModelID: String = GeminiModel.defaultScreenAnalysisModelID,
        enableModeAwareModelRouting: Bool = true,
        fallbackModelChain: [String] = AppSettings.defaultFallbackModelChain,
        selectedPreset: InterviewPresetKind = .leetcode,
        presetOverrides: [String: InterviewPresetOverrides] = [:],
        liveObserverModelID: String = GeminiModel.defaultLiveObserverModelID,
        visionTriggerMode: VisionTriggerMode = .dynamicOnDemand,
        liveScreenFPS: Double = 1.0,
        screenDiffThreshold: Double = 0.015,
        autoDelegateFromObserver: Bool = true,
        includeClipboardContext: Bool = true,
        includeActiveWindowContext: Bool = true,
        thinkingLevel: ThinkingLevel = .auto,
        includeThoughts: Bool = false,
        temperature: Double = 0.4,
        audioSourceMode: AudioSourceMode = .interviewerOnly,
        preferOnDeviceSpeech: Bool = true,
        speechLocaleIdentifier: String = Locale.current.identifier,
        hudOpacity: Double = 0.88,
        hudDisplayMode: DisplaySelectionMode = .followActive,
        captureDisplayMode: ScreenCaptureTargetMode = .followInterviewApp,
        autoSuggestOnQuestion: Bool = false,
        enableAsyncLiveMemoryUpdates: Bool = true,
        enablePrefixCachePrefill: Bool = false,
        context: InterviewContext = .default,
        ambient: AmbientSettings = .default
    ) {
        self.apiBackend = apiBackend
        self.pipelineMode = pipelineMode
        self.selectedModelID = Self.migratedModelID(selectedModelID, fallback: GeminiModel.defaultModelID)
        self.screenAnalysisModelID = Self.migratedModelID(screenAnalysisModelID, fallback: GeminiModel.defaultScreenAnalysisModelID)
        self.enableModeAwareModelRouting = enableModeAwareModelRouting
        self.fallbackModelChain = Self.sanitizeFallbackChain(fallbackModelChain)
        self.selectedPreset = selectedPreset
        self.presetOverrides = Self.sanitizePresetOverrides(presetOverrides)
        self.liveObserverModelID = Self.migratedModelID(liveObserverModelID, fallback: GeminiModel.defaultLiveObserverModelID)
        self.visionTriggerMode = visionTriggerMode
        self.liveScreenFPS = Self.sanitizeFinite(liveScreenFPS, range: 0.1...5.0, fallback: 1.0)
        self.screenDiffThreshold = Self.sanitizeFinite(screenDiffThreshold, range: 0.001...1.0, fallback: 0.015)
        self.autoDelegateFromObserver = autoDelegateFromObserver
        self.includeClipboardContext = includeClipboardContext
        self.includeActiveWindowContext = includeActiveWindowContext
        self.thinkingLevel = thinkingLevel.normalizedForGemini4
        self.includeThoughts = includeThoughts
        self.temperature = Self.sanitizeFinite(temperature, range: 0.0...2.0, fallback: 0.4)
        self.audioSourceMode = audioSourceMode
        self.preferOnDeviceSpeech = preferOnDeviceSpeech
        self.speechLocaleIdentifier = speechLocaleIdentifier
        self.hudOpacity = Self.sanitizeFinite(hudOpacity, range: 0.25...1.0, fallback: 0.88)
        self.hudDisplayMode = hudDisplayMode
        self.captureDisplayMode = captureDisplayMode
        self.autoSuggestOnQuestion = autoSuggestOnQuestion
        self.enableAsyncLiveMemoryUpdates = enableAsyncLiveMemoryUpdates
        self.enablePrefixCachePrefill = enablePrefixCachePrefill
        self.context = context
        self.ambient = ambient
    }

    public func resolvedPresetProfile(for kind: InterviewPresetKind? = nil) -> InterviewPresetProfile {
        let targetKind = kind ?? selectedPreset
        let base = InterviewPresetProfile.builtIn(for: targetKind)
        return base.applying(presetOverrides[targetKind.rawValue])
    }

    public static func migratedModelID(_ raw: String, fallback: String) -> String {
        let stripped = GeminiModel.canonicalModelID(raw)
        guard GeminiModel.isSupportedGemini4OrNewer(stripped) else {
            return fallback
        }
        return stripped
    }

    public static func sanitizeFallbackChain(_ raw: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for entry in raw {
            let stripped = GeminiModel.canonicalModelID(entry)
            guard GeminiModel.isSupportedGemini4OrNewer(stripped) else { continue }
            let key = stripped.lowercased()
            if seen.insert(key).inserted {
                result.append(stripped)
            }
        }
        return result
    }

    public static func sanitizePresetOverrides(
        _ raw: [String: InterviewPresetOverrides]
    ) -> [String: InterviewPresetOverrides] {
        var sanitized: [String: InterviewPresetOverrides] = [:]
        for (key, value) in raw {
            var next = value
            if let primary = value.primaryModelID {
                let canonical = GeminiModel.canonicalModelID(primary)
                next.primaryModelID = GeminiModel.isSupportedGemini4OrNewer(canonical) ? canonical : nil
            }
            if let chain = value.fallbackModelChain {
                next.fallbackModelChain = sanitizeFallbackChain(chain)
            }
            if let level = value.thinkingLevel {
                next.thinkingLevel = level.normalizedForGemini4
            }
            sanitized[key] = next
        }
        return sanitized
    }

    public static func sanitizeFinite(
        _ value: Double,
        range: ClosedRange<Double>,
        fallback: Double
    ) -> Double {
        guard value.isFinite else { return fallback }
        return min(max(value, range.lowerBound), range.upperBound)
    }

    public static let `default` = AppSettings()

    private enum CodingKeys: String, CodingKey {
        case apiBackend
        case pipelineMode
        case selectedModelID
        case screenAnalysisModelID
        case enableModeAwareModelRouting
        case fallbackModelChain
        case selectedPreset
        case presetOverrides
        case liveObserverModelID
        case visionTriggerMode
        case liveScreenFPS
        case screenDiffThreshold
        case autoDelegateFromObserver
        case includeClipboardContext
        case includeActiveWindowContext
        case thinkingLevel
        case includeThoughts
        case temperature
        case audioSourceMode
        case preferOnDeviceSpeech
        case speechLocaleIdentifier
        case hudOpacity
        case hudDisplayMode
        case captureDisplayMode
        case autoSuggestOnQuestion
        case enableAsyncLiveMemoryUpdates
        case enablePrefixCachePrefill
        case context
        case ambient
    }

    public init(from decoder: Decoder) throws {
        let defaults = AppSettings.default
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.apiBackend = (try? c.decodeIfPresent(APIBackend.self, forKey: .apiBackend)) ?? defaults.apiBackend
        self.pipelineMode = (try? c.decodeIfPresent(AssistantPipelineMode.self, forKey: .pipelineMode)) ?? defaults.pipelineMode
        let decodedSelected = (try? c.decodeIfPresent(String.self, forKey: .selectedModelID)) ?? defaults.selectedModelID
        self.selectedModelID = Self.migratedModelID(decodedSelected, fallback: GeminiModel.defaultModelID)
        let decodedScreen = (try? c.decodeIfPresent(String.self, forKey: .screenAnalysisModelID)) ?? defaults.screenAnalysisModelID
        self.screenAnalysisModelID = Self.migratedModelID(decodedScreen, fallback: GeminiModel.defaultScreenAnalysisModelID)
        self.enableModeAwareModelRouting = (try? c.decodeIfPresent(Bool.self, forKey: .enableModeAwareModelRouting)) ?? defaults.enableModeAwareModelRouting
        if let decodedChain = (try? c.decodeIfPresent([String].self, forKey: .fallbackModelChain)) {
            let filtered = Self.sanitizeFallbackChain(decodedChain)
            self.fallbackModelChain = (!decodedChain.isEmpty && filtered.isEmpty) ? defaults.fallbackModelChain : filtered
        } else {
            self.fallbackModelChain = defaults.fallbackModelChain
        }
        self.selectedPreset = (try? c.decodeIfPresent(InterviewPresetKind.self, forKey: .selectedPreset)) ?? defaults.selectedPreset
        let decodedOverrides = (try? c.decodeIfPresent([String: InterviewPresetOverrides].self, forKey: .presetOverrides)) ?? [:]
        self.presetOverrides = Self.sanitizePresetOverrides(decodedOverrides)
        let decodedObserver = (try? c.decodeIfPresent(String.self, forKey: .liveObserverModelID)) ?? defaults.liveObserverModelID
        self.liveObserverModelID = Self.migratedModelID(decodedObserver, fallback: GeminiModel.defaultLiveObserverModelID)
        self.visionTriggerMode = (try? c.decodeIfPresent(VisionTriggerMode.self, forKey: .visionTriggerMode)) ?? defaults.visionTriggerMode
        self.liveScreenFPS = Self.sanitizeFinite(
            (try? c.decodeIfPresent(Double.self, forKey: .liveScreenFPS)) ?? defaults.liveScreenFPS,
            range: 0.1...5.0,
            fallback: defaults.liveScreenFPS
        )
        self.screenDiffThreshold = Self.sanitizeFinite(
            (try? c.decodeIfPresent(Double.self, forKey: .screenDiffThreshold)) ?? defaults.screenDiffThreshold,
            range: 0.001...1.0,
            fallback: defaults.screenDiffThreshold
        )
        self.autoDelegateFromObserver = (try? c.decodeIfPresent(Bool.self, forKey: .autoDelegateFromObserver)) ?? defaults.autoDelegateFromObserver
        self.includeClipboardContext = (try? c.decodeIfPresent(Bool.self, forKey: .includeClipboardContext)) ?? defaults.includeClipboardContext
        self.includeActiveWindowContext = (try? c.decodeIfPresent(Bool.self, forKey: .includeActiveWindowContext)) ?? defaults.includeActiveWindowContext
        let decodedThinking = (try? c.decodeIfPresent(ThinkingLevel.self, forKey: .thinkingLevel)) ?? defaults.thinkingLevel
        self.thinkingLevel = decodedThinking.normalizedForGemini4
        self.includeThoughts = (try? c.decodeIfPresent(Bool.self, forKey: .includeThoughts)) ?? defaults.includeThoughts
        self.temperature = Self.sanitizeFinite(
            (try? c.decodeIfPresent(Double.self, forKey: .temperature)) ?? defaults.temperature,
            range: 0.0...2.0,
            fallback: defaults.temperature
        )
        self.audioSourceMode = (try? c.decodeIfPresent(AudioSourceMode.self, forKey: .audioSourceMode)) ?? defaults.audioSourceMode
        self.preferOnDeviceSpeech = (try? c.decodeIfPresent(Bool.self, forKey: .preferOnDeviceSpeech)) ?? defaults.preferOnDeviceSpeech
        self.speechLocaleIdentifier = (try? c.decodeIfPresent(String.self, forKey: .speechLocaleIdentifier)) ?? defaults.speechLocaleIdentifier
        self.hudOpacity = Self.sanitizeFinite(
            (try? c.decodeIfPresent(Double.self, forKey: .hudOpacity)) ?? defaults.hudOpacity,
            range: 0.25...1.0,
            fallback: defaults.hudOpacity
        )
        self.hudDisplayMode = (try? c.decodeIfPresent(DisplaySelectionMode.self, forKey: .hudDisplayMode)) ?? defaults.hudDisplayMode
        self.captureDisplayMode = (try? c.decodeIfPresent(ScreenCaptureTargetMode.self, forKey: .captureDisplayMode)) ?? defaults.captureDisplayMode
        self.autoSuggestOnQuestion = (try? c.decodeIfPresent(Bool.self, forKey: .autoSuggestOnQuestion)) ?? defaults.autoSuggestOnQuestion
        self.enableAsyncLiveMemoryUpdates = (try? c.decodeIfPresent(Bool.self, forKey: .enableAsyncLiveMemoryUpdates)) ?? defaults.enableAsyncLiveMemoryUpdates
        self.enablePrefixCachePrefill = (try? c.decodeIfPresent(Bool.self, forKey: .enablePrefixCachePrefill)) ?? defaults.enablePrefixCachePrefill
        self.context = (try? c.decodeIfPresent(InterviewContext.self, forKey: .context)) ?? defaults.context
        self.ambient = (try? c.decodeIfPresent(AmbientSettings.self, forKey: .ambient)) ?? defaults.ambient
    }
}

// MARK: - Live Observer (Gemini Live WebSocket) Contracts

public struct DelegatedQuestion: Identifiable, Sendable, Equatable {
    public let id: String
    public let question: String
    public let summaryContext: String
    public let interviewMode: InterviewMode
    public let needsScreenSnapshot: Bool
    public let urgency: String
    public let receivedAt: Date

    public init(
        id: String,
        question: String,
        summaryContext: String,
        interviewMode: InterviewMode = .general,
        needsScreenSnapshot: Bool = false,
        urgency: String = "normal",
        receivedAt: Date = Date()
    ) {
        self.id = id
        self.question = question
        self.summaryContext = summaryContext
        self.interviewMode = interviewMode
        self.needsScreenSnapshot = needsScreenSnapshot
        self.urgency = urgency
        self.receivedAt = receivedAt
    }
}

public enum LiveSessionState: String, Sendable, Equatable {
    case disconnected
    case connecting
    case ready
    case reconnecting
    case failed
}

public enum LiveObserverEvent: Sendable, Equatable {
    case stateChanged(LiveSessionState)
    case inputTranscript(text: String, isInterim: Bool)
    case observerNote(String)
    case delegatedQuestion(DelegatedQuestion)
    case ambientWhisper(AmbientWhisper)
    case screenInspectionRequested(callID: String, reason: String)
    case cancelledDelegation(ids: [String])
    case resumptionHandleUpdated(String)
    case goAway(timeLeftSeconds: Double?)
    case error(String)
}

public struct LiveObserverConfig: Sendable, Equatable {
    public let backend: APIBackend
    public let modelID: String
    public let systemInstruction: String
    public let visionTriggerMode: VisionTriggerMode
    public let resumptionHandle: String?
    public let enableProactiveWhispers: Bool

    public init(
        backend: APIBackend = .geminiDeveloper,
        modelID: String = GeminiModel.defaultLiveObserverModelID,
        systemInstruction: String,
        visionTriggerMode: VisionTriggerMode = .dynamicOnDemand,
        resumptionHandle: String? = nil,
        enableProactiveWhispers: Bool = true
    ) {
        self.backend = backend
        self.modelID = modelID
        self.systemInstruction = systemInstruction
        self.visionTriggerMode = visionTriggerMode
        self.resumptionHandle = resumptionHandle
        self.enableProactiveWhispers = enableProactiveWhispers
    }

    public var enableProactiveVideo: Bool {
        visionTriggerMode == .continuous1FPSDiffGated || visionTriggerMode == .windowSwitchDiffGated
    }
}

public protocol GeminiLiveClientProtocol: Sendable {
    func connect(config: LiveObserverConfig, apiKey: String) async throws -> AsyncStream<LiveObserverEvent>
    func sendAudioPCM16k(_ pcm16LEData: Data) async throws
    func sendVideoFrameJPEG(_ jpegData: Data) async throws
    func sendContextUpdate(_ text: String) async throws
    func sendToolResponseSilent(callID: String, functionName: String, result: String) async throws
    func disconnect() async
}

// MARK: - Persistence & Prompt Builder Contracts

public protocol SecretStoreProtocol: Sendable {
    func saveAPIKey(_ key: String) throws
    func loadAPIKey() throws -> String?
    func deleteAPIKey() throws
}

public protocol SettingsStoreProtocol: Sendable {
    func load() -> AppSettings
    func save(_ settings: AppSettings)
    func reset()
}

public protocol PromptBuilderProtocol: Sendable {
    func buildSystemInstruction(context: InterviewContext) -> String
    func buildLiveObserverSystemInstruction(
        context: InterviewContext,
        visionTriggerMode: VisionTriggerMode
    ) -> String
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
    ) -> GeminiRequest
    func buildRequest(
        backend: APIBackend,
        question: String?,
        transcript: [TranscriptSegment],
        context: InterviewContext,
        model: GeminiModel,
        thinkingLevel: ThinkingLevel,
        includeThoughts: Bool,
        temperature: Double,
        screenJPEGs: [Data],
        audioWAV: Data?,
        clipboard: ClipboardContext?,
        activeWindow: ActiveWindowContext?
    ) -> GeminiRequest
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
    ) -> GeminiRequest
    func buildFollowUpRequest(
        backend: APIBackend,
        previousAnswer: SuggestedAnswer,
        followUpPrompt: String,
        transcript: [TranscriptSegment],
        context: InterviewContext,
        model: GeminiModel,
        thinkingLevel: ThinkingLevel,
        includeThoughts: Bool,
        temperature: Double,
        screenJPEGs: [Data],
        clipboard: ClipboardContext?,
        activeWindow: ActiveWindowContext?
    ) -> GeminiRequest
    func buildDebugRefinementRequest(
        backend: APIBackend,
        previousAnswer: SuggestedAnswer,
        followUpNote: String?,
        currentScreenJPEGs: [Data],
        transcript: [TranscriptSegment],
        context: InterviewContext,
        model: GeminiModel,
        thinkingLevel: ThinkingLevel,
        includeThoughts: Bool,
        temperature: Double,
        clipboard: ClipboardContext?,
        activeWindow: ActiveWindowContext?
    ) -> GeminiRequest
    func buildSystemInstruction(
        context: InterviewContext,
        memoryContext: MemoryPromptContext?
    ) -> String
    func buildLiveObserverSystemInstruction(
        context: InterviewContext,
        visionTriggerMode: VisionTriggerMode,
        memoryContext: MemoryPromptContext?
    ) -> String
    func buildRequest(
        backend: APIBackend,
        question: String?,
        transcript: [TranscriptSegment],
        context: InterviewContext,
        model: GeminiModel,
        thinkingLevel: ThinkingLevel,
        includeThoughts: Bool,
        temperature: Double,
        screenJPEGs: [Data],
        audioWAV: Data?,
        clipboard: ClipboardContext?,
        activeWindow: ActiveWindowContext?,
        memoryContext: MemoryPromptContext?
    ) -> GeminiRequest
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
        activeWindow: ActiveWindowContext?,
        memoryContext: MemoryPromptContext?
    ) -> GeminiRequest
    func buildFollowUpRequest(
        backend: APIBackend,
        previousAnswer: SuggestedAnswer,
        followUpPrompt: String,
        transcript: [TranscriptSegment],
        context: InterviewContext,
        model: GeminiModel,
        thinkingLevel: ThinkingLevel,
        includeThoughts: Bool,
        temperature: Double,
        screenJPEGs: [Data],
        clipboard: ClipboardContext?,
        activeWindow: ActiveWindowContext?,
        memoryContext: MemoryPromptContext?
    ) -> GeminiRequest
    func buildDebugRefinementRequest(
        backend: APIBackend,
        previousAnswer: SuggestedAnswer,
        followUpNote: String?,
        currentScreenJPEGs: [Data],
        transcript: [TranscriptSegment],
        context: InterviewContext,
        model: GeminiModel,
        thinkingLevel: ThinkingLevel,
        includeThoughts: Bool,
        temperature: Double,
        clipboard: ClipboardContext?,
        activeWindow: ActiveWindowContext?,
        memoryContext: MemoryPromptContext?
    ) -> GeminiRequest
    func buildSystemInstruction(
        context: InterviewContext,
        memoryContext: MemoryPromptContext?,
        preset: InterviewPresetProfile?
    ) -> String
    func buildLiveObserverSystemInstruction(
        context: InterviewContext,
        visionTriggerMode: VisionTriggerMode,
        memoryContext: MemoryPromptContext?,
        preset: InterviewPresetProfile?
    ) -> String
    func buildRequest(
        backend: APIBackend,
        question: String?,
        transcript: [TranscriptSegment],
        context: InterviewContext,
        model: GeminiModel,
        thinkingLevel: ThinkingLevel,
        includeThoughts: Bool,
        temperature: Double,
        screenJPEGs: [Data],
        audioWAV: Data?,
        clipboard: ClipboardContext?,
        activeWindow: ActiveWindowContext?,
        memoryContext: MemoryPromptContext?,
        preset: InterviewPresetProfile?,
        fallbackModelIDs: [String]?
    ) -> GeminiRequest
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
        activeWindow: ActiveWindowContext?,
        memoryContext: MemoryPromptContext?,
        preset: InterviewPresetProfile?,
        fallbackModelIDs: [String]?
    ) -> GeminiRequest
    func buildFollowUpRequest(
        backend: APIBackend,
        previousAnswer: SuggestedAnswer,
        followUpPrompt: String,
        transcript: [TranscriptSegment],
        context: InterviewContext,
        model: GeminiModel,
        thinkingLevel: ThinkingLevel,
        includeThoughts: Bool,
        temperature: Double,
        screenJPEGs: [Data],
        clipboard: ClipboardContext?,
        activeWindow: ActiveWindowContext?,
        memoryContext: MemoryPromptContext?,
        preset: InterviewPresetProfile?,
        fallbackModelIDs: [String]?
    ) -> GeminiRequest
    func buildDebugRefinementRequest(
        backend: APIBackend,
        previousAnswer: SuggestedAnswer,
        followUpNote: String?,
        currentScreenJPEGs: [Data],
        transcript: [TranscriptSegment],
        context: InterviewContext,
        model: GeminiModel,
        thinkingLevel: ThinkingLevel,
        includeThoughts: Bool,
        temperature: Double,
        clipboard: ClipboardContext?,
        activeWindow: ActiveWindowContext?,
        memoryContext: MemoryPromptContext?,
        preset: InterviewPresetProfile?,
        fallbackModelIDs: [String]?
    ) -> GeminiRequest
    func extractPrimaryCodeBlock(from markdown: String) -> String?
    func computeCodeDiff(oldCode: String, newCode: String) -> [CodeDiffLine]
    func detectLatestQuestion(from transcript: [TranscriptSegment]) -> String?
    func extractLeadWhisper(
        from markdown: String,
        mode: InterviewMode,
        preset: InterviewPresetProfile?
    ) -> AmbientWhisper?
    func containsCodeFence(_ markdown: String) -> Bool
}

public extension PromptBuilderProtocol {
    func buildSystemInstruction(
        context: InterviewContext,
        memoryContext: MemoryPromptContext?,
        preset: InterviewPresetProfile?
    ) -> String {
        let base = buildSystemInstruction(context: context, memoryContext: memoryContext)
        guard let preset else { return base }
        var extra = "\n\n### Active Interview Preset: \(preset.displayName)\n\(preset.tagline)"
        if let addendum = preset.customPromptAddendum?.trimmingCharacters(in: .whitespacesAndNewlines),
           !addendum.isEmpty {
            extra += "\n\(addendum)"
        }
        return base + extra
    }

    func buildLiveObserverSystemInstruction(
        context: InterviewContext,
        visionTriggerMode: VisionTriggerMode,
        memoryContext: MemoryPromptContext?,
        preset: InterviewPresetProfile?
    ) -> String {
        let base = buildLiveObserverSystemInstruction(
            context: context,
            visionTriggerMode: visionTriggerMode,
            memoryContext: memoryContext
        )
        guard let preset else { return base }
        return "\(base)\n\n### Active Preset Focus (\(preset.displayName))\n\(preset.observerFocusHint)"
    }

    func buildRequest(
        backend: APIBackend,
        question: String?,
        transcript: [TranscriptSegment],
        context: InterviewContext,
        model: GeminiModel,
        thinkingLevel: ThinkingLevel,
        includeThoughts: Bool,
        temperature: Double,
        screenJPEGs: [Data],
        audioWAV: Data?,
        clipboard: ClipboardContext?,
        activeWindow: ActiveWindowContext?,
        memoryContext: MemoryPromptContext?,
        preset: InterviewPresetProfile?,
        fallbackModelIDs: [String]? = nil
    ) -> GeminiRequest {
        let base = buildRequest(
            backend: backend,
            question: question,
            transcript: transcript,
            context: context,
            model: model,
            thinkingLevel: thinkingLevel,
            includeThoughts: includeThoughts,
            temperature: temperature,
            screenJPEGs: screenJPEGs,
            audioWAV: audioWAV,
            clipboard: clipboard,
            activeWindow: activeWindow,
            memoryContext: memoryContext
        )
        return Self.attachingPreset(preset, fallbackModelIDs: fallbackModelIDs, to: base)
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
        activeWindow: ActiveWindowContext?,
        memoryContext: MemoryPromptContext?,
        preset: InterviewPresetProfile?,
        fallbackModelIDs: [String]? = nil
    ) -> GeminiRequest {
        let base = buildDelegatedReasonerRequest(
            backend: backend,
            delegated: delegated,
            transcript: transcript,
            context: context,
            model: model,
            thinkingLevel: thinkingLevel,
            includeThoughts: includeThoughts,
            temperature: temperature,
            screenJPEG: screenJPEG,
            clipboard: clipboard,
            activeWindow: activeWindow,
            memoryContext: memoryContext
        )
        return Self.attachingPreset(preset, fallbackModelIDs: fallbackModelIDs, to: base)
    }

    func buildFollowUpRequest(
        backend: APIBackend,
        previousAnswer: SuggestedAnswer,
        followUpPrompt: String,
        transcript: [TranscriptSegment],
        context: InterviewContext,
        model: GeminiModel,
        thinkingLevel: ThinkingLevel,
        includeThoughts: Bool,
        temperature: Double,
        screenJPEGs: [Data],
        clipboard: ClipboardContext?,
        activeWindow: ActiveWindowContext?,
        memoryContext: MemoryPromptContext?,
        preset: InterviewPresetProfile?,
        fallbackModelIDs: [String]? = nil
    ) -> GeminiRequest {
        let base = buildFollowUpRequest(
            backend: backend,
            previousAnswer: previousAnswer,
            followUpPrompt: followUpPrompt,
            transcript: transcript,
            context: context,
            model: model,
            thinkingLevel: thinkingLevel,
            includeThoughts: includeThoughts,
            temperature: temperature,
            screenJPEGs: screenJPEGs,
            clipboard: clipboard,
            activeWindow: activeWindow,
            memoryContext: memoryContext
        )
        return Self.attachingPreset(preset, fallbackModelIDs: fallbackModelIDs, to: base)
    }

    func buildDebugRefinementRequest(
        backend: APIBackend,
        previousAnswer: SuggestedAnswer,
        followUpNote: String?,
        currentScreenJPEGs: [Data],
        transcript: [TranscriptSegment],
        context: InterviewContext,
        model: GeminiModel,
        thinkingLevel: ThinkingLevel,
        includeThoughts: Bool,
        temperature: Double,
        clipboard: ClipboardContext?,
        activeWindow: ActiveWindowContext?,
        memoryContext: MemoryPromptContext?,
        preset: InterviewPresetProfile?,
        fallbackModelIDs: [String]? = nil
    ) -> GeminiRequest {
        let base = buildDebugRefinementRequest(
            backend: backend,
            previousAnswer: previousAnswer,
            followUpNote: followUpNote,
            currentScreenJPEGs: currentScreenJPEGs,
            transcript: transcript,
            context: context,
            model: model,
            thinkingLevel: thinkingLevel,
            includeThoughts: includeThoughts,
            temperature: temperature,
            clipboard: clipboard,
            activeWindow: activeWindow,
            memoryContext: memoryContext
        )
        return Self.attachingPreset(preset, fallbackModelIDs: fallbackModelIDs, to: base)
    }

    private static func attachingPreset(
        _ preset: InterviewPresetProfile?,
        fallbackModelIDs: [String]?,
        to request: GeminiRequest
    ) -> GeminiRequest {
        var updatedSystem = request.systemInstruction
        if let preset {
            var block = "### Active Interview Preset: \(preset.displayName)\n\(preset.tagline)"
            if let addendum = preset.customPromptAddendum?.trimmingCharacters(in: .whitespacesAndNewlines),
               !addendum.isEmpty {
                block += "\n\(addendum)"
            }
            if let existing = updatedSystem, !existing.isEmpty {
                updatedSystem = "\(existing)\n\n\(block)"
            } else {
                updatedSystem = block
            }
        }
        return GeminiRequest(
            backend: request.backend,
            modelID: request.modelID,
            systemInstruction: updatedSystem,
            messages: request.messages,
            temperature: request.temperature,
            maxOutputTokens: request.maxOutputTokens,
            thinkingLevel: request.thinkingLevel,
            includeThoughts: request.includeThoughts,
            responseMimeType: request.responseMimeType,
            responseJsonSchema: request.responseJsonSchema,
            fallbackModelIDs: fallbackModelIDs ?? request.fallbackModelIDs
        )
    }
    func buildSystemInstruction(
        context: InterviewContext,
        memoryContext: MemoryPromptContext?
    ) -> String {
        let base = buildSystemInstruction(context: context)
        guard let block = memoryContext?.reasonerBlock.trimmingCharacters(in: .whitespacesAndNewlines),
              !block.isEmpty else {
            return base
        }
        return "\(base)\n\n### Interview Memory Context\n\(block)"
    }

    func buildLiveObserverSystemInstruction(
        context: InterviewContext,
        visionTriggerMode: VisionTriggerMode,
        memoryContext: MemoryPromptContext?
    ) -> String {
        let base = buildLiveObserverSystemInstruction(
            context: context,
            visionTriggerMode: visionTriggerMode
        )
        guard let digest = memoryContext?.observerDigest.trimmingCharacters(in: .whitespacesAndNewlines),
              !digest.isEmpty else {
            return base
        }
        return "\(base)\n\n### Compact Memory Digest\n\(digest)"
    }

    func buildRequest(
        backend: APIBackend,
        question: String?,
        transcript: [TranscriptSegment],
        context: InterviewContext,
        model: GeminiModel,
        thinkingLevel: ThinkingLevel,
        includeThoughts: Bool,
        temperature: Double,
        screenJPEGs: [Data],
        audioWAV: Data?,
        clipboard: ClipboardContext?,
        activeWindow: ActiveWindowContext?,
        memoryContext: MemoryPromptContext?
    ) -> GeminiRequest {
        let base = buildRequest(
            backend: backend,
            question: question,
            transcript: transcript,
            context: context,
            model: model,
            thinkingLevel: thinkingLevel,
            includeThoughts: includeThoughts,
            temperature: temperature,
            screenJPEGs: screenJPEGs,
            audioWAV: audioWAV,
            clipboard: clipboard,
            activeWindow: activeWindow
        )
        return Self.attachingMemoryBlock(memoryContext?.reasonerBlock, to: base)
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
        activeWindow: ActiveWindowContext?,
        memoryContext: MemoryPromptContext?
    ) -> GeminiRequest {
        let base = buildDelegatedReasonerRequest(
            backend: backend,
            delegated: delegated,
            transcript: transcript,
            context: context,
            model: model,
            thinkingLevel: thinkingLevel,
            includeThoughts: includeThoughts,
            temperature: temperature,
            screenJPEG: screenJPEG,
            clipboard: clipboard,
            activeWindow: activeWindow
        )
        return Self.attachingMemoryBlock(memoryContext?.reasonerBlock, to: base)
    }

    func buildFollowUpRequest(
        backend: APIBackend,
        previousAnswer: SuggestedAnswer,
        followUpPrompt: String,
        transcript: [TranscriptSegment],
        context: InterviewContext,
        model: GeminiModel,
        thinkingLevel: ThinkingLevel,
        includeThoughts: Bool,
        temperature: Double,
        screenJPEGs: [Data],
        clipboard: ClipboardContext?,
        activeWindow: ActiveWindowContext?,
        memoryContext: MemoryPromptContext?
    ) -> GeminiRequest {
        let base = buildFollowUpRequest(
            backend: backend,
            previousAnswer: previousAnswer,
            followUpPrompt: followUpPrompt,
            transcript: transcript,
            context: context,
            model: model,
            thinkingLevel: thinkingLevel,
            includeThoughts: includeThoughts,
            temperature: temperature,
            screenJPEGs: screenJPEGs,
            clipboard: clipboard,
            activeWindow: activeWindow
        )
        return Self.attachingMemoryBlock(memoryContext?.reasonerBlock, to: base)
    }

    func buildDebugRefinementRequest(
        backend: APIBackend,
        previousAnswer: SuggestedAnswer,
        followUpNote: String?,
        currentScreenJPEGs: [Data],
        transcript: [TranscriptSegment],
        context: InterviewContext,
        model: GeminiModel,
        thinkingLevel: ThinkingLevel,
        includeThoughts: Bool,
        temperature: Double,
        clipboard: ClipboardContext?,
        activeWindow: ActiveWindowContext?,
        memoryContext: MemoryPromptContext?
    ) -> GeminiRequest {
        let base = buildDebugRefinementRequest(
            backend: backend,
            previousAnswer: previousAnswer,
            followUpNote: followUpNote,
            currentScreenJPEGs: currentScreenJPEGs,
            transcript: transcript,
            context: context,
            model: model,
            thinkingLevel: thinkingLevel,
            includeThoughts: includeThoughts,
            temperature: temperature,
            clipboard: clipboard,
            activeWindow: activeWindow
        )
        return Self.attachingMemoryBlock(memoryContext?.reasonerBlock, to: base)
    }

    private static func attachingMemoryBlock(
        _ memoryBlock: String?,
        to request: GeminiRequest
    ) -> GeminiRequest {
        guard let block = memoryBlock?.trimmingCharacters(in: .whitespacesAndNewlines),
              !block.isEmpty else {
            return request
        }
        let updatedSystem: String
        if let existing = request.systemInstruction, !existing.isEmpty {
            updatedSystem = "\(existing)\n\n### Interview Memory Context\n\(block)"
        } else {
            updatedSystem = "### Interview Memory Context\n\(block)"
        }
        return GeminiRequest(
            backend: request.backend,
            modelID: request.modelID,
            systemInstruction: updatedSystem,
            messages: request.messages,
            temperature: request.temperature,
            maxOutputTokens: request.maxOutputTokens,
            thinkingLevel: request.thinkingLevel,
            includeThoughts: request.includeThoughts,
            responseMimeType: request.responseMimeType,
            responseJsonSchema: request.responseJsonSchema
        )
    }
    func buildRequest(
        backend: APIBackend,
        question: String?,
        transcript: [TranscriptSegment],
        context: InterviewContext,
        model: GeminiModel,
        thinkingLevel: ThinkingLevel,
        includeThoughts: Bool,
        temperature: Double,
        screenJPEGs: [Data],
        audioWAV: Data?,
        clipboard: ClipboardContext?,
        activeWindow: ActiveWindowContext?
    ) -> GeminiRequest {
        let base = buildRequest(
            backend: backend,
            question: question,
            transcript: transcript,
            context: context,
            model: model,
            thinkingLevel: thinkingLevel,
            includeThoughts: includeThoughts,
            temperature: temperature,
            screenJPEG: screenJPEGs.first,
            audioWAV: audioWAV,
            clipboard: clipboard,
            activeWindow: activeWindow
        )
        guard screenJPEGs.count > 1, var firstMessage = base.messages.first else {
            return base
        }
        let extraAttachments = screenJPEGs.dropFirst().map { InlineMediaPart.jpeg($0) }
        firstMessage = GeminiMessage(
            role: firstMessage.role,
            text: firstMessage.text,
            attachments: firstMessage.attachments + extraAttachments
        )
        var updatedMessages = base.messages
        updatedMessages[0] = firstMessage
        return GeminiRequest(
            backend: base.backend,
            modelID: base.modelID,
            systemInstruction: base.systemInstruction,
            messages: updatedMessages,
            temperature: base.temperature,
            maxOutputTokens: base.maxOutputTokens,
            thinkingLevel: base.thinkingLevel,
            includeThoughts: base.includeThoughts,
            responseMimeType: base.responseMimeType,
            responseJsonSchema: base.responseJsonSchema
        )
    }

    func buildFollowUpRequest(
        backend: APIBackend,
        previousAnswer: SuggestedAnswer,
        followUpPrompt: String,
        transcript: [TranscriptSegment],
        context: InterviewContext,
        model: GeminiModel,
        thinkingLevel: ThinkingLevel,
        includeThoughts: Bool,
        temperature: Double,
        screenJPEGs: [Data],
        clipboard: ClipboardContext?,
        activeWindow: ActiveWindowContext?
    ) -> GeminiRequest {
        let combinedQuestion = """
        Follow-up request: \(followUpPrompt)

        Previous question: \(previousAnswer.question)
        Previous suggested answer:
        \(previousAnswer.answerText)
        """
        return buildRequest(
            backend: backend,
            question: combinedQuestion,
            transcript: transcript,
            context: context,
            model: model,
            thinkingLevel: thinkingLevel,
            includeThoughts: includeThoughts,
            temperature: temperature,
            screenJPEGs: screenJPEGs,
            audioWAV: nil,
            clipboard: clipboard,
            activeWindow: activeWindow
        )
    }

    func buildDebugRefinementRequest(
        backend: APIBackend,
        previousAnswer: SuggestedAnswer,
        followUpNote: String?,
        currentScreenJPEGs: [Data],
        transcript: [TranscriptSegment],
        context: InterviewContext,
        model: GeminiModel,
        thinkingLevel: ThinkingLevel,
        includeThoughts: Bool,
        temperature: Double,
        clipboard: ClipboardContext?,
        activeWindow: ActiveWindowContext?
    ) -> GeminiRequest {
        let note = followUpNote?.trimmingCharacters(in: .whitespacesAndNewlines)
        let prompt = (note?.isEmpty == false ? note! : RefinementPreset.debugScreen.promptText)
        return buildFollowUpRequest(
            backend: backend,
            previousAnswer: previousAnswer,
            followUpPrompt: prompt,
            transcript: transcript,
            context: context,
            model: model,
            thinkingLevel: thinkingLevel,
            includeThoughts: includeThoughts,
            temperature: temperature,
            screenJPEGs: currentScreenJPEGs,
            clipboard: clipboard,
            activeWindow: activeWindow
        )
    }

    func extractPrimaryCodeBlock(from markdown: String) -> String? {
        let lines = markdown.components(separatedBy: .newlines)
        var inFence = false
        var current: [String] = []
        var best: String?

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if inFence {
                    let block = current.joined(separator: "\n")
                    if !block.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       block.count > (best?.count ?? -1) {
                        best = block
                    }
                    current.removeAll(keepingCapacity: true)
                    inFence = false
                } else {
                    inFence = true
                    current.removeAll(keepingCapacity: true)
                }
            } else if inFence {
                current.append(line)
            }
        }
        return best
    }

    func computeCodeDiff(oldCode: String, newCode: String) -> [CodeDiffLine] {
        let oldLines = oldCode.isEmpty ? [] : oldCode.components(separatedBy: .newlines)
        let newLines = newCode.isEmpty ? [] : newCode.components(separatedBy: .newlines)
        var result: [CodeDiffLine] = []
        var nextID = 0
        let diff = newLines.difference(from: oldLines)
        var removedIndices = Set<Int>()
        var insertionsByOffset: [Int: [(Int, String)]] = [:]

        for change in diff {
            switch change {
            case .remove(let offset, _, _):
                removedIndices.insert(offset)
            case .insert(let offset, let element, _):
                insertionsByOffset[offset, default: []].append((offset, element))
            }
        }

        var oldIdx = 0
        var newIdx = 0
        while oldIdx < oldLines.count || newIdx < newLines.count {
            if oldIdx < oldLines.count && removedIndices.contains(oldIdx) {
                result.append(
                    CodeDiffLine(
                        id: nextID,
                        kind: .removed,
                        text: oldLines[oldIdx],
                        oldLineNumber: oldIdx + 1,
                        newLineNumber: nil
                    )
                )
                nextID += 1
                oldIdx += 1
            } else if let inserted = insertionsByOffset[newIdx], !inserted.isEmpty {
                for (_, text) in inserted {
                    result.append(
                        CodeDiffLine(
                            id: nextID,
                            kind: .added,
                            text: text,
                            oldLineNumber: nil,
                            newLineNumber: newIdx + 1
                        )
                    )
                    nextID += 1
                    newIdx += 1
                }
            } else if oldIdx < oldLines.count && newIdx < newLines.count {
                result.append(
                    CodeDiffLine(
                        id: nextID,
                        kind: .unchanged,
                        text: newLines[newIdx],
                        oldLineNumber: oldIdx + 1,
                        newLineNumber: newIdx + 1
                    )
                )
                nextID += 1
                oldIdx += 1
                newIdx += 1
            } else if newIdx < newLines.count {
                result.append(
                    CodeDiffLine(
                        id: nextID,
                        kind: .added,
                        text: newLines[newIdx],
                        oldLineNumber: nil,
                        newLineNumber: newIdx + 1
                    )
                )
                nextID += 1
                newIdx += 1
            } else {
                break
            }
        }
        return result
    }

    func containsCodeFence(_ markdown: String) -> Bool {
        PromptBuilder().containsCodeFence(markdown)
    }

    func extractLeadWhisper(
        from markdown: String,
        mode: InterviewMode,
        preset: InterviewPresetProfile?
    ) -> AmbientWhisper? {
        PromptBuilder().extractLeadWhisper(from: markdown, mode: mode, preset: preset)
    }
}

// MARK: - Core Service Bundle & Factory

public struct CoreServiceBundle: Sendable {
    public let geminiClient: any GeminiClientProtocol
    public let liveClient: any GeminiLiveClientProtocol
    public let secretStore: any SecretStoreProtocol
    public let settingsStore: any SettingsStoreProtocol
    public let promptBuilder: any PromptBuilderProtocol
    public let memoryStore: any MemoryStoreProtocol
    public let memoryBudgeter: any MemoryBudgeterProtocol
    public let memoryOrchestrator: any MemoryOrchestratorProtocol

    public init(
        geminiClient: any GeminiClientProtocol,
        liveClient: any GeminiLiveClientProtocol,
        secretStore: any SecretStoreProtocol,
        settingsStore: any SettingsStoreProtocol,
        promptBuilder: any PromptBuilderProtocol,
        memoryStore: any MemoryStoreProtocol = BootstrapMemoryStore(),
        memoryBudgeter: any MemoryBudgeterProtocol = BootstrapMemoryBudgeter(),
        memoryOrchestrator: any MemoryOrchestratorProtocol = BootstrapMemoryOrchestrator()
    ) {
        self.geminiClient = geminiClient
        self.liveClient = liveClient
        self.secretStore = secretStore
        self.settingsStore = settingsStore
        self.promptBuilder = promptBuilder
        self.memoryStore = memoryStore
        self.memoryBudgeter = memoryBudgeter
        self.memoryOrchestrator = memoryOrchestrator
    }
}
