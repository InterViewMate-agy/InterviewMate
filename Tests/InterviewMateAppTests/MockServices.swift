import AppKit
import Foundation
import InterviewMateCore
import InterviewMatePlatform
@testable import InterviewMateUI
import os
import SwiftUI

// MARK: - Deterministic Async Coordination Helpers

actor AsyncGate {
    private var isOpen = false
    private var enteredCount = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var enterWaiters: [CheckedContinuation<Void, Never>] = []

    init(initiallyOpen: Bool = false) {
        self.isOpen = initiallyOpen
    }

    func wait() async {
        enteredCount += 1
        let pendingEnter = enterWaiters
        enterWaiters.removeAll()
        for waiter in pendingEnter {
            waiter.resume()
        }

        if isOpen { return }
        await withCheckedContinuation { cont in
            waiters.append(cont)
        }
    }

    func waitUntilEntered(atLeast count: Int = 1) async {
        while enteredCount < count {
            await withCheckedContinuation { cont in
                enterWaiters.append(cont)
            }
        }
    }

    func open() {
        isOpen = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.resume()
        }
    }

    func reset(open: Bool = false) {
        isOpen = open
        enteredCount = 0
    }
}

@MainActor
func waitUntil(
    timeoutSeconds: TimeInterval = 2.5,
    condition: @escaping @MainActor () -> Bool
) async -> Bool {
    let deadline = Date().addingTimeInterval(timeoutSeconds)
    while Date() < deadline {
        if condition() {
            return true
        }
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
}

// MARK: - Minimal Valid 1x1 JPEG Fixture

enum TestMediaFixture {
    /// Minimal valid JPEG bytes that CGImageSource can decode into a thumbnail without touching disk.
    static let tinyJPEG: Data = {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 4,
            pixelsHigh: 4,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )
        return rep?.representation(using: .jpeg, properties: [.compressionFactor: 0.7]) ?? Data([0xFF, 0xD8, 0xFF, 0xD9])
    }()
}

// MARK: - Core Service Mocks

final class MockGeminiClient: GeminiClientProtocol, @unchecked Sendable {
    typealias StreamHandler = @Sendable (GeminiRequest, String) -> AsyncThrowingStream<GeminiStreamChunk, Error>
    typealias GenerateHandler = @Sendable (GeminiRequest, String) async throws -> GeminiResponse

    private struct State {
        var recordedRequests: [GeminiRequest] = []
        var recordedGenerateRequests: [GeminiRequest] = []
        var recordedStreamRequests: [GeminiRequest] = []
        var listModelsCallCount: Int = 0
        var streamInvocationCount: Int = 0
        var modelsToReturn: [GeminiModel] = GeminiModel.curatedPresets + GeminiModel.curatedLivePresets
        var streamHandler: StreamHandler?
        var generateHandler: GenerateHandler?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var recordedRequests: [GeminiRequest] {
        state.withLock { $0.recordedRequests }
    }

    var recordedGenerateRequests: [GeminiRequest] {
        state.withLock { $0.recordedGenerateRequests }
    }

    var recordedStreamRequests: [GeminiRequest] {
        state.withLock { $0.recordedStreamRequests }
    }

    var streamInvocationCount: Int {
        state.withLock { $0.streamInvocationCount }
    }

    var listModelsCallCount: Int {
        state.withLock { $0.listModelsCallCount }
    }

    func setStreamHandler(_ handler: @escaping StreamHandler) {
        state.withLock { $0.streamHandler = handler }
    }

    func setGenerateHandler(_ handler: @escaping GenerateHandler) {
        state.withLock { $0.generateHandler = handler }
    }

    func listModels(apiKey: String, backend: APIBackend) async throws -> [GeminiModel] {
        state.withLock { $0.listModelsCallCount += 1 }
        return state.withLock { $0.modelsToReturn }
    }

    func generateContent(_ request: GeminiRequest, apiKey: String) async throws -> GeminiResponse {
        let handler = state.withLock { s -> GenerateHandler? in
            s.recordedRequests.append(request)
            s.recordedGenerateRequests.append(request)
            return s.generateHandler
        }
        if let handler {
            return try await handler(request, apiKey)
        }
        return GeminiResponse(
            text: "Mock generated response",
            modelVersion: request.modelID,
            interactionID: request.preferInteractionsAPI ? "v1_mock_anchor_\(request.modelID)" : nil
        )
    }

    func streamGenerateContent(_ request: GeminiRequest, apiKey: String) -> AsyncThrowingStream<GeminiStreamChunk, Error> {
        let handler = state.withLock { s -> StreamHandler? in
            s.recordedRequests.append(request)
            s.recordedStreamRequests.append(request)
            s.streamInvocationCount += 1
            return s.streamHandler
        }
        if let handler {
            return handler(request, apiKey)
        }
        return AsyncThrowingStream { continuation in
            continuation.yield(
                GeminiStreamChunk(
                    textDelta: "Mock answer for \(request.modelID)",
                    finishReason: "STOP",
                    usage: GeminiUsage(totalTokenCount: 42),
                    modelVersion: request.modelID,
                    interactionID: request.preferInteractionsAPI ? "v1_mock_turn_\(request.modelID)" : nil
                )
            )
            continuation.finish()
        }
    }
}

final class MockGeminiLiveClient: GeminiLiveClientProtocol, @unchecked Sendable {
    struct ToolResponseRecord: Sendable, Equatable {
        let callID: String
        let functionName: String
        let result: String
    }

    private struct State {
        var connectCount: Int = 0
        var disconnectCount: Int = 0
        var lastConfig: LiveObserverConfig?
        var sentAudioChunks: [Data] = []
        var sentVideoFrames: [Data] = []
        var sentContextUpdates: [String] = []
        var sentToolResponses: [ToolResponseRecord] = []
        var activeContinuation: AsyncStream<LiveObserverEvent>.Continuation?
        var connectGate: AsyncGate?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var connectCount: Int { state.withLock { $0.connectCount } }
    var disconnectCount: Int { state.withLock { $0.disconnectCount } }
    var lastConfig: LiveObserverConfig? { state.withLock { $0.lastConfig } }
    var sentAudioChunks: [Data] { state.withLock { $0.sentAudioChunks } }
    var sentVideoFrames: [Data] { state.withLock { $0.sentVideoFrames } }
    var sentContextUpdates: [String] { state.withLock { $0.sentContextUpdates } }
    var sentToolResponses: [ToolResponseRecord] { state.withLock { $0.sentToolResponses } }

    func setConnectGate(_ gate: AsyncGate?) {
        state.withLock { $0.connectGate = gate }
    }

    func emit(_ event: LiveObserverEvent) {
        let continuation = state.withLock { $0.activeContinuation }
        continuation?.yield(event)
    }

    func finishStream() {
        let continuation = state.withLock { s -> AsyncStream<LiveObserverEvent>.Continuation? in
            let current = s.activeContinuation
            s.activeContinuation = nil
            return current
        }
        continuation?.finish()
    }

    func connect(config: LiveObserverConfig, apiKey: String) async throws -> AsyncStream<LiveObserverEvent> {
        let gate = state.withLock { s -> AsyncGate? in
            s.connectCount += 1
            s.lastConfig = config
            return s.connectGate
        }
        if let gate {
            await gate.wait()
        }
        let (stream, continuation) = AsyncStream.makeStream(of: LiveObserverEvent.self)
        state.withLock { $0.activeContinuation = continuation }
        return stream
    }

    func sendAudioPCM16k(_ pcm16LEData: Data) async throws {
        state.withLock { $0.sentAudioChunks.append(pcm16LEData) }
    }

    func sendVideoFrameJPEG(_ jpegData: Data) async throws {
        state.withLock { $0.sentVideoFrames.append(jpegData) }
    }

    func sendContextUpdate(_ text: String) async throws {
        state.withLock { $0.sentContextUpdates.append(text) }
    }

    func sendToolResponseSilent(callID: String, functionName: String, result: String) async throws {
        state.withLock {
            $0.sentToolResponses.append(
                ToolResponseRecord(callID: callID, functionName: functionName, result: result)
            )
        }
    }

    func disconnect() async {
        let continuation = state.withLock { s -> AsyncStream<LiveObserverEvent>.Continuation? in
            s.disconnectCount += 1
            let current = s.activeContinuation
            s.activeContinuation = nil
            return current
        }
        continuation?.finish()
    }
}

final class MockSecretStore: SecretStoreProtocol, @unchecked Sendable {
    private struct State {
        var apiKey: String?
        var loadCount: Int = 0
    }

    private let state: OSAllocatedUnfairLock<State>

    init(initialAPIKey: String? = "AIzaMockUnitTestKey12345") {
        self.state = OSAllocatedUnfairLock(initialState: State(apiKey: initialAPIKey))
    }

    var loadCount: Int { state.withLock { $0.loadCount } }

    func saveAPIKey(_ key: String) throws {
        state.withLock { $0.apiKey = key }
    }

    func loadAPIKey() throws -> String? {
        state.withLock { s in
            s.loadCount += 1
            return s.apiKey
        }
    }

    func deleteAPIKey() throws {
        state.withLock { $0.apiKey = nil }
    }
}

final class MockSettingsStore: SettingsStoreProtocol, @unchecked Sendable {
    private let state: OSAllocatedUnfairLock<AppSettings>

    init(initial: AppSettings = .default) {
        self.state = OSAllocatedUnfairLock(initialState: initial)
    }

    func load() -> AppSettings {
        state.withLock { $0 }
    }

    func save(_ settings: AppSettings) {
        state.withLock { $0 = settings }
    }

    func reset() {
        state.withLock { $0 = .default }
    }
}

enum MockPersistenceError: Error, LocalizedError {
    case simulatedDiskFailure

    var errorDescription: String? { "Simulated disk write failure" }
}

final class MockMemoryStore: MemoryStoreProtocol, @unchecked Sendable {
    private struct State {
        var globalMemory: GlobalMemory = .empty
        var sessions: [UUID: InterviewSessionMemory] = [:]
        var activeID: UUID?
        var shouldThrowOnSaveGlobalMemory: Bool = false
        var listSessionsCallCount: Int = 0
        var saveSessionDelaySeconds: TimeInterval = 0
        var onEnterSaveSession: (@Sendable () -> Void)?
        var onExitSaveSession: (@Sendable () -> Void)?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var shouldThrowOnSaveGlobalMemory: Bool {
        get { state.withLock { $0.shouldThrowOnSaveGlobalMemory } }
        set { state.withLock { $0.shouldThrowOnSaveGlobalMemory = newValue } }
    }

    var listSessionsCallCount: Int { state.withLock { $0.listSessionsCallCount } }

    func setSaveSessionTiming(
        delaySeconds: TimeInterval,
        onEnter: (@Sendable () -> Void)? = nil,
        onExit: (@Sendable () -> Void)? = nil
    ) {
        state.withLock { s in
            s.saveSessionDelaySeconds = delaySeconds
            s.onEnterSaveSession = onEnter
            s.onExitSaveSession = onExit
        }
    }

    func loadGlobalMemory() throws -> GlobalMemory {
        state.withLock { $0.globalMemory }
    }

    func saveGlobalMemory(_ memory: GlobalMemory) throws {
        try state.withLock { s in
            if s.shouldThrowOnSaveGlobalMemory {
                throw MockPersistenceError.simulatedDiskFailure
            }
            s.globalMemory = memory
        }
    }

    func listSessions() throws -> [InterviewSessionSummary] {
        state.withLock { s in
            s.listSessionsCallCount += 1
            return s.sessions.values
                .sorted { $0.updatedAt > $1.updatedAt }
                .map(\.summary)
        }
    }

    func loadSession(id: UUID) throws -> InterviewSessionMemory? {
        state.withLock { $0.sessions[id] }
    }

    func saveSession(_ session: InterviewSessionMemory) throws {
        let (delay, onEnter, onExit) = state.withLock { s in
            (s.saveSessionDelaySeconds, s.onEnterSaveSession, s.onExitSaveSession)
        }
        onEnter?()
        if delay > 0 {
            Thread.sleep(forTimeInterval: delay)
        }
        state.withLock { $0.sessions[session.id] = session }
        onExit?()
    }

    func deleteSession(id: UUID) throws {
        state.withLock { s in
            s.sessions.removeValue(forKey: id)
            if s.activeID == id { s.activeID = nil }
        }
    }

    func activeSessionID() throws -> UUID? {
        state.withLock { $0.activeID }
    }

    func setActiveSessionID(_ id: UUID?) throws {
        state.withLock { $0.activeID = id }
    }

    @discardableResult
    func migrateFromInterviewContextIfNeeded(_ context: InterviewContext) throws -> InterviewSessionMemory? {
        nil
    }
}

final class MockMemoryOrchestrator: MemoryOrchestratorProtocol, @unchecked Sendable {
    private struct State {
        var prepBriefCallCount: Int = 0
        var promotionCallCount: Int = 0
        var liveMemoryDeltaCallCount: Int = 0
        var documentExtractionCallCount: Int = 0
        var lastExtractedDocument: ContextDocumentRecord?
        var lastPreviousDocument: ContextDocumentRecord?
        var lastBackend: APIBackend?
        var prepBriefGate: AsyncGate?
        var promotionGate: AsyncGate?
        var cvExtractionGate: AsyncGate?
        var prepBriefResult: PrepBrief?
        var promotionResults: [MemoryPromotionCandidate] = []
        var cvExtractionResults: [MemoryPromotionCandidate] = []
        var documentExtractionResults: [MemoryPromotionCandidate] = []
        var liveDeltaResult: LocalMemoryDelta = LocalMemoryDelta()
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let helper = BootstrapMemoryOrchestrator()

    var prepBriefCallCount: Int { state.withLock { $0.prepBriefCallCount } }
    var promotionCallCount: Int { state.withLock { $0.promotionCallCount } }
    var liveMemoryDeltaCallCount: Int { state.withLock { $0.liveMemoryDeltaCallCount } }
    var documentExtractionCallCount: Int { state.withLock { $0.documentExtractionCallCount } }
    var lastExtractedDocument: ContextDocumentRecord? { state.withLock { $0.lastExtractedDocument } }
    var lastPreviousDocument: ContextDocumentRecord? { state.withLock { $0.lastPreviousDocument } }
    var lastBackend: APIBackend? { state.withLock { $0.lastBackend } }

    func setDocumentExtractionResults(_ results: [MemoryPromotionCandidate]) {
        state.withLock { $0.documentExtractionResults = results }
    }

    func setPrepBrief(gate: AsyncGate?, result: PrepBrief?) {
        state.withLock { s in
            s.prepBriefGate = gate
            s.prepBriefResult = result
        }
    }

    func setPromotion(gate: AsyncGate?, results: [MemoryPromotionCandidate]) {
        state.withLock { s in
            s.promotionGate = gate
            s.promotionResults = results
        }
    }

    func setCVExtraction(gate: AsyncGate?, results: [MemoryPromotionCandidate]) {
        state.withLock { s in
            s.cvExtractionGate = gate
            s.cvExtractionResults = results
        }
    }

    func setLiveDeltaResult(_ delta: LocalMemoryDelta) {
        state.withLock { $0.liveDeltaResult = delta }
    }

    func generatePrepBrief(
        global: GlobalMemory,
        session: InterviewSessionMemory,
        model: GeminiModel,
        apiKey: String
    ) async throws -> PrepBrief {
        try await generatePrepBrief(global: global, session: session, model: model, backend: .geminiDeveloper, apiKey: apiKey)
    }

    func generatePrepBrief(
        global: GlobalMemory,
        session: InterviewSessionMemory,
        model: GeminiModel,
        backend: APIBackend,
        apiKey: String
    ) async throws -> PrepBrief {
        let (gate, override) = state.withLock { s -> (AsyncGate?, PrepBrief?) in
            s.prepBriefCallCount += 1
            s.lastBackend = backend
            return (s.prepBriefGate, s.prepBriefResult)
        }
        if let gate {
            await gate.wait()
        }
        if let override {
            return override
        }
        return PrepBrief(
            topicCheatsheets: [TopicCheatsheet(topic: "Mock Topic", keyAngles: ["Angle 1"])],
            customPrepNotes: session.prepBrief?.customPrepNotes ?? "",
            modelID: model.id
        )
    }

    func extractProfileCandidatesFromCV(
        cvText: String,
        existingGlobal: GlobalMemory,
        model: GeminiModel,
        apiKey: String
    ) async throws -> [MemoryPromotionCandidate] {
        []
    }

    func extractProfileCandidatesFromCV(
        cvText: String,
        existingGlobal: GlobalMemory,
        model: GeminiModel,
        backend: APIBackend,
        apiKey: String
    ) async throws -> [MemoryPromotionCandidate] {
        let (gate, results) = state.withLock { s -> (AsyncGate?, [MemoryPromotionCandidate]) in
            s.lastBackend = backend
            return (s.cvExtractionGate, s.cvExtractionResults)
        }
        if let gate {
            await gate.wait()
        }
        return results
    }

    func extractLiveMemoryDelta(
        session: InterviewSessionMemory,
        recentTranscript: [TranscriptSegment],
        latestAnswer: SuggestedAnswer?,
        apiKey: String
    ) async throws -> LocalMemoryDelta {
        try await extractLiveMemoryDelta(
            session: session,
            recentTranscript: recentTranscript,
            latestAnswer: latestAnswer,
            backend: .geminiDeveloper,
            apiKey: apiKey
        )
    }

    func extractLiveMemoryDelta(
        session: InterviewSessionMemory,
        recentTranscript: [TranscriptSegment],
        latestAnswer: SuggestedAnswer?,
        backend: APIBackend,
        apiKey: String
    ) async throws -> LocalMemoryDelta {
        state.withLock { s in
            s.liveMemoryDeltaCallCount += 1
            s.lastBackend = backend
            return s.liveDeltaResult
        }
    }

    func generatePromotionCandidates(
        global: GlobalMemory,
        session: InterviewSessionMemory,
        model: GeminiModel,
        apiKey: String
    ) async throws -> [MemoryPromotionCandidate] {
        try await generatePromotionCandidates(
            global: global,
            session: session,
            model: model,
            backend: .geminiDeveloper,
            apiKey: apiKey
        )
    }

    func generatePromotionCandidates(
        global: GlobalMemory,
        session: InterviewSessionMemory,
        model: GeminiModel,
        backend: APIBackend,
        apiKey: String
    ) async throws -> [MemoryPromotionCandidate] {
        let (gate, results) = state.withLock { s -> (AsyncGate?, [MemoryPromotionCandidate]) in
            s.promotionCallCount += 1
            s.lastBackend = backend
            return (s.promotionGate, s.promotionResults)
        }
        if let gate {
            await gate.wait()
        }
        return results
    }

    func extractContextUpdatesFromDocument(
        document: ContextDocumentRecord,
        previousDocument: ContextDocumentRecord?,
        existingGlobal: GlobalMemory,
        model: GeminiModel,
        backend: APIBackend,
        apiKey: String
    ) async throws -> [MemoryPromotionCandidate] {
        state.withLock { s in
            s.documentExtractionCallCount += 1
            s.lastExtractedDocument = document
            s.lastPreviousDocument = previousDocument
            s.lastBackend = backend
            return s.documentExtractionResults
        }
    }

    func commitApprovedPromotions(
        candidates: [MemoryPromotionCandidate],
        into global: GlobalMemory
    ) -> GlobalMemory {
        helper.commitApprovedPromotions(candidates: candidates, into: global)
    }

    func applyLiveDelta(
        _ delta: LocalMemoryDelta,
        to memory: LiveLocalMemory
    ) -> LiveLocalMemory {
        helper.applyLiveDelta(delta, to: memory)
    }
}

// MARK: - Platform Service Mocks

@MainActor
final class MockStealthWindowGuard: StealthWindowGuarding {
    var started = false
    var enforceCount = 0
    var nextAuditCompliant = true
    var auditGate: AsyncGate?

    func start() { started = true }
    func stop() { started = false }
    func enforceAllWindows() { enforceCount += 1 }

    func runSelfAudit(includeVisualCaptureTest: Bool) async -> StealthAuditReport {
        if let gate = auditGate {
            auditGate = nil
            await gate.wait()
        }
        let compliant = nextAuditCompliant
        return StealthAuditReport(
            activationPolicyIsAccessory: compliant,
            lsUIElementEnabled: true,
            windows: [
                WindowStealthSnapshot(
                    id: 101,
                    title: "",
                    windowClass: compliant ? "StealthPanel" : "MaintenanceWindow",
                    nsSharingTypeRaw: compliant ? 0 : 1,
                    cgSharingState: compliant ? 0 : 1,
                    layer: 3,
                    isOnScreen: true,
                    isStealthCompliant: compliant
                ),
            ],
            allWindowsCompliant: compliant,
            visualCapturePassed: includeVisualCaptureTest ? compliant : nil,
            notes: [compliant ? "Mock stealth compliant" : "Mock maintenance visible"]
        )
    }
}

@MainActor
final class MockMaintenanceWindowController: MaintenanceWindowControlling {
    var isVisible: Bool = true
    var showCount: Int = 0
    var hideCount: Int = 0
    var closeCount: Int = 0
    var hasContentView: Bool = false
    var onWindowWillClose: (@MainActor () -> Void)?

    func setContentView(_ view: AnyView) {
        hasContentView = true
    }

    func show() {
        isVisible = true
        showCount += 1
    }

    func hide() {
        isVisible = false
        hideCount += 1
    }

    func close() {
        isVisible = false
        closeCount += 1
        onWindowWillClose?()
    }
}

@MainActor
final class MockStealthWindowController: StealthWindowControlling {
    var isVisible: Bool = true
    var isClickThrough: Bool = false
    var panelOpacity: Double = 0.88
    var allowsKeyInput: Bool = false
    var panelFrame: CGRect = CGRect(x: 100, y: 100, width: 780, height: 560)
    var layoutPreset: StealthLayoutPreset = .standardHUD
    var currentAnchorPreset: StealthAnchorPreset = .topRight
    var onHoverChanged: (@MainActor (Bool) -> Void)?
    var allowsKeyInputHistory: [Bool] = []
    var opacityHistory: [Double] = []
    var layoutPresetHistory: [StealthLayoutPreset] = []
    var anchorPresetHistory: [StealthAnchorPreset] = []
    var currentDisplayID: UInt32? = 1
    var displaysToReturn: [DisplayDescriptor] = [
        DisplayDescriptor(id: 1, name: "Built-in Retina Display", width: 1512, height: 982, scaleFactor: 2.0, isPrimary: true, isBuiltIn: true),
        DisplayDescriptor(id: 2, name: "External Studio Display", width: 2560, height: 1440, scaleFactor: 2.0, isPrimary: false, isBuiltIn: false),
    ]
    var movedDisplayModes: [DisplaySelectionMode] = []
    var moveToNextDisplayCount: Int = 0

    func setContentView(_ view: NSView) {}
    func show() { isVisible = true }
    func hide() { isVisible = false }
    func toggle() { isVisible.toggle() }
    func setClickThrough(_ enabled: Bool) { isClickThrough = enabled }
    func setOpacity(_ opacity: Double) {
        panelOpacity = opacity
        opacityHistory.append(opacity)
    }
    func setOpacity(_ opacity: Double, animated: Bool, duration: TimeInterval) {
        setOpacity(opacity)
    }
    func setAllowsKeyInput(_ allowed: Bool) {
        allowsKeyInput = allowed
        allowsKeyInputHistory.append(allowed)
    }
    func setPanelLevel(_ level: StealthPanelLevel) {}
    func moveBy(dx: CGFloat, dy: CGFloat) {
        panelFrame.origin.x += dx
        panelFrame.origin.y += dy
    }
    func nudge(dx: CGFloat, dy: CGFloat) { moveBy(dx: dx, dy: dy) }
    @discardableResult
    func cycleAnchorPreset() -> StealthAnchorPreset {
        let all = StealthAnchorPreset.allCases
        if let idx = all.firstIndex(of: currentAnchorPreset) {
            currentAnchorPreset = all[(idx + 1) % all.count]
        } else {
            currentAnchorPreset = .topCenter
        }
        anchorPresetHistory.append(currentAnchorPreset)
        return currentAnchorPreset
    }
    func setAnchorPreset(_ preset: StealthAnchorPreset, animated: Bool) {
        currentAnchorPreset = preset
        anchorPresetHistory.append(preset)
    }
    func setLayoutPreset(_ preset: StealthLayoutPreset) {
        layoutPreset = preset
        layoutPresetHistory.append(preset)
    }
    func setLayoutPreset(_ preset: StealthLayoutPreset, animated: Bool) {
        setLayoutPreset(preset)
    }

    func availableDisplays() -> [DisplayDescriptor] {
        displaysToReturn
    }

    @discardableResult
    func moveToNextDisplay() -> DisplayDescriptor? {
        moveToNextDisplayCount += 1
        guard !displaysToReturn.isEmpty else { return nil }
        if let current = currentDisplayID,
           let idx = displaysToReturn.firstIndex(where: { $0.id == current }) {
            let next = displaysToReturn[(idx + 1) % displaysToReturn.count]
            currentDisplayID = next.id
            return next
        }
        let first = displaysToReturn[0]
        currentDisplayID = first.id
        return first
    }

    func moveToDisplay(mode: DisplaySelectionMode) {
        movedDisplayModes.append(mode)
        switch mode {
        case .followActive:
            break
        case .primaryDisplay:
            currentDisplayID = displaysToReturn.first(where: \.isPrimary)?.id ?? displaysToReturn.first?.id
        case .specific(let displayID):
            if displaysToReturn.contains(where: { $0.id == displayID }) {
                currentDisplayID = displayID
            } else {
                currentDisplayID = displaysToReturn.first(where: \.isPrimary)?.id ?? displaysToReturn.first?.id
            }
        }
    }
}

final class MockScreenCaptureService: ScreenCaptureServiceProtocol, @unchecked Sendable {
    private struct State {
        var singleShotCalls: Int = 0
        var dualShotCalls: Int = 0
        var gatedMaxWidth: Int?
        var captureGate: AsyncGate?
        var dualShotGate: AsyncGate?
        var nextSingleShotBytes: Data = TestMediaFixture.tinyJPEG
        var captureTargetModes: [ScreenCaptureTargetMode] = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var singleShotCalls: Int { state.withLock { $0.singleShotCalls } }
    var dualShotCalls: Int { state.withLock { $0.dualShotCalls } }
    var captureTargetModes: [ScreenCaptureTargetMode] { state.withLock { $0.captureTargetModes } }

    func setCaptureTargetMode(_ mode: ScreenCaptureTargetMode) {
        state.withLock { $0.captureTargetModes.append(mode) }
    }

    func setCaptureGate(_ gate: AsyncGate?, forMaxWidth maxWidth: Int? = nil) {
        state.withLock { s in
            s.captureGate = gate
            s.gatedMaxWidth = maxWidth
        }
    }

    func setDualShotGate(_ gate: AsyncGate?) {
        state.withLock { $0.dualShotGate = gate }
    }

    func setNextSingleShotBytes(_ data: Data) {
        state.withLock { $0.nextSingleShotBytes = data }
    }

    func captureActiveDisplayJPEG(maxWidth: Int, quality: Double) async throws -> Data {
        let (gate, payload) = state.withLock { s -> (AsyncGate?, Data) in
            s.singleShotCalls += 1
            let shouldGate = s.captureGate != nil && (s.gatedMaxWidth == nil || s.gatedMaxWidth == maxWidth)
            let gateToAwait = shouldGate ? s.captureGate : nil
            if shouldGate {
                // One-shot gate: only suspend the targeted in-flight capture call
                s.captureGate = nil
                s.gatedMaxWidth = nil
            }
            return (gateToAwait, s.nextSingleShotBytes)
        }
        if let gate {
            await gate.wait()
        }
        return payload
    }

    func captureDualResolutionJPEG(
        observerMaxWidth: Int,
        observerQuality: Double,
        reasonerMaxWidth: Int,
        reasonerQuality: Double
    ) async throws -> (observerJPEG: Data, reasonerJPEG: Data) {
        let gate = state.withLock { s -> AsyncGate? in
            s.dualShotCalls += 1
            let g = s.dualShotGate
            s.dualShotGate = nil
            return g
        }
        if let gate {
            await gate.wait()
        }
        return (TestMediaFixture.tinyJPEG, TestMediaFixture.tinyJPEG)
    }
}

final class MockScreenWatcher: ContinuousScreenWatcherProtocol, @unchecked Sendable {
    private struct State {
        var startCount: Int = 0
        var stopCount: Int = 0
        var continuation: AsyncStream<DiffGatedFrame>.Continuation?
        var captureTargetModes: [ScreenCaptureTargetMode] = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var startCount: Int { state.withLock { $0.startCount } }
    var stopCount: Int { state.withLock { $0.stopCount } }
    var captureTargetModes: [ScreenCaptureTargetMode] { state.withLock { $0.captureTargetModes } }

    func setCaptureTargetMode(_ mode: ScreenCaptureTargetMode) {
        state.withLock { $0.captureTargetModes.append(mode) }
    }

    func start(mode: VisionTriggerMode, fps: Double, diffThreshold: Double) async throws -> AsyncStream<DiffGatedFrame> {
        let (stream, continuation) = AsyncStream.makeStream(of: DiffGatedFrame.self)
        state.withLock { s in
            s.startCount += 1
            s.continuation = continuation
        }
        return stream
    }

    func triggerSingleShotInspection(reason: String) async throws -> DiffGatedFrame {
        DiffGatedFrame(
            observerJPEG: TestMediaFixture.tinyJPEG,
            reasonerJPEG: TestMediaFixture.tinyJPEG,
            changedRatio: 1.0,
            meanAbsDiff: 25.0,
            triggerReason: reason
        )
    }

    func stop() async {
        let cont = state.withLock { s -> AsyncStream<DiffGatedFrame>.Continuation? in
            s.stopCount += 1
            let current = s.continuation
            s.continuation = nil
            return current
        }
        cont?.finish()
    }

    func latestReasonerJPEG() async -> Data? { nil }
}

final class MockContextMonitor: ContextMonitorServiceProtocol, @unchecked Sendable {
    private struct State {
        var startCount: Int = 0
        var stopCount: Int = 0
        var continuation: AsyncStream<ContextUpdateEvent>.Continuation?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func currentActiveWindow() async -> ActiveWindowContext? { nil }
    func currentClipboardText() async -> ClipboardContext? { nil }

    func startMonitoring(includeClipboard: Bool, includeActiveWindow: Bool) -> AsyncStream<ContextUpdateEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: ContextUpdateEvent.self)
        state.withLock { s in
            s.startCount += 1
            s.continuation = continuation
        }
        return stream
    }

    func stopMonitoring() {
        let cont = state.withLock { s -> AsyncStream<ContextUpdateEvent>.Continuation? in
            s.stopCount += 1
            let current = s.continuation
            s.continuation = nil
            return current
        }
        cont?.finish()
    }
}

final class MockRawAudioStreamService: RawAudioStreamServiceProtocol, @unchecked Sendable {
    private struct State {
        var startCount: Int = 0
        var stopCount: Int = 0
        var continuation: AsyncStream<RawAudioChunk>.Continuation?
        var recentWAV: Data?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var startCount: Int { state.withLock { $0.startCount } }
    var stopCount: Int { state.withLock { $0.stopCount } }

    func emit(_ chunk: RawAudioChunk) {
        let cont = state.withLock { $0.continuation }
        cont?.yield(chunk)
    }

    func start(mode: AudioSourceMode) async throws -> AsyncStream<RawAudioChunk> {
        let (stream, continuation) = AsyncStream.makeStream(of: RawAudioChunk.self)
        state.withLock { s in
            s.startCount += 1
            s.continuation = continuation
        }
        return stream
    }

    func stop() async {
        let cont = state.withLock { s -> AsyncStream<RawAudioChunk>.Continuation? in
            s.stopCount += 1
            let current = s.continuation
            s.continuation = nil
            return current
        }
        cont?.finish()
    }

    func recentAudioWAV(seconds: Double) async -> Data? {
        state.withLock { $0.recentWAV }
    }
}

final class MockLiveTranscriptionService: LiveTranscriptionServiceProtocol, @unchecked Sendable {
    private struct State {
        var startCount: Int = 0
        var stopCount: Int = 0
        var continuation: AsyncStream<TranscriptUpdate>.Continuation?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func start(
        mode: AudioSourceMode,
        localeIdentifier: String,
        preferOnDevice: Bool
    ) async throws -> AsyncStream<TranscriptUpdate> {
        let (stream, continuation) = AsyncStream.makeStream(of: TranscriptUpdate.self)
        state.withLock { s in
            s.startCount += 1
            s.continuation = continuation
        }
        return stream
    }

    func stop() async {
        let cont = state.withLock { s -> AsyncStream<TranscriptUpdate>.Continuation? in
            s.stopCount += 1
            let current = s.continuation
            s.continuation = nil
            return current
        }
        cont?.finish()
    }

    func recentAudioWAV(seconds: Double) async -> Data? { nil }
}

final class MockHotKeyService: GlobalHotKeyServiceProtocol, @unchecked Sendable {
    @MainActor
    func registerDefaults(handler: @escaping @MainActor (GlobalHotKeyAction) -> Void) throws {}

    @MainActor
    func unregisterAll() {}
}

final class MockPermissionsService: PermissionsServiceProtocol, @unchecked Sendable {
    private let snapshot: PermissionsSnapshot

    init(
        snapshot: PermissionsSnapshot = PermissionsSnapshot(
            screenRecording: .granted,
            systemAudio: .granted,
            microphone: .granted,
            speechRecognition: .granted
        )
    ) {
        self.snapshot = snapshot
    }

    func currentStatus() -> PermissionsSnapshot { snapshot }
    func requestMicrophone() async -> Bool { true }
    func requestSpeechRecognition() async -> Bool { true }
    func requestScreenRecording() -> Bool { true }
    @MainActor func openSystemSettings(for pane: PrivacySettingsPane) {}
}

final class MockDocumentImportService: DocumentImportServiceProtocol, @unchecked Sendable {
    private struct State {
        var pickGate: AsyncGate?
        var pickCallCount: Int = 0
        var nextExtractedDocument: ImportedDocument?
        var nextPickedDocument: ImportedDocument?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var pickCallCount: Int { state.withLock { $0.pickCallCount } }

    func setPickGate(_ gate: AsyncGate?) {
        state.withLock { $0.pickGate = gate }
    }

    func setNextExtractedDocument(_ doc: ImportedDocument?) {
        state.withLock { $0.nextExtractedDocument = doc }
    }

    func setNextPickedDocument(_ doc: ImportedDocument?) {
        state.withLock { $0.nextPickedDocument = doc }
    }

    func extractText(from url: URL) async throws -> ImportedDocument {
        if let custom = state.withLock({ $0.nextExtractedDocument }) {
            return custom
        }
        return ImportedDocument(filename: url.lastPathComponent, fileExtension: url.pathExtension, text: "Mock CV Content")
    }

    @MainActor
    func pickAndImportDocument(allowedWhenLive: Bool) async throws -> ImportedDocument {
        state.withLock { $0.pickCallCount += 1 }
        guard allowedWhenLive else {
            throw DocumentImportError.blockedWhileLive
        }
        let gate = state.withLock { $0.pickGate }
        if let gate {
            await gate.wait()
        }
        if let custom = state.withLock({ $0.nextPickedDocument }) {
            return custom
        }
        return ImportedDocument(filename: "resume.pdf", fileExtension: "pdf", text: "Staff Engineer CV", pageCount: 1)
    }
}

// MARK: - Complete ViewModel Test Harness

@MainActor
struct ViewModelTestHarness {
    let viewModel: InterviewSessionViewModel
    let geminiClient: MockGeminiClient
    let liveClient: MockGeminiLiveClient
    let secretStore: MockSecretStore
    let settingsStore: MockSettingsStore
    let memoryStore: MockMemoryStore
    let memoryOrchestrator: MockMemoryOrchestrator
    let windowGuard: MockStealthWindowGuard
    let windowController: MockStealthWindowController
    let maintenanceWindow: MockMaintenanceWindowController
    let screenCapture: MockScreenCaptureService
    let screenWatcher: MockScreenWatcher
    let contextMonitor: MockContextMonitor
    let rawAudioStream: MockRawAudioStreamService
    let localTranscription: MockLiveTranscriptionService
    let hotKeys: MockHotKeyService
    let permissions: MockPermissionsService
    let documentImport: MockDocumentImportService

    init(
        settings: AppSettings = .default,
        apiKey: String? = "AIzaMockUnitTestKey12345",
        enableAutomaticPrefixWarmUp: Bool = false
    ) {
        let geminiClient = MockGeminiClient()
        let liveClient = MockGeminiLiveClient()
        let secretStore = MockSecretStore(initialAPIKey: apiKey)
        let settingsStore = MockSettingsStore(initial: settings)
        let memoryStore = MockMemoryStore()
        let memoryOrchestrator = MockMemoryOrchestrator()

        let windowGuard = MockStealthWindowGuard()
        let windowController = MockStealthWindowController()
        let maintenanceWindow = MockMaintenanceWindowController()
        let screenCapture = MockScreenCaptureService()
        let screenWatcher = MockScreenWatcher()
        let contextMonitor = MockContextMonitor()
        let rawAudioStream = MockRawAudioStreamService()
        let localTranscription = MockLiveTranscriptionService()
        let hotKeys = MockHotKeyService()
        let permissions = MockPermissionsService()
        let documentImport = MockDocumentImportService()

        let core = CoreServiceBundle(
            geminiClient: geminiClient,
            liveClient: liveClient,
            secretStore: secretStore,
            settingsStore: settingsStore,
            promptBuilder: PromptBuilder(),
            memoryStore: memoryStore,
            memoryBudgeter: MemoryBudgeter(),
            memoryOrchestrator: memoryOrchestrator
        )

        let platform = PlatformServiceBundle(
            windowGuard: windowGuard,
            windowController: windowController,
            maintenanceWindow: maintenanceWindow,
            screenCapture: screenCapture,
            screenWatcher: screenWatcher,
            contextMonitor: contextMonitor,
            rawAudioStream: rawAudioStream,
            localTranscription: localTranscription,
            hotKeys: hotKeys,
            permissions: permissions,
            documentImport: documentImport
        )

        self.geminiClient = geminiClient
        self.liveClient = liveClient
        self.secretStore = secretStore
        self.settingsStore = settingsStore
        self.memoryStore = memoryStore
        self.memoryOrchestrator = memoryOrchestrator
        self.windowGuard = windowGuard
        self.windowController = windowController
        self.maintenanceWindow = maintenanceWindow
        self.screenCapture = screenCapture
        self.screenWatcher = screenWatcher
        self.contextMonitor = contextMonitor
        self.rawAudioStream = rawAudioStream
        self.localTranscription = localTranscription
        self.hotKeys = hotKeys
        self.permissions = permissions
        self.documentImport = documentImport
        let vm = InterviewSessionViewModel(core: core, platform: platform, isPreviewMode: false)
        vm.enableAutomaticPrefixWarmUp = enableAutomaticPrefixWarmUp
        self.viewModel = vm
    }
}
