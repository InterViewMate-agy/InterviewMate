import Foundation

/// Abstraction over `URLSessionWebSocketTask` enabling deterministic unit tests
/// for handshake, binary frame decoding, `goAway` rollover, cancellation, and reconnection.
public protocol LiveWebSocketConnectionProtocol: Sendable {
    func resume()
    func sendText(_ text: String) async throws
    func receiveFrame() async throws -> LiveWebSocketFrame
    func close(code: URLSessionWebSocketTask.CloseCode, reason: String?)
    func currentCloseInfo() -> (code: Int, reason: String?)
}

/// Concrete `URLSessionWebSocketTask` adapter with cancellation-responsive send/receive.
public final class URLSessionLiveWebSocketConnection: LiveWebSocketConnectionProtocol, @unchecked Sendable {
    private let task: URLSessionWebSocketTask

    public init(task: URLSessionWebSocketTask) {
        self.task = task
    }

    public func resume() {
        task.resume()
    }

    public func sendText(_ text: String) async throws {
        let wsTask = task
        try await withTaskCancellationHandler {
            try await wsTask.send(.string(text))
        } onCancel: {
            wsTask.cancel(with: .goingAway, reason: nil)
        }
    }

    public func receiveFrame() async throws -> LiveWebSocketFrame {
        let wsTask = task
        let message = try await withTaskCancellationHandler {
            try await wsTask.receive()
        } onCancel: {
            wsTask.cancel(with: .goingAway, reason: nil)
        }
        switch message {
        case .data(let data):
            return .data(data)
        case .string(let string):
            return .string(string)
        @unknown default:
            return .data(Data())
        }
    }

    public func close(code: URLSessionWebSocketTask.CloseCode, reason: String?) {
        let reasonData = reason.flatMap { $0.data(using: .utf8) }
        task.cancel(with: code, reason: reasonData)
    }

    public func currentCloseInfo() -> (code: Int, reason: String?) {
        let code = task.closeCode.rawValue
        let reason = task.closeReason.flatMap { String(data: $0, encoding: .utf8) }
        return (code, reason)
    }
}

/// Persistent Gemini Live API (`BidiGenerateContent`) WebSocket client with:
/// - Header-based `x-goog-api-key` authentication (never in URL query string)
/// - Decoding of both binary `.data` and text `.string` JSON frames
/// - Strict silent Observer behavior (skips/discards `modelTurn` audio bytes)
/// - Bounded event stream (`bufferingNewest(256)`), handshake timeout & frame cap (64)
/// - Pending-connection leak cleanup, jittered exponential backoff, secret redaction,
///   and transparent session resumption on `goAway` and transient disconnects.
public actor GeminiLiveWebSocketClient: GeminiLiveClientProtocol {
    public typealias ConnectionFactory = @Sendable (URLRequest) -> any LiveWebSocketConnectionProtocol

    public static let maxBufferedEvents = 256
    public static let maxHandshakeBufferedFrames = 64
    public static let maxReconnectDelayNanoseconds: UInt64 = 30_000_000_000 // 30s
    public static let defaultHandshakeTimeoutNanoseconds: UInt64 = 15_000_000_000 // 15s

    private enum RolloverOutcome {
        case succeeded
        case cancelled
        case failed(closeCode: Int, reason: String?, errorMessage: String, usedResumptionHandle: Bool)
    }

    private let connectionFactory: ConnectionFactory
    private let maxReconnectAttempts: Int
    private let baseReconnectDelayNanoseconds: UInt64
    private let handshakeTimeoutNanoseconds: UInt64

    private var activeConnection: (any LiveWebSocketConnectionProtocol)?
    private var pendingConnection: (any LiveWebSocketConnectionProtocol)?
    private var receiveTask: Task<Void, Never>?
    private var eventContinuation: AsyncStream<LiveObserverEvent>.Continuation?

    private var currentConfig: LiveObserverConfig?
    private var currentAPIKey: String?
    private var latestResumptionHandle: String?
    private var sessionState: LiveSessionState = .disconnected
    private var isIntentionallyDisconnected = false
    private var sessionGeneration: UInt64 = 0

    public init(
        session: URLSession = GeminiAPIClient.makeDefaultSession(),
        maxReconnectAttempts: Int = 5,
        baseReconnectDelayNanoseconds: UInt64 = 350_000_000,
        handshakeTimeoutNanoseconds: UInt64 = GeminiLiveWebSocketClient.defaultHandshakeTimeoutNanoseconds
    ) {
        self.connectionFactory = { request in
            URLSessionLiveWebSocketConnection(task: session.webSocketTask(with: request))
        }
        self.maxReconnectAttempts = max(0, maxReconnectAttempts)
        self.baseReconnectDelayNanoseconds = min(baseReconnectDelayNanoseconds, Self.maxReconnectDelayNanoseconds)
        self.handshakeTimeoutNanoseconds = min(max(handshakeTimeoutNanoseconds, 10_000_000), 60_000_000_000)
    }

    public init(
        connectionFactory: @escaping ConnectionFactory,
        maxReconnectAttempts: Int = 5,
        baseReconnectDelayNanoseconds: UInt64 = 50_000_000,
        handshakeTimeoutNanoseconds: UInt64 = GeminiLiveWebSocketClient.defaultHandshakeTimeoutNanoseconds
    ) {
        self.connectionFactory = connectionFactory
        self.maxReconnectAttempts = max(0, maxReconnectAttempts)
        self.baseReconnectDelayNanoseconds = min(baseReconnectDelayNanoseconds, Self.maxReconnectDelayNanoseconds)
        self.handshakeTimeoutNanoseconds = min(max(handshakeTimeoutNanoseconds, 10_000_000), 60_000_000_000)
    }

    // MARK: - GeminiLiveClientProtocol

    public func connect(
        config: LiveObserverConfig,
        apiKey: String
    ) async throws -> AsyncStream<LiveObserverEvent> {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw GeminiClientError.missingAPIKey
        }
        guard URL(string: config.backend.liveWebSocketURLString) != nil else {
            throw GeminiClientError.invalidURL
        }
        let normalizedModelID = try GeminiAPIClient.validateModelID(config.modelID)
        let normalizedConfig = LiveObserverConfig(
            backend: config.backend,
            modelID: normalizedModelID,
            systemInstruction: config.systemInstruction,
            visionTriggerMode: config.visionTriggerMode,
            resumptionHandle: config.resumptionHandle,
            enableProactiveWhispers: config.enableProactiveWhispers
        )

        // Cleanly tear down any previous session without emitting stale errors.
        teardownInternal(emitDisconnected: false)

        sessionGeneration &+= 1
        let generation = sessionGeneration
        isIntentionallyDisconnected = false
        currentConfig = normalizedConfig
        currentAPIKey = trimmedKey
        let trimmedHandle = config.resumptionHandle?.trimmingCharacters(in: .whitespacesAndNewlines)
        latestResumptionHandle = (trimmedHandle?.isEmpty == false) ? trimmedHandle : nil

        let stream = AsyncStream<LiveObserverEvent>(bufferingPolicy: .bufferingNewest(Self.maxBufferedEvents)) { continuation in
            self.eventContinuation = continuation
            continuation.onTermination = { _ in
                Task {
                    await self.handleStreamTermination(for: generation)
                }
            }
        }

        transitionState(to: .connecting)

        receiveTask = Task { [weak self] in
            await self?.runSessionLoop(generation: generation)
        }

        return stream
    }

    /// Encodes 16kHz PCM outside actor isolation using the zero-reflection ASCII fast path,
    /// then hops into the actor only to send on the active WebSocket.
    public nonisolated func sendAudioPCM16k(_ pcm16LEData: Data) async throws {
        guard !pcm16LEData.isEmpty else { return }
        let encoded = LiveWireCodec.encodeAudioPCM16kString(pcm16LEData)
        try await sendPreparedTextIfReady(encoded)
    }

    /// Encodes JPEG frames outside actor isolation using the zero-reflection ASCII fast path.
    public nonisolated func sendVideoFrameJPEG(_ jpegData: Data) async throws {
        guard !jpegData.isEmpty else { return }
        let encoded = LiveWireCodec.encodeVideoFrameJPEGString(jpegData)
        try await sendPreparedTextIfReady(encoded)
    }

    public func sendContextUpdate(_ text: String) async throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard sessionState == .ready, let connection = activeConnection else {
            return
        }
        let payload = try LiveWireCodec.encodeContextUpdate(trimmed)
        try await sendJSONPayload(payload, over: connection)
    }

    public func sendToolResponseSilent(
        callID: String,
        functionName: String,
        result: String
    ) async throws {
        guard sessionState == .ready, let connection = activeConnection else {
            return
        }
        let payload = try LiveWireCodec.encodeToolResponseSilent(
            callID: callID,
            functionName: functionName,
            result: result
        )
        try await sendJSONPayload(payload, over: connection)
    }

    public func disconnect() async {
        teardownInternal(emitDisconnected: true)
    }

    // MARK: - Actor-Isolated Send Helper

    private func sendPreparedTextIfReady(_ text: String) async throws {
        guard sessionState == .ready, let connection = activeConnection else {
            // Drop real-time media frames while connecting/reconnecting to avoid WS 1007 before setupComplete.
            return
        }
        try await connection.sendText(text)
    }

    // MARK: - Session Lifecycle & Auto-Reconnect

    private func handleStreamTermination(for generation: UInt64) {
        guard generation == sessionGeneration else { return }
        teardownInternal(emitDisconnected: false)
    }

    private func teardownInternal(emitDisconnected: Bool) {
        isIntentionallyDisconnected = true
        receiveTask?.cancel()
        receiveTask = nil

        if let pending = pendingConnection {
            pending.close(code: .normalClosure, reason: "Client disconnected")
            pendingConnection = nil
        }

        if let connection = activeConnection {
            connection.close(code: .normalClosure, reason: "Client disconnected")
            activeConnection = nil
        }

        if emitDisconnected && sessionState != .disconnected {
            transitionState(to: .disconnected)
        } else {
            sessionState = .disconnected
        }

        eventContinuation?.finish()
        eventContinuation = nil
        currentAPIKey = nil
    }

    private func finishWithTerminalFailure(message: String, apiKey: String) {
        if let pending = pendingConnection {
            pending.close(code: .goingAway, reason: nil)
            pendingConnection = nil
        }
        if let active = activeConnection {
            active.close(code: .goingAway, reason: nil)
            activeConnection = nil
        }
        let sanitized = SecretRedactor.redact(message, apiKey: apiKey)
        currentAPIKey = nil
        emit(.error(sanitized))
        transitionState(to: .failed)
        eventContinuation?.finish()
        eventContinuation = nil
    }

    private func runSessionLoop(generation: UInt64) async {
        var attempt = 0
        var clearedStaleHandle = false

        while !Task.isCancelled && !isIntentionallyDisconnected && generation == sessionGeneration {
            guard let config = currentConfig, let apiKey = currentAPIKey else {
                break
            }

            if attempt > 0 {
                if attempt > maxReconnectAttempts {
                    finishWithTerminalFailure(
                        message: "Live Observer exceeded maximum reconnect attempts (\(maxReconnectAttempts)).",
                        apiKey: apiKey
                    )
                    return
                }
                transitionState(to: .reconnecting)
                let delay = computeJitteredBackoffNanoseconds(attempt: attempt)
                if delay > 0 {
                    try? await Task.sleep(nanoseconds: delay)
                }
                if Task.isCancelled || isIntentionallyDisconnected || generation != sessionGeneration {
                    break
                }
            }

            let usedHandle = latestResumptionHandle
            do {
                let (connection, bufferedMessages) = try await openAndHandshake(
                    config: config,
                    apiKey: apiKey,
                    resumptionHandle: usedHandle
                )

                guard !Task.isCancelled, !isIntentionallyDisconnected, generation == sessionGeneration else {
                    connection.close(code: .normalClosure, reason: "Cancelled after handshake")
                    break
                }

                activeConnection = connection
                attempt = 0
                clearedStaleHandle = false
                transitionState(to: .ready)

                // Emit any frames that arrived alongside setupComplete.
                var rolloverRequested = false
                for msg in bufferedMessages {
                    if await processDecodedMessage(msg, generation: generation) {
                        rolloverRequested = true
                    }
                }

                if rolloverRequested {
                    let outcome = await performProactiveRollover(generation: generation)
                    if handleRolloverOutcome(
                        outcome,
                        attempt: &attempt,
                        clearedStaleHandle: &clearedStaleHandle,
                        apiKey: apiKey
                    ) {
                        return
                    }
                    if case .failed = outcome {
                        continue
                    }
                }

                // Continuous receive loop on the active connection.
                while !Task.isCancelled && !isIntentionallyDisconnected && generation == sessionGeneration {
                    guard let currentConn = activeConnection else { break }
                    let frame = try await currentConn.receiveFrame()
                    let decoded = try LiveWireCodec.decodeFrame(frame)
                    let wantsRollover = await processDecodedMessage(decoded, generation: generation)
                    if wantsRollover {
                        let outcome = await performProactiveRollover(generation: generation)
                        if handleRolloverOutcome(
                            outcome,
                            attempt: &attempt,
                            clearedStaleHandle: &clearedStaleHandle,
                            apiKey: apiKey
                        ) {
                            return
                        }
                        if case .failed = outcome {
                            // Break inner receive loop so outer loop runs jittered backoff with incremented `attempt`.
                            break
                        }
                    }
                }
            } catch {
                if Task.isCancelled || isIntentionallyDisconnected || generation != sessionGeneration {
                    break
                }

                let closeInfo: (code: Int, reason: String?)
                if case GeminiClientError.liveConnectionClosed(let code, let reason) = error {
                    closeInfo = (code, reason)
                } else {
                    closeInfo = activeConnection?.currentCloseInfo() ?? (code: 0, reason: nil)
                }
                activeConnection?.close(code: .goingAway, reason: nil)
                activeConnection = nil

                let isNonRetriableProtocolCode = (closeInfo.code == 1007 || closeInfo.code == 1008)

                // If a stale resumption handle triggered 1007/1008, clear it and retry once cleanly.
                if isNonRetriableProtocolCode, let usedHandle, !usedHandle.isEmpty, !clearedStaleHandle {
                    latestResumptionHandle = nil
                    clearedStaleHandle = true
                    attempt += 1
                    continue
                }

                if isNonRetriableProtocolCode || attempt >= maxReconnectAttempts {
                    let failureMessage: String
                    if closeInfo.code > 0 {
                        let detail = closeInfo.reason?.isEmpty == false ? ": \(closeInfo.reason!)" : ""
                        failureMessage = "Live Observer WebSocket closed (code \(closeInfo.code))\(detail)"
                    } else {
                        failureMessage = error.localizedDescription
                    }
                    finishWithTerminalFailure(message: failureMessage, apiKey: apiKey)
                    return
                }

                attempt += 1
            }
        }
    }

    /// Handles rollover outcome; returns `true` iff the session loop must terminate immediately.
    private func handleRolloverOutcome(
        _ outcome: RolloverOutcome,
        attempt: inout Int,
        clearedStaleHandle: inout Bool,
        apiKey: String
    ) -> Bool {
        switch outcome {
        case .succeeded:
            attempt = 0
            clearedStaleHandle = false
            return false

        case .cancelled:
            return true

        case .failed(let closeCode, let reason, let errorMessage, let usedHandle):
            let isProtocolReject = (closeCode == 1007 || closeCode == 1008)
            var retryingAfterClearingStaleHandle = false
            if isProtocolReject && usedHandle && !clearedStaleHandle {
                latestResumptionHandle = nil
                clearedStaleHandle = true
                retryingAfterClearingStaleHandle = true
            }

            // Always increment `attempt` on rollover failure so we NEVER spin in a 0ms reconnect storm!
            attempt += 1

            if (isProtocolReject && !retryingAfterClearingStaleHandle) || attempt > maxReconnectAttempts {
                let detail: String
                if closeCode > 0 {
                    let suffix = reason?.isEmpty == false ? ": \(reason!)" : ""
                    detail = "Live Observer rollover failed (code \(closeCode))\(suffix)"
                } else {
                    detail = errorMessage
                }
                finishWithTerminalFailure(message: detail, apiKey: apiKey)
                return true
            }
            return false
        }
    }

    /// Opens a fresh WebSocket connection, tracks it in `pendingConnection` for leak-free teardown,
    /// enforces a 15s handshake timeout deadline and 64-frame pre-setup cap, and awaits `setupComplete`.
    private func openAndHandshake(
        config: LiveObserverConfig,
        apiKey: String,
        resumptionHandle: String?
    ) async throws -> (any LiveWebSocketConnectionProtocol, [DecodedLiveServerMessage]) {
        try Task.checkCancellation()
        let urlRequest = try buildWebSocketURLRequest(backend: config.backend, apiKey: apiKey)
        let connection = connectionFactory(urlRequest)

        pendingConnection = connection
        defer {
            if let currentPending = pendingConnection as AnyObject?,
               currentPending === (connection as AnyObject) {
                pendingConnection = nil
            }
        }

        let timeoutNanos = handshakeTimeoutNanoseconds
        let timeoutFlag = HandshakeTimeoutFlag()
        let watchdog = Task {
            try? await Task.sleep(nanoseconds: timeoutNanos)
            guard !Task.isCancelled else { return }
            timeoutFlag.markTimedOut()
            connection.close(code: .goingAway, reason: "Handshake timed out")
        }
        defer { watchdog.cancel() }

        connection.resume()

        let setupData = try LiveWireCodec.encodeSetup(config: config, resumptionHandle: resumptionHandle)
        do {
            try await sendJSONPayload(setupData, over: connection)

            var buffered: [DecodedLiveServerMessage] = []
            while true {
                try Task.checkCancellation()
                let frame = try await connection.receiveFrame()
                let decoded = try LiveWireCodec.decodeFrame(frame)
                if decoded.isSetupComplete {
                    if !decoded.events.isEmpty
                        || !decoded.autoAcknowledgements.isEmpty
                        || decoded.resumptionHandle != nil
                        || decoded.goAwayTimeLeftSeconds != nil {
                        buffered.append(decoded)
                    }
                    return (connection, buffered)
                }
                if buffered.count >= Self.maxHandshakeBufferedFrames {
                    throw GeminiClientError.liveConnectionClosed(
                        code: 1009,
                        reason: "Handshake exceeded maximum buffered frames (\(Self.maxHandshakeBufferedFrames)) before setupComplete."
                    )
                }
                buffered.append(decoded)
            }
        } catch {
            let info = connection.currentCloseInfo()
            connection.close(code: .abnormalClosure, reason: nil)
            if timeoutFlag.didTimeOut {
                throw GeminiClientError.networkError("Live Observer WebSocket handshake timed out.")
            }
            if let clientError = error as? GeminiClientError {
                throw clientError
            }
            if info.code > 0 {
                throw GeminiClientError.liveConnectionClosed(code: info.code, reason: info.reason)
            }
            throw error
        }
    }

    /// Proactively opens a replacement WebSocket using the cached `resumptionHandle`
    /// upon receiving `goAway`, swapping connections cleanly with zero session gap.
    private func performProactiveRollover(generation: UInt64) async -> RolloverOutcome {
        guard !Task.isCancelled, !isIntentionallyDisconnected, generation == sessionGeneration else {
            return .cancelled
        }
        guard let config = currentConfig, let apiKey = currentAPIKey else {
            return .cancelled
        }

        let previousConnection = activeConnection
        let handleUsed = latestResumptionHandle
        transitionState(to: .reconnecting)

        do {
            let (replacement, buffered) = try await openAndHandshake(
                config: config,
                apiKey: apiKey,
                resumptionHandle: handleUsed
            )
            guard !Task.isCancelled, !isIntentionallyDisconnected, generation == sessionGeneration else {
                replacement.close(code: .normalClosure, reason: "Cancelled during rollover")
                return .cancelled
            }

            activeConnection = replacement
            previousConnection?.close(code: .goingAway, reason: "Session rolled over via resumption handle")
            transitionState(to: .ready)

            for msg in buffered {
                _ = await processDecodedMessage(msg, generation: generation)
            }
            guard !Task.isCancelled, !isIntentionallyDisconnected, generation == sessionGeneration else {
                return .cancelled
            }
            return .succeeded
        } catch {
            // Re-check generation before touching actor state so a stale rollover failure
            // never tears down or emits errors into a newer `connect()` session.
            guard !Task.isCancelled, !isIntentionallyDisconnected, generation == sessionGeneration else {
                return .cancelled
            }
            previousConnection?.close(code: .goingAway, reason: "Rollover failed; reconnecting")
            activeConnection = nil

            let closeCode: Int
            let reason: String?
            if case GeminiClientError.liveConnectionClosed(let code, let closeReason) = error {
                closeCode = code
                reason = closeReason
            } else {
                closeCode = 0
                reason = nil
            }
            return .failed(
                closeCode: closeCode,
                reason: reason,
                errorMessage: error.localizedDescription,
                usedResumptionHandle: (handleUsed?.isEmpty == false)
            )
        }
    }

    /// Equal-jitter capped exponential backoff (`<= 30s`, overflow-safe `UInt64`).
    private func computeJitteredBackoffNanoseconds(attempt: Int) -> UInt64 {
        guard baseReconnectDelayNanoseconds > 0 else { return 0 }
        let shift = UInt64(min(max(0, attempt - 1), 4))
        let (scaled, overflow) = baseReconnectDelayNanoseconds.multipliedReportingOverflow(by: 1 << shift)
        let capped = overflow ? Self.maxReconnectDelayNanoseconds : min(scaled, Self.maxReconnectDelayNanoseconds)
        guard capped > 0 else { return 0 }
        let half = capped / 2
        return UInt64.random(in: half...capped)
    }

    /// Automatically acknowledges silent non-blocking tools (e.g., `emit_ambient_whisper`),
    /// emits decoded events, updates cached resumption handle, and returns `true` if `goAway` was received.
    /// Guards both before each async ACK and before emitting events against stale session generations.
    @discardableResult
    private func processDecodedMessage(_ decoded: DecodedLiveServerMessage, generation: UInt64) async -> Bool {
        guard !Task.isCancelled, !isIntentionallyDisconnected, generation == sessionGeneration else {
            return false
        }

        if let handle = decoded.resumptionHandle, !handle.isEmpty {
            latestResumptionHandle = handle
        }

        // Immediately send SILENT toolResponse acknowledgements before yielding events so Gemini Live
        // never stalls waiting for a tool response and downstream consumers observe consistent wire state.
        for ack in decoded.autoAcknowledgements {
            guard !Task.isCancelled, !isIntentionallyDisconnected, generation == sessionGeneration else {
                return false
            }
            try? await sendToolResponseSilent(
                callID: ack.callID,
                functionName: ack.functionName,
                result: ack.result
            )
        }

        // Re-verify session generation after any suspension inside `sendToolResponseSilent` so a
        // disconnected or replaced session never leaks stale events into a newer stream.
        guard !Task.isCancelled, !isIntentionallyDisconnected, generation == sessionGeneration else {
            return false
        }

        let keyForRedaction = currentAPIKey ?? ""
        let allowProactiveWhispers = currentConfig?.enableProactiveWhispers ?? true
        for event in decoded.events {
            if case .ambientWhisper = event, !allowProactiveWhispers {
                continue
            }
            if case .error(let msg) = event {
                emit(.error(SecretRedactor.redact(msg, apiKey: keyForRedaction)))
            } else {
                emit(event)
            }
        }
        return decoded.events.contains { event in
            if case .goAway = event { return true }
            return false
        }
    }

    private func buildWebSocketURLRequest(backend: APIBackend, apiKey: String) throws -> URLRequest {
        guard let url = URL(string: backend.liveWebSocketURLString) else {
            throw GeminiClientError.invalidURL
        }
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        return request
    }

    private func sendJSONPayload(_ data: Data, over connection: any LiveWebSocketConnectionProtocol) async throws {
        let text = String(decoding: data, as: UTF8.self)
        try await connection.sendText(text)
    }

    private func transitionState(to newState: LiveSessionState) {
        guard sessionState != newState else { return }
        sessionState = newState
        emit(.stateChanged(newState))
    }

    private func emit(_ event: LiveObserverEvent) {
        eventContinuation?.yield(event)
    }
}

private final class HandshakeTimeoutFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var timedOut = false

    func markTimedOut() {
        lock.withLock { timedOut = true }
    }

    var didTimeOut: Bool {
        lock.withLock { timedOut }
    }
}
