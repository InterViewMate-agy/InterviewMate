import Foundation

/// Native `URLSession` client for Gemini REST and SSE (`v1beta` AI Studio & opt-in Vertex Express).
/// Compiler-verified `Sendable`, authenticates strictly via `x-goog-api-key` header,
/// uses an ephemeral `URLSession` by default (zero persistent cache/cookies),
/// validates model IDs against path traversal, redacts API keys from all errors,
/// and supports jittered pre-first-output Reasoner failover with pre-encoded payloads.
public final class GeminiAPIClient: GeminiClientProtocol, Sendable {
    private static let reasonerExcludedSubstrings: [String] = [
        "-tts",
        "-image",
        "-transcribe",
        "embedding",
        "imagen",
        "veo",
    ]

    private static let liveObserverExcludedSubstrings: [String] = [
        "-translate",
        "-transcribe",
        "robotics",
    ]

    private static let maxModelPages = 20
    public static let maxFailoverDelayNanoseconds: UInt64 = 10_000_000_000 // 10s
    public static let defaultFailoverBaseDelayNanoseconds: UInt64 = 150_000_000 // 150ms

    public static func makeDefaultSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        JSONDecoder()
    }

    private let session: URLSession
    private let enableFailover: Bool
    private let failoverBaseDelayNanoseconds: UInt64

    public init(
        session: URLSession = GeminiAPIClient.makeDefaultSession(),
        enableFailover: Bool = true,
        failoverBaseDelayNanoseconds: UInt64 = GeminiAPIClient.defaultFailoverBaseDelayNanoseconds
    ) {
        self.session = session
        self.enableFailover = enableFailover
        self.failoverBaseDelayNanoseconds = min(failoverBaseDelayNanoseconds, Self.maxFailoverDelayNanoseconds)
    }

    // MARK: - Model Discovery

    public func listModels(apiKey: String, backend: APIBackend = .geminiDeveloper) async throws -> [GeminiModel] {
        let key = try validatedAPIKey(apiKey)
        let decoder = Self.makeDecoder()

        var discoveredItems: [APIModelItem] = []
        var nextPageToken: String?
        var seenTokens: Set<String> = []

        for _ in 0..<Self.maxModelPages {
            let url = try buildListModelsURL(backend: backend, pageToken: nextPageToken)
            var urlRequest = URLRequest(url: url)
            urlRequest.httpMethod = "GET"
            urlRequest.cachePolicy = .reloadIgnoringLocalCacheData
            urlRequest.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            urlRequest.setValue("application/json", forHTTPHeaderField: "Accept")

            let (data, response) = try await performDataRequest(urlRequest, apiKey: key)
            try validateHTTPResponse(response, bodyData: data, apiKey: key)

            let decoded: APIModelListResponse
            do {
                decoded = try decoder.decode(APIModelListResponse.self, from: data)
            } catch {
                throw GeminiClientError.decodingError(
                    SecretRedactor.redact("Invalid /models JSON: \(error.localizedDescription)", apiKey: key)
                )
            }

            if let models = decoded.models {
                discoveredItems.append(contentsOf: models)
            }

            guard let token = decoded.nextPageToken?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !token.isEmpty,
                  seenTokens.insert(token).inserted else {
                break
            }
            nextPageToken = token
        }

        return Self.mergeModels(discovered: discoveredItems)
    }

    // MARK: - Unary Generate Content

    public func generateContent(_ request: GeminiRequest, apiKey: String) async throws -> GeminiResponse {
        let key = try validatedAPIKey(apiKey)
        let normalizedModelID = try Self.validateModelID(request.modelID)

        if Self.shouldUseInteractionsAPI(for: request, normalizedModelID: normalizedModelID) {
            return try await performUnaryInteraction(
                request,
                normalizedModelID: normalizedModelID,
                apiKey: key
            )
        }

        let urlRequest = try buildGenerateURLRequest(request, apiKey: key, streaming: false)

        let (data, response) = try await performDataRequest(urlRequest, apiKey: key)
        try validateHTTPResponse(response, bodyData: data, apiKey: key)

        let chunk = try decodeGenerateContentChunk(from: data, apiKey: key)
        return GeminiResponse(
            text: chunk.textDelta,
            thoughts: chunk.thoughtDelta,
            finishReason: chunk.finishReason,
            usage: chunk.usage,
            modelVersion: chunk.modelVersion,
            interactionID: chunk.interactionID
        )
    }

    private func performUnaryInteraction(
        _ request: GeminiRequest,
        normalizedModelID: String,
        apiKey: String
    ) async throws -> GeminiResponse {
        do {
            let urlRequest = try buildInteractionsURLRequest(
                request,
                normalizedModelID: normalizedModelID,
                previousInteractionID: request.previousInteractionID,
                apiKey: apiKey,
                streaming: false
            )
            let (data, response) = try await performDataRequest(urlRequest, apiKey: apiKey)
            try validateHTTPResponse(response, bodyData: data, apiKey: apiKey)
            return try decodeUnaryInteractionResponse(from: data, apiKey: apiKey)
        } catch let error as GeminiClientError where request.previousInteractionID != nil && Self.isRecoverableInteractionAnchorError(error) {
            // Stale/expired `previous_interaction_id`: retry once cleanly without the anchor so full messages are sent.
            let urlRequest = try buildInteractionsURLRequest(
                request,
                normalizedModelID: normalizedModelID,
                previousInteractionID: nil,
                apiKey: apiKey,
                streaming: false
            )
            let (data, response) = try await performDataRequest(urlRequest, apiKey: apiKey)
            try validateHTTPResponse(response, bodyData: data, apiKey: apiKey)
            return try decodeUnaryInteractionResponse(from: data, apiKey: apiKey)
        }
    }

    // MARK: - Streaming Generate Content (SSE) with Pre-First-Output Failover

    public func streamGenerateContent(
        _ request: GeminiRequest,
        apiKey: String
    ) -> AsyncThrowingStream<GeminiStreamChunk, Error> {
        AsyncThrowingStream { continuation in
            let streamTask = Task {
                var resolvedKey = apiKey
                do {
                    let key = try self.validatedAPIKey(apiKey)
                    resolvedKey = key
                    let primaryModelID = try Self.validateModelID(request.modelID)

                    // Pre-encode heavy contents (Base64 attachments) & JSON schema ONCE outside the failover loop.
                    let prepared = try self.prepareRequestComponents(request, apiKey: key)

                    let candidateModels = Self.resolveCandidateModels(
                        primaryModelID: primaryModelID,
                        requestedFallbacks: request.fallbackModelIDs,
                        enableFailover: self.enableFailover
                    )

                    var hasEmittedAnyOutput = false

                    for (attemptIndex, candidateModelID) in candidateModels.enumerated() {
                        if Task.isCancelled {
                            throw GeminiClientError.cancelled
                        }

                        if attemptIndex > 0, self.failoverBaseDelayNanoseconds > 0 {
                            let shift = UInt64(min(attemptIndex - 1, 4))
                            let (scaled, overflow) = self.failoverBaseDelayNanoseconds.multipliedReportingOverflow(by: 1 << shift)
                            let capped = overflow ? Self.maxFailoverDelayNanoseconds : min(scaled, Self.maxFailoverDelayNanoseconds)
                            if capped > 0 {
                                let jittered = UInt64.random(in: (capped / 2)...capped)
                                try await Task.sleep(nanoseconds: jittered)
                            }
                        }

                        let isFallbackAttempt = attemptIndex > 0
                        let hasMoreFallbacks = attemptIndex + 1 < candidateModels.count

                        do {
                            // Use Gemini 4 `/v1beta/interactions?alt=sse` on the primary attempt for true
                            // server-side KV-cache prefix affinity; failover attempts always use stateless
                            // `:streamGenerateContent?alt=sse` with full messages so anchors never cross models.
                            if !isFallbackAttempt,
                               Self.shouldUseInteractionsAPI(for: request, normalizedModelID: candidateModelID) {
                                let handled = try await self.streamInteractionsPrimaryAttempt(
                                    request: request,
                                    normalizedModelID: candidateModelID,
                                    apiKey: key,
                                    hasEmittedAnyOutput: &hasEmittedAnyOutput,
                                    continuation: continuation
                                )
                                if handled {
                                    continuation.finish()
                                    return
                                }
                            }

                            let urlRequest = try self.buildGenerateURLRequest(
                                prepared: prepared,
                                backend: request.backend,
                                modelID: candidateModelID,
                                thinkingLevel: request.thinkingLevel,
                                includeThoughts: request.includeThoughts,
                                apiKey: key,
                                streaming: true
                            )
                            try await self.executeStandardSSEStream(
                                urlRequest: urlRequest,
                                fallbackModelID: isFallbackAttempt ? candidateModelID : nil,
                                apiKey: key,
                                hasEmittedAnyOutput: &hasEmittedAnyOutput,
                                continuation: continuation
                            )

                            continuation.finish()
                            return
                        } catch {
                            let clientError = Self.normalizeStreamError(error, apiKey: key)
                            if !hasEmittedAnyOutput,
                               hasMoreFallbacks,
                               !Task.isCancelled,
                               Self.isFailoverEligible(clientError) {
                                continue
                            }
                            throw clientError
                        }
                    }

                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: GeminiClientError.cancelled)
                } catch let error as GeminiClientError {
                    continuation.finish(throwing: error)
                } catch let urlError as URLError where urlError.code == .cancelled {
                    continuation.finish(throwing: GeminiClientError.cancelled)
                } catch {
                    continuation.finish(
                        throwing: GeminiClientError.networkError(
                            SecretRedactor.redact(error.localizedDescription, apiKey: resolvedKey)
                        )
                    )
                }
            }

            continuation.onTermination = { _ in
                streamTask.cancel()
            }
        }
    }

    private func executeStandardSSEStream(
        urlRequest: URLRequest,
        fallbackModelID: String?,
        apiKey: String,
        hasEmittedAnyOutput: inout Bool,
        continuation: AsyncThrowingStream<GeminiStreamChunk, Error>.Continuation
    ) async throws {
        let (bytes, response) = try await performBytesRequest(urlRequest, apiKey: apiKey)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw GeminiClientError.networkError("Non-HTTP response from Gemini endpoint.")
        }

        // CRITICAL: Validate HTTP status code BEFORE streaming SSE events.
        if !(200...299).contains(httpResponse.statusCode) {
            var errorBody = Data()
            for try await byte in bytes {
                errorBody.append(byte)
                if errorBody.count >= 65_536 {
                    break
                }
            }
            throw decodeAPIError(
                statusCode: httpResponse.statusCode,
                bodyData: errorBody,
                apiKey: apiKey
            )
        }

        var parser = SSELineParser()
        for try await byte in bytes {
            if Task.isCancelled {
                throw GeminiClientError.cancelled
            }
            if let payload = parser.append(byte: byte) {
                let emittedOutput = try yieldSSEPayload(
                    payload,
                    fallbackModelID: fallbackModelID,
                    apiKey: apiKey,
                    to: continuation
                )
                if emittedOutput {
                    hasEmittedAnyOutput = true
                }
            }
        }

        for payload in parser.finish() {
            let emittedOutput = try yieldSSEPayload(
                payload,
                fallbackModelID: fallbackModelID,
                apiKey: apiKey,
                to: continuation
            )
            if emittedOutput {
                hasEmittedAnyOutput = true
            }
        }
    }

    /// Streams the primary attempt through `/v1beta/interactions?alt=sse`.
    /// Returns `true` when completed, or `false` if Interactions is unsupported for this model
    /// before any output was emitted (allowing transparent same-model fallback to `:streamGenerateContent`).
    private func streamInteractionsPrimaryAttempt(
        request: GeminiRequest,
        normalizedModelID: String,
        apiKey: String,
        hasEmittedAnyOutput: inout Bool,
        continuation: AsyncThrowingStream<GeminiStreamChunk, Error>.Continuation
    ) async throws -> Bool {
        let initialAnchor = request.previousInteractionID
        do {
            try await executeInteractionsSSEStream(
                request: request,
                normalizedModelID: normalizedModelID,
                previousInteractionID: initialAnchor,
                apiKey: apiKey,
                hasEmittedAnyOutput: &hasEmittedAnyOutput,
                continuation: continuation
            )
            return true
        } catch {
            let clientError = Self.normalizeStreamError(error, apiKey: apiKey)
            guard !hasEmittedAnyOutput, !Task.isCancelled else {
                throw clientError
            }

            // 1. Expired/stale `previous_interaction_id`: retry once on Interactions WITHOUT the anchor (full messages).
            if initialAnchor != nil && Self.isRecoverableInteractionAnchorError(clientError) {
                do {
                    try await executeInteractionsSSEStream(
                        request: request,
                        normalizedModelID: normalizedModelID,
                        previousInteractionID: nil,
                        apiKey: apiKey,
                        hasEmittedAnyOutput: &hasEmittedAnyOutput,
                        continuation: continuation
                    )
                    return true
                } catch {
                    let retryError = Self.normalizeStreamError(error, apiKey: apiKey)
                    if !hasEmittedAnyOutput, !Task.isCancelled, Self.isInteractionsEndpointFallbackError(retryError) {
                        return false
                    }
                    throw retryError
                }
            }

            // 2. Model or key rejects `/v1beta/interactions` (400/404/501): fall back transparently to `:streamGenerateContent`.
            if Self.isInteractionsEndpointFallbackError(clientError) {
                return false
            }

            throw clientError
        }
    }

    private func executeInteractionsSSEStream(
        request: GeminiRequest,
        normalizedModelID: String,
        previousInteractionID: String?,
        apiKey: String,
        hasEmittedAnyOutput: inout Bool,
        continuation: AsyncThrowingStream<GeminiStreamChunk, Error>.Continuation
    ) async throws {
        let urlRequest = try buildInteractionsURLRequest(
            request,
            normalizedModelID: normalizedModelID,
            previousInteractionID: previousInteractionID,
            apiKey: apiKey,
            streaming: true
        )
        let (bytes, response) = try await performBytesRequest(urlRequest, apiKey: apiKey)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw GeminiClientError.networkError("Non-HTTP response from Gemini Interactions endpoint.")
        }

        if !(200...299).contains(httpResponse.statusCode) {
            var errorBody = Data()
            for try await byte in bytes {
                errorBody.append(byte)
                if errorBody.count >= 65_536 {
                    break
                }
            }
            throw decodeAPIError(
                statusCode: httpResponse.statusCode,
                bodyData: errorBody,
                apiKey: apiKey
            )
        }

        var parser = SSELineParser()
        var streamState = InteractionsStreamState()

        for try await byte in bytes {
            if Task.isCancelled {
                throw GeminiClientError.cancelled
            }
            if let payload = parser.append(byte: byte) {
                let emitted = try yieldInteractionsSSEPayload(
                    payload,
                    state: &streamState,
                    apiKey: apiKey,
                    to: continuation
                )
                if emitted {
                    hasEmittedAnyOutput = true
                }
            }
        }

        for payload in parser.finish() {
            let emitted = try yieldInteractionsSSEPayload(
                payload,
                state: &streamState,
                apiKey: apiKey,
                to: continuation
            )
            if emitted {
                hasEmittedAnyOutput = true
            }
        }
    }

    static func shouldUseInteractionsAPI(
        for request: GeminiRequest,
        normalizedModelID: String
    ) -> Bool {
        guard request.backend == .geminiDeveloper,
              request.preferInteractionsAPI,
              request.responseJsonSchema == nil,
              request.responseMimeType == nil,
              GeminiModel.isSupportedGemini4OrNewer(normalizedModelID) else {
            return false
        }
        return true
    }

    private static func isRecoverableInteractionAnchorError(_ error: GeminiClientError) -> Bool {
        switch error {
        case .httpError(let statusCode, _, _):
            return statusCode == 400 || statusCode == 404 || statusCode == 410
        default:
            return false
        }
    }

    private static func isInteractionsEndpointFallbackError(_ error: GeminiClientError) -> Bool {
        switch error {
        case .httpError(let statusCode, _, _):
            return statusCode == 400 || statusCode == 404 || statusCode == 501
        default:
            return false
        }
    }

    func buildInteractionsURLRequest(
        _ request: GeminiRequest,
        normalizedModelID: String? = nil,
        previousInteractionID: String? = nil,
        apiKey: String,
        streaming: Bool
    ) throws -> URLRequest {
        let modelID: String
        if let normalizedModelID {
            modelID = try Self.validateModelID(normalizedModelID)
        } else {
            modelID = try Self.validateModelID(request.modelID)
        }

        let baseURLString = "\(request.backend.restBaseURLString)/interactions"
        guard var components = URLComponents(string: baseURLString) else {
            throw GeminiClientError.invalidURL
        }
        if streaming {
            components.queryItems = [URLQueryItem(name: "alt", value: "sse")]
        }
        guard let url = components.url else {
            throw GeminiClientError.invalidURL
        }

        let trimmedAnchor = previousInteractionID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveAnchor = (trimmedAnchor?.isEmpty == false) ? trimmedAnchor : nil

        let trimmedSystem = request.systemInstruction?.trimmingCharacters(in: .whitespacesAndNewlines)
        let systemInstruction = (trimmedSystem?.isEmpty == false) ? trimmedSystem : nil

        let inputParts = Self.encodeInteractionsInputParts(
            messages: request.messages,
            hasServerAnchoredHistory: effectiveAnchor != nil && request.historyAnchoredByPreviousInteraction
        )

        let resolvedThinkingLevel = request.thinkingLevel.resolvedAPILevel(for: modelID)?.lowercased()
        let thinkingSummaries: String? = (resolvedThinkingLevel != nil && request.includeThoughts) ? "auto" : nil
        let safeTemperature: Double? = (request.temperature?.isFinite == true)
            ? min(max(request.temperature!, 0.0), 2.0)
            : nil

        let generationConfig: InteractionsGenerationConfig?
        if safeTemperature != nil
            || request.maxOutputTokens != nil
            || resolvedThinkingLevel != nil
            || thinkingSummaries != nil {
            generationConfig = InteractionsGenerationConfig(
                temperature: safeTemperature,
                maxOutputTokens: request.maxOutputTokens,
                thinkingLevel: resolvedThinkingLevel,
                thinkingSummaries: thinkingSummaries
            )
        } else {
            generationConfig = nil
        }

        let payload = InteractionsAPIRequest(
            model: modelID,
            previousInteractionID: effectiveAnchor,
            systemInstruction: systemInstruction,
            input: inputParts,
            generationConfig: generationConfig,
            stream: streaming ? true : nil
        )

        let bodyData: Data
        do {
            bodyData = try Self.makeEncoder().encode(payload)
        } catch {
            throw GeminiClientError.decodingError(
                SecretRedactor.redact("Failed to encode Gemini Interactions request: \(error.localizedDescription)", apiKey: apiKey)
            )
        }

        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "POST"
        urlRequest.httpBody = bodyData
        urlRequest.cachePolicy = .reloadIgnoringLocalCacheData
        urlRequest.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue(
            streaming ? "text/event-stream" : "application/json",
            forHTTPHeaderField: "Accept"
        )
        return urlRequest
    }

    private static func encodeInteractionsInputParts(
        messages: [GeminiMessage],
        hasServerAnchoredHistory: Bool
    ) -> [InteractionInputPart] {
        let selectedMessages: [GeminiMessage]
        if hasServerAnchoredHistory, messages.count > 1, let last = messages.last {
            selectedMessages = [last]
        } else {
            selectedMessages = messages
        }

        var parts: [InteractionInputPart] = []
        let includeRoleLabels = selectedMessages.count > 1

        for message in selectedMessages {
            if let text = message.text, !text.isEmpty {
                let formatted: String
                if includeRoleLabels {
                    let roleHeader = (message.role == .model) ? "[Previous Assistant Answer]" : "[User]"
                    formatted = "\(roleHeader)\n\(text)"
                } else {
                    formatted = text
                }
                parts.append(.text(formatted))
            }
            for attachment in message.attachments {
                let lowerMime = attachment.mimeType.lowercased()
                let encodedData = attachment.data.base64EncodedString()
                if lowerMime.hasPrefix("image/") {
                    parts.append(.image(data: encodedData, mimeType: attachment.mimeType))
                } else if lowerMime.hasPrefix("audio/") {
                    parts.append(.audio(data: encodedData, mimeType: attachment.mimeType))
                } else {
                    parts.append(.document(data: encodedData, mimeType: attachment.mimeType))
                }
            }
        }

        if parts.isEmpty {
            parts.append(.text("Continue."))
        }
        return parts
    }

    // MARK: - Request Construction (Internal for Testing)

    func buildGenerateURLRequest(
        _ request: GeminiRequest,
        apiKey: String,
        streaming: Bool
    ) throws -> URLRequest {
        let prepared = try prepareRequestComponents(request, apiKey: apiKey)
        return try buildGenerateURLRequest(
            prepared: prepared,
            backend: request.backend,
            modelID: request.modelID,
            thinkingLevel: request.thinkingLevel,
            includeThoughts: request.includeThoughts,
            apiKey: apiKey,
            streaming: streaming
        )
    }

    func buildRequestBody(_ request: GeminiRequest, normalizedModelID: String? = nil) throws -> Data {
        let modelID: String
        if let normalizedModelID {
            modelID = try Self.validateModelID(normalizedModelID)
        } else {
            modelID = try Self.validateModelID(request.modelID)
        }
        let prepared = try prepareRequestComponents(request, apiKey: "")
        return try encodePreparedBody(
            prepared,
            normalizedModelID: modelID,
            thinkingLevel: request.thinkingLevel,
            includeThoughts: request.includeThoughts,
            apiKey: ""
        )
    }

    private func buildGenerateURLRequest(
        prepared: PreparedRequestComponents,
        backend: APIBackend,
        modelID: String,
        thinkingLevel: ThinkingLevel,
        includeThoughts: Bool,
        apiKey: String,
        streaming: Bool
    ) throws -> URLRequest {
        let normalizedModelID = try Self.validateModelID(modelID)
        guard let encodedModel = normalizedModelID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            throw GeminiClientError.invalidURL
        }

        let action = streaming ? ":streamGenerateContent" : ":generateContent"
        let baseURLString = "\(backend.restBaseURLString)/models/\(encodedModel)\(action)"
        guard var components = URLComponents(string: baseURLString) else {
            throw GeminiClientError.invalidURL
        }
        if streaming {
            components.queryItems = [URLQueryItem(name: "alt", value: "sse")]
        }
        guard let url = components.url else {
            throw GeminiClientError.invalidURL
        }

        let bodyData = try encodePreparedBody(
            prepared,
            normalizedModelID: normalizedModelID,
            thinkingLevel: thinkingLevel,
            includeThoughts: includeThoughts,
            apiKey: apiKey
        )

        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "POST"
        urlRequest.httpBody = bodyData
        urlRequest.cachePolicy = .reloadIgnoringLocalCacheData
        urlRequest.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue(
            streaming ? "text/event-stream" : "application/json",
            forHTTPHeaderField: "Accept"
        )
        return urlRequest
    }

    private func prepareRequestComponents(
        _ request: GeminiRequest,
        apiKey: String
    ) throws -> PreparedRequestComponents {
        let systemInstruction: RequestSystemInstruction?
        if let rawSystem = request.systemInstruction?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawSystem.isEmpty {
            systemInstruction = RequestSystemInstruction(parts: [RequestTextPart(text: rawSystem)])
        } else {
            systemInstruction = nil
        }

        let contents: [RequestContent] = request.messages.compactMap { message in
            var parts: [RequestPart] = []
            if let text = message.text, !text.isEmpty {
                parts.append(RequestPart(text: text))
            }
            for attachment in message.attachments {
                parts.append(
                    RequestPart(
                        inlineData: RequestInlineData(
                            mimeType: attachment.mimeType,
                            data: attachment.data.base64EncodedString()
                        )
                    )
                )
            }
            guard !parts.isEmpty else { return nil }
            return RequestContent(role: message.role.rawValue, parts: parts)
        }

        let responseMimeType: String?
        if let rawMime = request.responseMimeType?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawMime.isEmpty {
            responseMimeType = rawMime
        } else {
            responseMimeType = nil
        }

        let responseJsonSchema: JSONValue?
        if let schemaData = request.responseJsonSchema, !schemaData.isEmpty {
            let parsedObject: Any
            do {
                parsedObject = try JSONSerialization.jsonObject(with: schemaData, options: [])
            } catch {
                throw GeminiClientError.decodingError(
                    SecretRedactor.redact("Invalid responseJsonSchema JSON: \(error.localizedDescription)", apiKey: apiKey)
                )
            }
            guard let dict = parsedObject as? [String: Any],
                  let converted = JSONValue.fromJSONObject(dict) else {
                throw GeminiClientError.decodingError("responseJsonSchema must be a JSON object.")
            }
            responseJsonSchema = converted
        } else {
            responseJsonSchema = nil
        }

        let safeTemperature: Double?
        if let temp = request.temperature, temp.isFinite {
            safeTemperature = min(max(temp, 0.0), 2.0)
        } else {
            safeTemperature = nil
        }

        return PreparedRequestComponents(
            systemInstruction: systemInstruction,
            contents: contents,
            temperature: safeTemperature,
            maxOutputTokens: request.maxOutputTokens,
            responseMimeType: responseMimeType,
            responseJsonSchema: responseJsonSchema
        )
    }

    private func encodePreparedBody(
        _ prepared: PreparedRequestComponents,
        normalizedModelID: String,
        thinkingLevel: ThinkingLevel,
        includeThoughts: Bool,
        apiKey: String
    ) throws -> Data {
        // CRITICAL thinkingConfig safety:
        // - Always resolve through ThinkingLevel.resolvedAPILevel(for:) so MINIMAL is never sent to Gemini 4+ models.
        // - Never encode thinkingBudget alongside thinkingLevel.
        // - Omit thinkingConfig entirely when resolved level is nil.
        let thinkingConfig: RequestThinkingConfig?
        if let resolvedLevel = thinkingLevel.resolvedAPILevel(for: normalizedModelID) {
            thinkingConfig = RequestThinkingConfig(
                thinkingLevel: resolvedLevel,
                includeThoughts: includeThoughts
            )
        } else {
            thinkingConfig = nil
        }

        let generationConfig: RequestGenerationConfig?
        if prepared.temperature != nil
            || prepared.maxOutputTokens != nil
            || thinkingConfig != nil
            || prepared.responseMimeType != nil
            || prepared.responseJsonSchema != nil {
            generationConfig = RequestGenerationConfig(
                temperature: prepared.temperature,
                maxOutputTokens: prepared.maxOutputTokens,
                thinkingConfig: thinkingConfig,
                responseMimeType: prepared.responseMimeType,
                responseJsonSchema: prepared.responseJsonSchema
            )
        } else {
            generationConfig = nil
        }

        let payload = GenerateContentAPIRequest(
            systemInstruction: prepared.systemInstruction,
            contents: prepared.contents,
            generationConfig: generationConfig
        )

        do {
            return try Self.makeEncoder().encode(payload)
        } catch {
            throw GeminiClientError.decodingError(
                SecretRedactor.redact("Failed to encode Gemini request: \(error.localizedDescription)", apiKey: apiKey)
            )
        }
    }

    // MARK: - Model Normalization & Path-Traversal Validation

    static func normalizeModelID(_ raw: String) -> String {
        GeminiModel.canonicalModelID(raw)
    }

    static func validateModelID(_ raw: String) throws -> String {
        let normalized = normalizeModelID(raw)
        guard !normalized.isEmpty else {
            throw GeminiClientError.invalidURL
        }
        if normalized.contains("..")
            || normalized.contains("/")
            || normalized.contains("\\")
            || normalized.contains("?")
            || normalized.contains("#")
            || normalized.contains("%") {
            throw GeminiClientError.invalidURL
        }
        if normalized.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }) {
            throw GeminiClientError.invalidURL
        }
        if normalized.lowercased().hasPrefix("gemini-"),
           !GeminiModel.isSupportedGemini4OrNewer(normalized) {
            throw GeminiClientError.httpError(
                statusCode: 400,
                status: "INVALID_ARGUMENT",
                message: "Unsupported model '\(normalized)'. InterviewMate requires Gemini 4 or newer models."
            )
        }
        return normalized
    }

    static func resolveCandidateModels(
        primaryModelID: String,
        requestedFallbacks: [String]?,
        enableFailover: Bool
    ) -> [String] {
        guard enableFailover else {
            return [primaryModelID]
        }

        if let requestedFallbacks {
            if requestedFallbacks.isEmpty {
                return [primaryModelID]
            }
            var seen: Set<String> = [primaryModelID.lowercased()]
            var resolved: [String] = [primaryModelID]
            var sawSupportedEntry = false
            for raw in requestedFallbacks {
                guard let valid = try? validateModelID(raw),
                      GeminiModel.isSupportedGemini4OrNewer(valid) else {
                    continue
                }
                sawSupportedEntry = true
                if seen.insert(valid.lowercased()).inserted {
                    resolved.append(valid)
                }
            }
            if sawSupportedEntry {
                return resolved
            }
        }

        return [primaryModelID] + GeminiModel.failoverChain(startingFrom: primaryModelID)
    }

    // MARK: - Model Merging & Filtering

    static func mergeModels(discovered: [APIModelItem]) -> [GeminiModel] {
        var discoveredReasonersByID: [String: APIModelItem] = [:]
        var discoveredLiveByID: [String: APIModelItem] = [:]

        for item in discovered {
            let modelID = normalizeModelID(item.name)
            guard !modelID.isEmpty, GeminiModel.isSupportedGemini4OrNewer(modelID) else { continue }
            let lower = modelID.lowercased()
            let methods = Set(item.supportedGenerationMethods ?? [])

            if methods.contains("bidiGenerateContent") {
                guard !liveObserverExcludedSubstrings.contains(where: { lower.contains($0) }) else {
                    continue
                }
                discoveredLiveByID[modelID] = item
            } else if methods.contains("generateContent") {
                guard !reasonerExcludedSubstrings.contains(where: { lower.contains($0) }) else {
                    continue
                }
                discoveredReasonersByID[modelID] = item
            }
        }

        // `models/gemini-helium` is Google's unversioned alias for `models/gemini-4-helium`.
        // When both appear in `/v1beta/models`, keep `gemini-4-helium` as the single catalog row
        // to avoid duplicate entries while still surfacing `gemini-helium` if `gemini-4-helium` is absent.
        if discoveredReasonersByID["gemini-4-helium"] != nil {
            discoveredReasonersByID.removeValue(forKey: "gemini-helium")
        }

        // 1. Curated Reasoner presets in curated order, enriched with live API token limits if present.
        var mergedReasoners: [GeminiModel] = []
        var usedReasonerIDs: Set<String> = []
        for preset in GeminiModel.curatedPresets {
            usedReasonerIDs.insert(preset.id)
            if let discoveredItem = discoveredReasonersByID[preset.id] {
                mergedReasoners.append(
                    GeminiModel(
                        id: preset.id,
                        displayName: preset.displayName,
                        description: preset.description,
                        tier: preset.tier,
                        inputTokenLimit: discoveredItem.inputTokenLimit ?? preset.inputTokenLimit,
                        outputTokenLimit: discoveredItem.outputTokenLimit ?? preset.outputTokenLimit,
                        supportedThinkingLevels: preset.supportedThinkingLevels,
                        defaultThinkingLevel: preset.defaultThinkingLevel,
                        isCuratedPreset: true,
                        supportsLiveAPI: false
                    )
                )
            } else {
                mergedReasoners.append(preset)
            }
        }

        // Append newly discovered Reasoner models deterministically.
        let extraReasonerIDs = discoveredReasonersByID.keys
            .filter { !usedReasonerIDs.contains($0) }
            .sorted()
        for id in extraReasonerIDs {
            if let item = discoveredReasonersByID[id] {
                mergedReasoners.append(makeDiscoveredReasonerModel(id: id, item: item))
            }
        }

        // 2. Curated Live Observer presets in curated order, enriched with API limits if present.
        var mergedLive: [GeminiModel] = []
        var usedLiveIDs: Set<String> = []
        for preset in GeminiModel.curatedLivePresets {
            usedLiveIDs.insert(preset.id)
            if let discoveredItem = discoveredLiveByID[preset.id] {
                mergedLive.append(
                    GeminiModel(
                        id: preset.id,
                        displayName: preset.displayName,
                        description: preset.description,
                        tier: .liveObserver,
                        inputTokenLimit: discoveredItem.inputTokenLimit ?? preset.inputTokenLimit,
                        outputTokenLimit: discoveredItem.outputTokenLimit ?? preset.outputTokenLimit,
                        supportedThinkingLevels: preset.supportedThinkingLevels,
                        defaultThinkingLevel: preset.defaultThinkingLevel,
                        isCuratedPreset: true,
                        supportsLiveAPI: true
                    )
                )
            } else {
                mergedLive.append(preset)
            }
        }

        // Append newly discovered Live Observer models deterministically.
        let extraLiveIDs = discoveredLiveByID.keys
            .filter { !usedLiveIDs.contains($0) && !usedReasonerIDs.contains($0) }
            .sorted()
        for id in extraLiveIDs {
            if let item = discoveredLiveByID[id] {
                mergedLive.append(
                    GeminiModel(
                        id: id,
                        displayName: item.displayName?.isEmpty == false ? item.displayName! : id,
                        description: item.description?.isEmpty == false
                            ? item.description!
                            : "Dynamically discovered Gemini Live Observer model.",
                        tier: .liveObserver,
                        inputTokenLimit: item.inputTokenLimit,
                        outputTokenLimit: item.outputTokenLimit,
                        supportedThinkingLevels: [.auto],
                        defaultThinkingLevel: .auto,
                        isCuratedPreset: false,
                        supportsLiveAPI: true
                    )
                )
            }
        }

        return mergedReasoners + mergedLive
    }

    private static func makeDiscoveredReasonerModel(id: String, item: APIModelItem) -> GeminiModel {
        let lower = id.lowercased()
        let majorVersion = GeminiModel.parsedMajorVersion(of: lower) ?? 0
        let isHeliumAlias = lower == "gemini-helium" || lower.hasPrefix("gemini-helium-")
        let supportsThinking = item.thinking ?? true
        let supportedThinkingLevels: [ThinkingLevel]
        let defaultThinking: ThinkingLevel
        let tier: ModelTier

        if lower.hasPrefix("gemini-4-hydrogen")
            || lower.hasPrefix("gemini-4-helium")
            || isHeliumAlias
            || lower.hasPrefix("gemini-4-neon")
            || majorVersion >= 5 {
            supportedThinkingLevels = supportsThinking ? [.auto, .low, .medium, .high, .xhigh] : [.auto]
            defaultThinking = supportsThinking ? .low : .auto
            if lower.contains("neon") || lower.contains("carbon") || lower.contains("pro") || lower.contains("ultra") {
                tier = .deepReasoning
            } else if lower.contains("flash-lite") {
                tier = .ultraFast
            } else if lower.contains("hydrogen") || lower.contains("helium") || lower.contains("flash") {
                tier = .fast
            } else {
                tier = .balanced
            }
        } else if majorVersion >= 4 {
            supportedThinkingLevels = supportsThinking ? [.auto, .low, .medium, .high] : [.auto]
            defaultThinking = .auto
            if lower.contains("carbon") || lower.contains("pro") || lower.contains("ultra") {
                tier = .deepReasoning
            } else if lower.contains("flash-lite") {
                tier = .ultraFast
            } else if lower.contains("flash") {
                tier = .fast
            } else {
                tier = .balanced
            }
        } else {
            supportedThinkingLevels = [.auto]
            defaultThinking = .auto
            tier = .custom
        }

        return GeminiModel(
            id: id,
            displayName: item.displayName?.isEmpty == false ? item.displayName! : id,
            description: item.description?.isEmpty == false
                ? item.description!
                : "Dynamically discovered Gemini model.",
            tier: tier,
            inputTokenLimit: item.inputTokenLimit,
            outputTokenLimit: item.outputTokenLimit,
            supportedThinkingLevels: supportedThinkingLevels,
            defaultThinkingLevel: defaultThinking,
            isCuratedPreset: false,
            supportsLiveAPI: false
        )
    }

    private func validatedAPIKey(_ apiKey: String) throws -> String {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw GeminiClientError.missingAPIKey
        }
        return trimmed
    }

    private func buildListModelsURL(backend: APIBackend, pageToken: String?) throws -> URL {
        guard var components = URLComponents(string: "\(backend.restBaseURLString)/models") else {
            throw GeminiClientError.invalidURL
        }
        var items = [URLQueryItem(name: "pageSize", value: "100")]
        if let pageToken, !pageToken.isEmpty {
            items.append(URLQueryItem(name: "pageToken", value: pageToken))
        }
        components.queryItems = items
        guard let url = components.url else {
            throw GeminiClientError.invalidURL
        }
        return url
    }

    private func performDataRequest(_ request: URLRequest, apiKey: String) async throws -> (Data, URLResponse) {
        do {
            return try await session.data(for: request)
        } catch is CancellationError {
            throw GeminiClientError.cancelled
        } catch let urlError as URLError where urlError.code == .cancelled {
            throw GeminiClientError.cancelled
        } catch {
            throw GeminiClientError.networkError(
                SecretRedactor.redact(error.localizedDescription, apiKey: apiKey)
            )
        }
    }

    private func performBytesRequest(
        _ request: URLRequest,
        apiKey: String
    ) async throws -> (URLSession.AsyncBytes, URLResponse) {
        do {
            return try await session.bytes(for: request)
        } catch is CancellationError {
            throw GeminiClientError.cancelled
        } catch let urlError as URLError where urlError.code == .cancelled {
            throw GeminiClientError.cancelled
        } catch {
            throw GeminiClientError.networkError(
                SecretRedactor.redact(error.localizedDescription, apiKey: apiKey)
            )
        }
    }

    private func validateHTTPResponse(_ response: URLResponse, bodyData: Data, apiKey: String) throws {
        guard let httpResponse = response as? HTTPURLResponse else {
            throw GeminiClientError.networkError("Non-HTTP response from Gemini endpoint.")
        }
        guard (200...299).contains(httpResponse.statusCode) else {
            throw decodeAPIError(statusCode: httpResponse.statusCode, bodyData: bodyData, apiKey: apiKey)
        }
    }

    private func decodeAPIError(statusCode: Int, bodyData: Data, apiKey: String) -> GeminiClientError {
        let envelope = try? Self.makeDecoder().decode(APIErrorEnvelope.self, from: bodyData)
        let fallbackBody = String(data: bodyData, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return Self.makeAPIError(
            statusCode: statusCode,
            apiStatus: envelope?.error?.status,
            rawMessage: envelope?.error?.message,
            fallbackBody: fallbackBody,
            apiKey: apiKey
        )
    }

    private static func makeAPIError(
        statusCode: Int,
        apiStatus: String?,
        rawMessage: String?,
        fallbackBody: String?,
        apiKey: String
    ) -> GeminiClientError {
        let trimmedMessage = rawMessage?.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawResolved: String
        if let trimmedMessage, !trimmedMessage.isEmpty {
            rawResolved = trimmedMessage
        } else if let fallbackBody, !fallbackBody.isEmpty {
            rawResolved = String(fallbackBody.prefix(500))
        } else {
            rawResolved = HTTPURLResponse.localizedString(forStatusCode: statusCode)
        }
        let message = SecretRedactor.redact(rawResolved, apiKey: apiKey)

        switch statusCode {
        case 401, 403:
            return .unauthorized(message)
        case 429:
            return .rateLimited(message)
        default:
            return .httpError(statusCode: statusCode, status: apiStatus, message: message)
        }
    }

    private static func statusCode(forAPIStatus status: String?) -> Int {
        switch status?.uppercased() {
        case "UNAUTHENTICATED":
            return 401
        case "PERMISSION_DENIED":
            return 403
        case "RESOURCE_EXHAUSTED", "RATE_LIMIT", "RATE_LIMIT_EXCEEDED", "TOO_MANY_REQUESTS":
            return 429
        case "INVALID_ARGUMENT", "FAILED_PRECONDITION":
            return 400
        case "NOT_FOUND":
            return 404
        case "UNAVAILABLE", "OVERLOADED":
            return 503
        case "DEADLINE_EXCEEDED", "TIMEOUT":
            return 504
        default:
            return 500
        }
    }

    static func isFailoverEligible(_ error: GeminiClientError) -> Bool {
        switch error {
        case .rateLimited:
            return true
        case .httpError(let statusCode, _, _):
            return (500...599).contains(statusCode)
        case .networkError:
            return true
        case .missingAPIKey, .invalidURL, .unauthorized, .decodingError, .liveConnectionClosed, .cancelled:
            return false
        }
    }

    private static func normalizeStreamError(_ error: Error, apiKey: String) -> GeminiClientError {
        if error is CancellationError {
            return .cancelled
        }
        if let clientError = error as? GeminiClientError {
            return clientError
        }
        if let urlError = error as? URLError, urlError.code == .cancelled {
            return .cancelled
        }
        return .networkError(SecretRedactor.redact(error.localizedDescription, apiKey: apiKey))
    }

    /// Decodes and yields a single SSE payload; returns `true` iff any visible output
    /// (`textDelta` OR `thoughtDelta`) was yielded so failover never fires mid-thought or mid-answer.
    @discardableResult
    private func yieldSSEPayload(
        _ payload: String,
        fallbackModelID: String?,
        apiKey: String,
        to continuation: AsyncThrowingStream<GeminiStreamChunk, Error>.Continuation
    ) throws -> Bool {
        let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "[DONE]" else {
            return false
        }
        let decoded = try decodeGenerateContentChunk(from: Data(trimmed.utf8), apiKey: apiKey)
        let hasContent = !decoded.textDelta.isEmpty
            || !decoded.thoughtDelta.isEmpty
            || decoded.finishReason != nil
            || decoded.usage != nil
        guard hasContent else {
            return false
        }

        let resolvedModelVersion: String?
        if let fallbackModelID {
            let serverVersion = decoded.modelVersion?.trimmingCharacters(in: .whitespacesAndNewlines)
            resolvedModelVersion = (serverVersion?.isEmpty == false) ? serverVersion : fallbackModelID
        } else {
            resolvedModelVersion = decoded.modelVersion
        }

        let chunk = GeminiStreamChunk(
            textDelta: decoded.textDelta,
            thoughtDelta: decoded.thoughtDelta,
            finishReason: decoded.finishReason,
            usage: decoded.usage,
            modelVersion: resolvedModelVersion
        )
        continuation.yield(chunk)
        return !chunk.textDelta.isEmpty || !chunk.thoughtDelta.isEmpty
    }

    private func decodeGenerateContentChunk(from data: Data, apiKey: String) throws -> GeminiStreamChunk {
        let apiResponse: GenerateContentAPIResponse
        do {
            apiResponse = try Self.makeDecoder().decode(GenerateContentAPIResponse.self, from: data)
        } catch {
            throw GeminiClientError.decodingError(
                SecretRedactor.redact("Invalid GenerateContent JSON: \(error.localizedDescription)", apiKey: apiKey)
            )
        }

        if let apiError = apiResponse.error {
            let resolvedCode = apiError.code ?? Self.statusCode(forAPIStatus: apiError.status)
            throw Self.makeAPIError(
                statusCode: resolvedCode,
                apiStatus: apiError.status,
                rawMessage: apiError.message,
                fallbackBody: nil,
                apiKey: apiKey
            )
        }

        var textDelta = ""
        var thoughtDelta = ""
        var finishReason: String?

        if let candidate = apiResponse.candidates?.first {
            finishReason = candidate.finishReason
            for part in candidate.content?.parts ?? [] {
                guard let partText = part.text, !partText.isEmpty else { continue }
                if part.thought == true {
                    thoughtDelta += partText
                } else {
                    textDelta += partText
                }
            }
        }

        let usage = apiResponse.usageMetadata.map {
            GeminiUsage(
                promptTokenCount: $0.promptTokenCount,
                candidatesTokenCount: $0.candidatesTokenCount,
                thoughtsTokenCount: $0.thoughtsTokenCount,
                totalTokenCount: $0.totalTokenCount,
                cachedContentTokenCount: $0.cachedContentTokenCount
            )
        }

        return GeminiStreamChunk(
            textDelta: textDelta,
            thoughtDelta: thoughtDelta,
            finishReason: finishReason,
            usage: usage,
            modelVersion: apiResponse.modelVersion
        )
    }

    // MARK: - Interactions API Decoding (SSE & Unary)

    @discardableResult
    private func yieldInteractionsSSEPayload(
        _ payload: String,
        state: inout InteractionsStreamState,
        apiKey: String,
        to continuation: AsyncThrowingStream<GeminiStreamChunk, Error>.Continuation
    ) throws -> Bool {
        let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "[DONE]" else {
            return false
        }

        let event: InteractionsSSEEvent
        do {
            event = try Self.makeDecoder().decode(InteractionsSSEEvent.self, from: Data(trimmed.utf8))
        } catch {
            throw GeminiClientError.decodingError(
                SecretRedactor.redact("Invalid Interactions SSE JSON: \(error.localizedDescription)", apiKey: apiKey)
            )
        }

        if let id = event.interaction?.id ?? event.interactionID, !id.isEmpty {
            state.interactionID = id
        }
        if let model = event.interaction?.model, !model.isEmpty {
            state.modelVersion = model
        }

        if let apiError = event.error ?? event.interaction?.error {
            let resolvedCode = apiError.intCode ?? Self.statusCode(forAPIStatus: apiError.status ?? apiError.stringCode)
            throw Self.makeAPIError(
                statusCode: resolvedCode,
                apiStatus: apiError.status ?? apiError.stringCode,
                rawMessage: apiError.message,
                fallbackBody: nil,
                apiKey: apiKey
            )
        }

        let eventType = event.eventType?.lowercased() ?? ""
        let interactionStatus = event.interaction?.status?.lowercased() ?? ""
        if eventType == "error"
            || eventType == "interaction.failed"
            || eventType == "interaction.cancelled"
            || interactionStatus == "failed"
            || interactionStatus == "cancelled" {
            throw GeminiClientError.httpError(
                statusCode: 500,
                status: "INTERACTION_FAILED",
                message: "Gemini Interactions stream terminated with \(interactionStatus.isEmpty ? eventType : interactionStatus) status."
            )
        }

        var textDelta = ""
        var thoughtDelta = ""

        if let delta = event.delta {
            let deltaType = delta.type?.lowercased() ?? ""
            let contentText = delta.content?.extractedText
            if deltaType == "text" {
                textDelta = delta.text ?? contentText ?? ""
            } else if deltaType == "thought_summary" || deltaType == "thought" {
                thoughtDelta = contentText ?? delta.text ?? ""
            }
        }

        var finishReason: String?
        var usage: GeminiUsage?

        if eventType == "interaction.completed" || eventType == "interaction.complete" {
            finishReason = Self.mapInteractionStatusToFinishReason(event.interaction?.status)
            usage = (event.interaction?.usage ?? event.usage).map(Self.mapInteractionUsage)
        }

        let hasContent = !textDelta.isEmpty
            || !thoughtDelta.isEmpty
            || finishReason != nil
            || usage != nil
        guard hasContent else {
            return false
        }

        // Only emit `interactionID` on the terminal completed chunk so cancelled or
        // mid-stream failed interactions are never chained by subsequent turns.
        let completedInteractionID = finishReason != nil ? state.interactionID : nil

        let chunk = GeminiStreamChunk(
            textDelta: textDelta,
            thoughtDelta: thoughtDelta,
            finishReason: finishReason,
            usage: usage,
            modelVersion: state.modelVersion,
            interactionID: completedInteractionID
        )
        continuation.yield(chunk)
        return !chunk.textDelta.isEmpty || !chunk.thoughtDelta.isEmpty
    }

    private func decodeUnaryInteractionResponse(from data: Data, apiKey: String) throws -> GeminiResponse {
        let payload: InteractionPayload
        do {
            payload = try Self.makeDecoder().decode(InteractionPayload.self, from: data)
        } catch {
            throw GeminiClientError.decodingError(
                SecretRedactor.redact("Invalid Interactions JSON: \(error.localizedDescription)", apiKey: apiKey)
            )
        }

        if let apiError = payload.error {
            let resolvedCode = apiError.intCode ?? Self.statusCode(forAPIStatus: apiError.status ?? apiError.stringCode)
            throw Self.makeAPIError(
                statusCode: resolvedCode,
                apiStatus: apiError.status ?? apiError.stringCode,
                rawMessage: apiError.message,
                fallbackBody: nil,
                apiKey: apiKey
            )
        }

        if let status = payload.status?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           status == "failed" || status == "cancelled" {
            throw GeminiClientError.httpError(
                statusCode: 500,
                status: "INTERACTION_FAILED",
                message: "Gemini Interactions request terminated with status '\(status)'."
            )
        }

        var text = ""
        var thoughts = ""

        if let steps = payload.steps {
            for step in steps {
                let kind = step.type?.lowercased() ?? ""
                if kind == "thought" || kind == "thought_summary" {
                    thoughts += step.extractedText
                } else if kind == "model_output" || kind == "text" || kind == "output" {
                    text += step.extractedText
                }
            }
        }
        if let outputs = payload.outputs {
            let populateText = text.isEmpty
            let populateThoughts = thoughts.isEmpty
            for output in outputs {
                let kind = output.type?.lowercased() ?? ""
                if (kind == "thought" || kind == "thought_summary") && populateThoughts {
                    thoughts += output.extractedText
                } else if (kind == "text" || kind == "model_output") && populateText {
                    text += output.extractedText
                }
            }
        }

        return GeminiResponse(
            text: text,
            thoughts: thoughts,
            finishReason: Self.mapInteractionStatusToFinishReason(payload.status),
            usage: payload.usage.map(Self.mapInteractionUsage),
            modelVersion: payload.model,
            interactionID: payload.id
        )
    }

    private static func mapInteractionStatusToFinishReason(_ status: String?) -> String? {
        guard let raw = status?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return "STOP"
        }
        switch raw.lowercased() {
        case "completed":
            return "STOP"
        case "incomplete":
            return "MAX_TOKENS"
        default:
            return raw.uppercased()
        }
    }

    private static func mapInteractionUsage(_ usage: InteractionUsage) -> GeminiUsage {
        GeminiUsage(
            promptTokenCount: usage.totalInputTokens,
            candidatesTokenCount: usage.totalOutputTokens,
            thoughtsTokenCount: usage.totalThoughtTokens,
            totalTokenCount: usage.totalTokens,
            cachedContentTokenCount: usage.totalCachedTokens
        )
    }
}

private struct InteractionsStreamState: Sendable {
    var interactionID: String?
    var modelVersion: String?
}

// MARK: - Wire DTOs

private struct PreparedRequestComponents: Sendable {
    let systemInstruction: RequestSystemInstruction?
    let contents: [RequestContent]
    let temperature: Double?
    let maxOutputTokens: Int?
    let responseMimeType: String?
    let responseJsonSchema: JSONValue?
}

private struct GenerateContentAPIRequest: Encodable, Sendable {
    let systemInstruction: RequestSystemInstruction?
    let contents: [RequestContent]
    let generationConfig: RequestGenerationConfig?
}

private struct RequestSystemInstruction: Encodable, Sendable {
    let parts: [RequestTextPart]
}

private struct RequestTextPart: Encodable, Sendable {
    let text: String
}

private struct RequestContent: Encodable, Sendable {
    let role: String
    let parts: [RequestPart]
}

private struct RequestPart: Encodable, Sendable {
    let text: String?
    let inlineData: RequestInlineData?

    init(text: String) {
        self.text = text
        self.inlineData = nil
    }

    init(inlineData: RequestInlineData) {
        self.text = nil
        self.inlineData = inlineData
    }
}

private struct RequestInlineData: Encodable, Sendable {
    let mimeType: String
    let data: String
}

private struct RequestGenerationConfig: Encodable, Sendable {
    let temperature: Double?
    let maxOutputTokens: Int?
    let thinkingConfig: RequestThinkingConfig?
    let responseMimeType: String?
    let responseJsonSchema: JSONValue?
}

private enum JSONValue: Encodable, Sendable, Equatable {
    case object([String: JSONValue])
    case array([JSONValue])
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case null

    /// Zero-throw conversion from `JSONSerialization.jsonObject` preserving exact Bool vs Int vs Double types.
    static func fromJSONObject(_ raw: Any) -> JSONValue? {
        if raw is NSNull {
            return .null
        }
        if let string = raw as? String {
            return .string(string)
        }
        if let dict = raw as? [String: Any] {
            var converted: [String: JSONValue] = [:]
            converted.reserveCapacity(dict.count)
            for (k, v) in dict {
                guard let value = fromJSONObject(v) else { return nil }
                converted[k] = value
            }
            return .object(converted)
        }
        if let array = raw as? [Any] {
            var converted: [JSONValue] = []
            converted.reserveCapacity(array.count)
            for element in array {
                guard let value = fromJSONObject(element) else { return nil }
                converted.append(value)
            }
            return .array(converted)
        }
        if let number = raw as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return .bool(number.boolValue)
            }
            let doubleVal = number.doubleValue
            if doubleVal.isFinite && Double(number.intValue) == doubleVal {
                return .int(number.intValue)
            }
            return .double(doubleVal)
        }
        return nil
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .object(let dict):
            try container.encode(dict)
        case .array(let array):
            try container.encode(array)
        case .string(let string):
            try container.encode(string)
        case .int(let intValue):
            try container.encode(intValue)
        case .double(let doubleValue):
            try container.encode(doubleValue)
        case .bool(let boolValue):
            try container.encode(boolValue)
        case .null:
            try container.encodeNil()
        }
    }
}

private struct RequestThinkingConfig: Encodable, Sendable {
    let thinkingLevel: String
    let includeThoughts: Bool
}

private struct GenerateContentAPIResponse: Decodable {
    let candidates: [ResponseCandidate]?
    let usageMetadata: ResponseUsageMetadata?
    let modelVersion: String?
    let error: APIErrorBody?
}

private struct ResponseCandidate: Decodable {
    let content: ResponseContent?
    let finishReason: String?
}

private struct ResponseContent: Decodable {
    let role: String?
    let parts: [ResponsePart]?
}

private struct ResponsePart: Decodable {
    let text: String?
    let thought: Bool?
}

private struct ResponseUsageMetadata: Decodable {
    let promptTokenCount: Int?
    let candidatesTokenCount: Int?
    let thoughtsTokenCount: Int?
    let totalTokenCount: Int?
    let cachedContentTokenCount: Int?
}

// MARK: - Interactions API Wire DTOs

private struct InteractionsAPIRequest: Encodable, Sendable {
    let model: String
    let previousInteractionID: String?
    let systemInstruction: String?
    let input: [InteractionInputPart]
    let generationConfig: InteractionsGenerationConfig?
    let stream: Bool?

    enum CodingKeys: String, CodingKey {
        case model
        case previousInteractionID = "previous_interaction_id"
        case systemInstruction = "system_instruction"
        case input
        case generationConfig = "generation_config"
        case stream
    }
}

private struct InteractionsGenerationConfig: Encodable, Sendable {
    let temperature: Double?
    let maxOutputTokens: Int?
    let thinkingLevel: String?
    let thinkingSummaries: String?

    enum CodingKeys: String, CodingKey {
        case temperature
        case maxOutputTokens = "max_output_tokens"
        case thinkingLevel = "thinking_level"
        case thinkingSummaries = "thinking_summaries"
    }
}

private struct InteractionInputPart: Encodable, Sendable {
    let type: String
    let text: String?
    let data: String?
    let mimeType: String?

    enum CodingKeys: String, CodingKey {
        case type
        case text
        case data
        case mimeType = "mime_type"
    }

    static func text(_ value: String) -> InteractionInputPart {
        InteractionInputPart(type: "text", text: value, data: nil, mimeType: nil)
    }

    static func image(data: String, mimeType: String) -> InteractionInputPart {
        InteractionInputPart(type: "image", text: nil, data: data, mimeType: mimeType)
    }

    static func audio(data: String, mimeType: String) -> InteractionInputPart {
        InteractionInputPart(type: "audio", text: nil, data: data, mimeType: mimeType)
    }

    static func document(data: String, mimeType: String) -> InteractionInputPart {
        InteractionInputPart(type: "document", text: nil, data: data, mimeType: mimeType)
    }
}

private struct InteractionsSSEEvent: Decodable {
    let eventType: String?
    let interactionID: String?
    let interaction: InteractionPayload?
    let delta: InteractionDelta?
    let usage: InteractionUsage?
    let error: InteractionErrorBody?

    enum CodingKeys: String, CodingKey {
        case eventType = "event_type"
        case interactionID = "interaction_id"
        case interaction
        case delta
        case usage
        case error
    }
}

private struct InteractionErrorBody: Decodable {
    let intCode: Int?
    let stringCode: String?
    let message: String?
    let status: String?

    enum CodingKeys: String, CodingKey {
        case code
        case message
        case status
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let intVal = try? container.decode(Int.self, forKey: .code) {
            self.intCode = intVal
            self.stringCode = nil
        } else if let strVal = try? container.decode(String.self, forKey: .code) {
            self.intCode = Int(strVal)
            self.stringCode = strVal
        } else {
            self.intCode = nil
            self.stringCode = nil
        }
        self.message = try? container.decode(String.self, forKey: .message)
        self.status = try? container.decode(String.self, forKey: .status)
    }
}

private struct InteractionDelta: Decodable {
    let type: String?
    let text: String?
    let content: InteractionFlexibleContent?
}

private struct InteractionDeltaContent: Decodable {
    let text: String?
}

private enum InteractionPieceContent: Decodable {
    case string(String)
    case object(InteractionDeltaContent)

    init(from decoder: Decoder) throws {
        let single = try decoder.singleValueContainer()
        if let str = try? single.decode(String.self) {
            self = .string(str)
        } else if let obj = try? single.decode(InteractionDeltaContent.self) {
            self = .object(obj)
        } else {
            self = .string("")
        }
    }

    var extractedText: String {
        switch self {
        case .string(let str):
            return str
        case .object(let obj):
            return obj.text ?? ""
        }
    }
}

private struct InteractionPayload: Decodable {
    let id: String?
    let model: String?
    let status: String?
    let usage: InteractionUsage?
    let steps: [InteractionStepOrOutput]?
    let outputs: [InteractionStepOrOutput]?
    let error: InteractionErrorBody?
}

private struct InteractionStepOrOutput: Decodable {
    let type: String?
    let text: String?
    let content: InteractionFlexibleContent?
    let summary: [InteractionTextPiece]?
    let parts: [InteractionTextPiece]?

    var extractedText: String {
        var out = ""
        if let text, !text.isEmpty {
            out += text
        }
        if let content {
            out += content.extractedText
        }
        if let summary {
            for item in summary {
                out += item.extractedText
            }
        }
        if let parts {
            for item in parts {
                out += item.extractedText
            }
        }
        return out
    }
}

private struct InteractionTextPiece: Decodable {
    let type: String?
    let text: String?
    let content: InteractionPieceContent?

    var extractedText: String {
        if let text, !text.isEmpty {
            return text
        }
        return content?.extractedText ?? ""
    }
}

private enum InteractionFlexibleContent: Decodable {
    case string(String)
    case object(InteractionDeltaContent)
    case array([InteractionTextPiece])

    init(from decoder: Decoder) throws {
        let single = try decoder.singleValueContainer()
        if let str = try? single.decode(String.self) {
            self = .string(str)
        } else if let obj = try? single.decode(InteractionDeltaContent.self) {
            self = .object(obj)
        } else if let arr = try? single.decode([InteractionTextPiece].self) {
            self = .array(arr)
        } else {
            self = .string("")
        }
    }

    var extractedText: String {
        switch self {
        case .string(let s):
            return s
        case .object(let o):
            return o.text ?? ""
        case .array(let arr):
            return arr.map(\.extractedText).joined()
        }
    }
}

private struct InteractionUsage: Decodable {
    let totalInputTokens: Int?
    let totalOutputTokens: Int?
    let totalThoughtTokens: Int?
    let totalTokens: Int?
    let totalCachedTokens: Int?

    enum CodingKeys: String, CodingKey {
        case totalInputTokens = "total_input_tokens"
        case totalOutputTokens = "total_output_tokens"
        case totalThoughtTokens = "total_thought_tokens"
        case totalTokens = "total_tokens"
        case totalCachedTokens = "total_cached_tokens"
    }
}

struct APIModelListResponse: Decodable {
    let models: [APIModelItem]?
    let nextPageToken: String?
}

struct APIModelItem: Decodable {
    let name: String
    let baseModelId: String?
    let displayName: String?
    let description: String?
    let inputTokenLimit: Int?
    let outputTokenLimit: Int?
    let supportedGenerationMethods: [String]?
    let thinking: Bool?
}

private struct APIErrorEnvelope: Decodable {
    let error: APIErrorBody?
}

private struct APIErrorBody: Decodable {
    let code: Int?
    let message: String?
    let status: String?
}
