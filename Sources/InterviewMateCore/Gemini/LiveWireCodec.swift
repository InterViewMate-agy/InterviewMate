import Foundation

/// Transport-neutral WebSocket frame representation (guaranteed `Sendable` under Swift 6).
public enum LiveWebSocketFrame: Sendable, Equatable {
    case data(Data)
    case string(String)
}

/// Pending automatic silent tool response generated during Live frame decoding
/// (e.g., `emit_ambient_whisper` so Gemini Live never stalls waiting for a `toolResponse`).
public struct LiveToolAutoAcknowledgement: Sendable, Equatable {
    public let callID: String
    public let functionName: String
    public let result: String

    public init(callID: String, functionName: String, result: String) {
        self.callID = callID
        self.functionName = functionName
        self.result = result
    }
}

/// Decoded result of a single incoming Gemini Live `BidiGenerateContentServerMessage` frame.
public struct DecodedLiveServerMessage: Sendable, Equatable {
    public let isSetupComplete: Bool
    public let events: [LiveObserverEvent]
    public let autoAcknowledgements: [LiveToolAutoAcknowledgement]
    public let resumptionHandle: String?
    public let isResumable: Bool?
    public let goAwayTimeLeftSeconds: Double?

    public init(
        isSetupComplete: Bool = false,
        events: [LiveObserverEvent] = [],
        autoAcknowledgements: [LiveToolAutoAcknowledgement] = [],
        resumptionHandle: String? = nil,
        isResumable: Bool? = nil,
        goAwayTimeLeftSeconds: Double? = nil
    ) {
        self.isSetupComplete = isSetupComplete
        self.events = events
        self.autoAcknowledgements = autoAcknowledgements
        self.resumptionHandle = resumptionHandle
        self.isResumable = isResumable
        self.goAwayTimeLeftSeconds = goAwayTimeLeftSeconds
    }
}

/// Pure, deterministic wire codec for Gemini Live API (`v1beta` `BidiGenerateContent`).
/// - Uses zero-reflection pre-reserved ASCII JSON envelopes on audio/video hot paths.
/// - Uses a lean `Decodable` server envelope that omits `modelTurn` so `JSONDecoder`
///   skips discarded 24kHz Base64 audio payloads without materializing bridged `NSString`s.
/// - Decodes BOTH binary (`.data`) and text (`.string`) JSON server frames.
public enum LiveWireCodec: Sendable {
    public static let delegateToolName = "delegate_to_reasoner"
    public static let inspectScreenToolName = "inspect_screen"
    public static let emitAmbientWhisperToolName = "emit_ambient_whisper"
    public static let pcm16kMimeType = "audio/pcm;rate=16000"
    public static let jpegMimeType = "image/jpeg"
    public static let maxWhisperHeadlineCharacters = 140
    public static let maxWhisperDetailCharacters = 120

    private static let audioEnvelopePrefix = "{\"realtimeInput\":{\"audio\":{\"mimeType\":\"audio/pcm;rate=16000\",\"data\":\""
    private static let videoEnvelopePrefix = "{\"realtimeInput\":{\"video\":{\"mimeType\":\"image/jpeg\",\"data\":\""
    private static let mediaEnvelopeSuffix = "\"}}}"

    // MARK: - Outgoing Frame Encoding

    /// Encodes the initial `setup` frame for a Silent Live Observer session.
    /// Enforces `responseModalities: ["AUDIO"]`, `mediaResolution: "MEDIA_RESOLUTION_LOW"`,
    /// NO `thinkingLevel` / `thinkingConfig`, `proactivity: { proactiveAudio: true, proactiveVideo: true }`,
    /// `contextWindowCompression: { slidingWindow: {} }`, `sessionResumption`, and both `NON_BLOCKING` tools.
    public static func encodeSetup(
        config: LiveObserverConfig,
        resumptionHandle: String? = nil
    ) throws -> Data {
        let activeHandle = (resumptionHandle ?? config.resumptionHandle)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let sessionResumption: SetupSessionResumption
        if let activeHandle, !activeHandle.isEmpty {
            sessionResumption = SetupSessionResumption(handle: activeHandle)
        } else {
            sessionResumption = SetupSessionResumption(handle: nil)
        }

        let trimmedSystem = config.systemInstruction.trimmingCharacters(in: .whitespacesAndNewlines)
        let systemInstruction: SetupSystemInstruction? = trimmedSystem.isEmpty
            ? nil
            : SetupSystemInstruction(parts: [SetupTextPart(text: trimmedSystem)])

        let delegateDeclaration = SetupFunctionDeclaration(
            name: delegateToolName,
            description: "Invoke whenever the interviewer asks a question, gives a coding or design task, or expects a technical/behavioral response so the Tier-2 Reasoner can stream a structured answer silently to the HUD.",
            behavior: "NON_BLOCKING",
            parameters: SetupParameterSchema(
                type: "OBJECT",
                properties: [
                    "question": SetupPropertySchema(
                        type: "STRING",
                        description: "Self-contained interview question or task for the Reasoner to answer.",
                        enumValues: nil
                    ),
                    "summary_context": SetupPropertySchema(
                        type: "STRING",
                        description: "Concise summary of the surrounding conversation, constraints, or visible code/diagram context.",
                        enumValues: nil
                    ),
                    "interview_mode": SetupPropertySchema(
                        type: "STRING",
                        description: "Interview category that best matches the question.",
                        enumValues: ["general", "coding", "systemDesign", "behavioral", "screenAnalysis"]
                    ),
                    "needs_screen_snapshot": SetupPropertySchema(
                        type: "BOOLEAN",
                        description: "True if the Tier-2 Reasoner needs a crisp high-resolution screenshot to answer accurately.",
                        enumValues: nil
                    ),
                    "urgency": SetupPropertySchema(
                        type: "STRING",
                        description: "Use immediate for live follow-ups or active coding questions.",
                        enumValues: ["immediate", "normal"]
                    ),
                ],
                required: ["question", "summary_context", "interview_mode", "needs_screen_snapshot"]
            )
        )

        let inspectScreenDeclaration = SetupFunctionDeclaration(
            name: inspectScreenToolName,
            description: "Request a single on-demand screen snapshot when the interviewer references code, a diagram, slides, an error message, or anything visible on screen.",
            behavior: "NON_BLOCKING",
            parameters: SetupParameterSchema(
                type: "OBJECT",
                properties: [
                    "reason": SetupPropertySchema(
                        type: "STRING",
                        description: "Brief explanation of what visual information needs to be inspected on screen.",
                        enumValues: nil
                    ),
                ],
                required: ["reason"]
            )
        )

        var declarations: [SetupFunctionDeclaration] = [
            delegateDeclaration,
            inspectScreenDeclaration,
        ]

        if config.enableProactiveWhispers {
            let emitAmbientWhisperDeclaration = SetupFunctionDeclaration(
                name: emitAmbientWhisperToolName,
                description: "Emit a brief, ultra-scannable silent micro-whisper cue onto the candidate's ambient ribbon for a high-signal edge case, Big-O check, metric recall, or story cue without launching a full Reasoner turn. Respect >= 12s cooldown and never emit on small talk.",
                behavior: "NON_BLOCKING",
                parameters: SetupParameterSchema(
                    type: "OBJECT",
                    properties: [
                        "headline": SetupPropertySchema(
                            type: "STRING",
                            description: "Crisp glanceable micro-cue headline (<= 18 words, zero filler).",
                            enumValues: nil
                        ),
                        "detail": SetupPropertySchema(
                            type: "STRING",
                            description: "Optional concise supporting detail or exact boundary/metric (<= 14 words).",
                            enumValues: nil
                        ),
                        "category": SetupPropertySchema(
                            type: "STRING",
                            description: "Micro-whisper cue category.",
                            enumValues: AmbientWhisperCategory.allCases.map(\.rawValue)
                        ),
                        "ttl_seconds": SetupPropertySchema(
                            type: "NUMBER",
                            description: "Suggested display duration in seconds (5 to 20).",
                            enumValues: nil
                        ),
                    ],
                    required: ["headline", "category"]
                )
            )
            declarations.append(emitAmbientWhisperDeclaration)
        }

        let payload = SetupEnvelope(
            setup: SetupPayload(
                model: config.backend.liveSetupModelName(for: config.modelID),
                generationConfig: SetupGenerationConfig(
                    responseModalities: ["AUDIO"],
                    mediaResolution: "MEDIA_RESOLUTION_LOW"
                ),
                systemInstruction: systemInstruction,
                tools: [
                    SetupTool(functionDeclarations: declarations),
                ],
                inputAudioTranscription: EmptyObject(),
                outputAudioTranscription: EmptyObject(),
                contextWindowCompression: SetupContextWindowCompression(slidingWindow: EmptyObject()),
                sessionResumption: sessionResumption,
                proactivity: SetupProactivity(proactiveAudio: true, proactiveVideo: true)
            )
        )

        return try encodeJSON(payload)
    }

    /// Fast-path pre-reserved ASCII JSON envelope around Base64 16kHz PCM audio (zero JSONEncoder reflection).
    public static func encodeAudioPCM16kString(_ pcm16LEData: Data) -> String {
        encodeMediaEnvelopeString(prefix: audioEnvelopePrefix, payload: pcm16LEData)
    }

    /// Encodes a 16kHz mono signed 16-bit little-endian PCM chunk for `realtimeInput.audio`.
    public static func encodeAudioPCM16k(_ pcm16LEData: Data) throws -> Data {
        Data(encodeAudioPCM16kString(pcm16LEData).utf8)
    }

    /// Fast-path pre-reserved ASCII JSON envelope around Base64 JPEG video (zero JSONEncoder reflection).
    public static func encodeVideoFrameJPEGString(_ jpegData: Data) -> String {
        encodeMediaEnvelopeString(prefix: videoEnvelopePrefix, payload: jpegData)
    }

    /// Encodes a JPEG image frame for `realtimeInput.video`.
    public static func encodeVideoFrameJPEG(_ jpegData: Data) throws -> Data {
        Data(encodeVideoFrameJPEGString(jpegData).utf8)
    }

    /// Encodes a silent background context update (e.g., active app or clipboard snippet) via `clientContent`
    /// with `turnComplete: false` so it enriches Observer state without forcing a spoken turn.
    public static func encodeContextUpdate(_ text: String) throws -> Data {
        let payload = ClientContentEnvelope(
            clientContent: ClientContentPayload(
                turns: [
                    ClientContentTurn(
                        role: "user",
                        parts: [SetupTextPart(text: text)]
                    ),
                ],
                turnComplete: false
            )
        )
        return try encodeJSON(payload)
    }

    /// Encodes a non-blocking silent `toolResponse` so the Observer never vocalizes tool completions.
    public static func encodeToolResponseSilent(
        callID: String,
        functionName: String,
        result: String
    ) throws -> Data {
        let payload = ToolResponseEnvelope(
            toolResponse: ToolResponsePayload(
                functionResponses: [
                    ToolFunctionResponse(
                        id: callID,
                        name: functionName,
                        response: ToolFunctionResponseBody(
                            result: result,
                            scheduling: "SILENT"
                        )
                    ),
                ]
            )
        )
        return try encodeJSON(payload)
    }

    // MARK: - Incoming Frame Decoding (Lean Decodable Skipping modelTurn Audio)

    /// Decodes either a binary `.data(Data)` or text `.string(String)` WebSocket frame.
    /// Gemini Live returns JSON payloads inside binary `.data` frames in production.
    public static func decodeFrame(_ frame: LiveWebSocketFrame) throws -> DecodedLiveServerMessage {
        switch frame {
        case .data(let data):
            return try decodeServerMessage(from: data)
        case .string(let text):
            return try decodeServerMessage(from: Data(text.utf8))
        }
    }

    public static func decodeServerMessage(from text: String) throws -> DecodedLiveServerMessage {
        try decodeServerMessage(from: Data(text.utf8))
    }

    public static func decodeServerMessage(from data: Data) throws -> DecodedLiveServerMessage {
        guard !data.isEmpty else {
            return DecodedLiveServerMessage()
        }

        let envelope: LiveServerMessageDTO
        do {
            envelope = try JSONDecoder().decode(LiveServerMessageDTO.self, from: data)
        } catch {
            throw GeminiClientError.decodingError("Invalid Gemini Live JSON frame: \(error.localizedDescription)")
        }

        let isSetupComplete = (envelope.setupComplete != nil)
        var events: [LiveObserverEvent] = []
        var autoAcknowledgements: [LiveToolAutoAcknowledgement] = []
        var resumptionHandle: String?
        var isResumable: Bool?
        var goAwayTimeLeftSeconds: Double?

        if let serverContent = envelope.serverContent {
            // Note: `modelTurn` is deliberately absent from `LiveServerContentDTO`,
            // so JSONDecoder skips raw audio bytes without allocating Base64 NSStrings.
            if let inputTranscription = serverContent.inputTranscription,
               let text = inputTranscription.text?.trimmingCharacters(in: .whitespacesAndNewlines),
               !text.isEmpty {
                let isInterim = (inputTranscription.finished == false)
                events.append(.inputTranscript(text: text, isInterim: isInterim))
            }

            if let interim = serverContent.interimInputTranscription,
               let text = interim.text?.trimmingCharacters(in: .whitespacesAndNewlines),
               !text.isEmpty {
                events.append(.inputTranscript(text: text, isInterim: true))
            }

            let outputText = (serverContent.outputTranscription?.text ?? serverContent.outputAudioTranscription?.text)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let outputText, !outputText.isEmpty {
                events.append(.observerNote(outputText))
            }
        }

        if let functionCalls = envelope.toolCall?.functionCalls {
            for call in functionCalls {
                let callID = call.id.flatMap { $0.isEmpty ? nil : $0 } ?? UUID().uuidString
                let args = call.args ?? [:]

                switch call.name {
                case delegateToolName:
                    let rawQuestion = args["question"]?.stringValue ?? ""
                    let summaryContext = args["summary_context"]?.stringValue ?? ""
                    let question = rawQuestion.isEmpty ? summaryContext : rawQuestion
                    guard !question.isEmpty else {
                        autoAcknowledgements.append(
                            LiveToolAutoAcknowledgement(
                                callID: callID,
                                functionName: delegateToolName,
                                result: "ignored_empty_question"
                            )
                        )
                        continue
                    }

                    let interviewMode = parseInterviewMode(args["interview_mode"]?.stringValue ?? "")
                    let needsScreen = args["needs_screen_snapshot"]?.boolValue ?? false
                    let rawUrgency = args["urgency"]?.stringValue ?? ""
                    let urgency = rawUrgency.isEmpty ? "normal" : rawUrgency

                    events.append(
                        .delegatedQuestion(
                            DelegatedQuestion(
                                id: callID,
                                question: question,
                                summaryContext: summaryContext,
                                interviewMode: interviewMode,
                                needsScreenSnapshot: needsScreen,
                                urgency: urgency
                            )
                        )
                    )

                case inspectScreenToolName:
                    let rawReason = args["reason"]?.stringValue ?? ""
                    let reason = rawReason.isEmpty ? "Visual context referenced on screen." : rawReason
                    events.append(.screenInspectionRequested(callID: callID, reason: reason))

                case emitAmbientWhisperToolName:
                    let rawHeadline = args["headline"]?.stringValue ?? ""
                    guard !rawHeadline.isEmpty else {
                        autoAcknowledgements.append(
                            LiveToolAutoAcknowledgement(
                                callID: callID,
                                functionName: emitAmbientWhisperToolName,
                                result: "ignored_empty_headline"
                            )
                        )
                        continue
                    }
                    let headline = clampWhisperText(rawHeadline, maxLength: Self.maxWhisperHeadlineCharacters)
                    let rawDetail = args["detail"]?.stringValue ?? ""
                    let detail: String? = rawDetail.isEmpty
                        ? nil
                        : clampWhisperText(rawDetail, maxLength: Self.maxWhisperDetailCharacters)
                    let category = parseWhisperCategory(args["category"]?.stringValue ?? "")
                    let rawTTL = args["ttl_seconds"]?.doubleValue ?? 10.0
                    let clampedTTL = AppSettings.sanitizeFinite(rawTTL, range: 5.0...20.0, fallback: 10.0)

                    events.append(
                        .ambientWhisper(
                            AmbientWhisper(
                                headline: headline,
                                detail: detail,
                                category: category,
                                ttlSeconds: clampedTTL,
                                isFromTier2Stream: false
                            )
                        )
                    )
                    autoAcknowledgements.append(
                        LiveToolAutoAcknowledgement(
                            callID: callID,
                            functionName: emitAmbientWhisperToolName,
                            result: "whisper_displayed"
                        )
                    )

                default:
                    events.append(.observerNote("Unhandled Live tool call: \(call.name)"))
                    autoAcknowledgements.append(
                        LiveToolAutoAcknowledgement(
                            callID: callID,
                            functionName: call.name,
                            result: "unsupported_tool"
                        )
                    )
                }
            }
        }

        if let ids = envelope.toolCallCancellation?.ids, !ids.isEmpty {
            events.append(.cancelledDelegation(ids: ids))
        }

        if let resumptionUpdate = envelope.sessionResumptionUpdate {
            isResumable = resumptionUpdate.resumable
            if let handle = resumptionUpdate.newHandle?.trimmingCharacters(in: .whitespacesAndNewlines),
               !handle.isEmpty {
                resumptionHandle = handle
                events.append(.resumptionHandleUpdated(handle))
            }
        }

        if let goAway = envelope.goAway {
            let seconds = goAway.timeLeft?.seconds
            goAwayTimeLeftSeconds = seconds
            events.append(.goAway(timeLeftSeconds: seconds))
        }

        if let errorObj = envelope.error {
            let message = errorObj.message?.trimmingCharacters(in: .whitespacesAndNewlines)
            events.append(.error(message?.isEmpty == false ? message! : "Gemini Live server reported an error."))
        }

        return DecodedLiveServerMessage(
            isSetupComplete: isSetupComplete,
            events: events,
            autoAcknowledgements: autoAcknowledgements,
            resumptionHandle: resumptionHandle,
            isResumable: isResumable,
            goAwayTimeLeftSeconds: goAwayTimeLeftSeconds
        )
    }

    // MARK: - Duration & Helper Parsing

    /// Parses protobuf Duration strings (`"30s"`, `"12.5s"`, `"500ms"`) or non-negative finite numbers.
    /// Explicitly rejects `Bool`, `NaN`/`Infinity`, and negative durations.
    static func parseDurationSeconds(_ raw: Any?) -> Double? {
        if raw is Bool {
            return nil
        }
        if let number = raw as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return nil
            }
            let value = number.doubleValue
            return (value.isFinite && value >= 0) ? value : nil
        }
        if let str = raw as? String {
            return parseDurationString(str)
        }
        return nil
    }

    static func parseDurationString(_ raw: String) -> Double? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parsed: Double?
        if trimmed.hasSuffix("ms") {
            parsed = Double(trimmed.dropLast(2)).map { $0 / 1000.0 }
        } else if trimmed.hasSuffix("s") {
            parsed = Double(trimmed.dropLast())
        } else {
            parsed = Double(trimmed)
        }
        guard let value = parsed, value.isFinite, value >= 0 else { return nil }
        return value
    }

    // MARK: - Private Helpers

    private static func encodeMediaEnvelopeString(prefix: String, payload: Data) -> String {
        let base64 = payload.base64EncodedString()
        var result = String()
        result.reserveCapacity(prefix.utf8.count + base64.utf8.count + mediaEnvelopeSuffix.utf8.count)
        result.append(prefix)
        result.append(base64)
        result.append(mediaEnvelopeSuffix)
        return result
    }

    private static func encodeJSON<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        do {
            return try encoder.encode(value)
        } catch {
            throw GeminiClientError.decodingError("Failed to encode Live wire payload: \(error.localizedDescription)")
        }
    }

    private static func parseWhisperCategory(_ raw: String) -> AmbientWhisperCategory {
        if let direct = AmbientWhisperCategory(rawValue: raw) {
            return direct
        }
        switch raw.lowercased().replacingOccurrences(of: "_", with: "").replacingOccurrences(of: "-", with: "") {
        case "leadhook", "lead":
            return .leadHook
        case "edgecase", "edge", "boundary":
            return .edgeCase
        case "complexity", "bigo":
            return .complexity
        case "metricrecall", "metric", "metrics":
            return .metricRecall
        case "storycue", "story", "star":
            return .storyCue
        case "followup", "probe":
            return .followUp
        default:
            return .leadHook
        }
    }

    private static func clampWhisperText(_ text: String, maxLength: Int) -> String {
        let collapsed = text
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard collapsed.count > maxLength else { return collapsed }
        guard maxLength > 3 else { return String(collapsed.prefix(max(0, maxLength))) }
        return String(collapsed.prefix(maxLength - 3)) + "..."
    }

    private static func parseInterviewMode(_ raw: String) -> InterviewMode {
        if let direct = InterviewMode(rawValue: raw) {
            return direct
        }
        switch raw.lowercased().replacingOccurrences(of: "_", with: "").replacingOccurrences(of: "-", with: "") {
        case "coding", "algorithm", "algorithms", "code":
            return .coding
        case "systemdesign", "architecture", "design":
            return .systemDesign
        case "behavioral", "leadership", "star":
            return .behavioral
        case "screenanalysis", "screen", "visual":
            return .screenAnalysis
        default:
            return .general
        }
    }
}

// MARK: - Lean Incoming Server Wire DTOs (Intentionally Omitting modelTurn)

private struct LiveServerMessageDTO: Decodable {
    let setupComplete: LivePresenceDTO?
    let serverContent: LiveServerContentDTO?
    let toolCall: LiveToolCallDTO?
    let toolCallCancellation: LiveToolCallCancellationDTO?
    let sessionResumptionUpdate: LiveSessionResumptionUpdateDTO?
    let goAway: LiveGoAwayDTO?
    let error: LiveErrorDTO?
}

private struct LivePresenceDTO: Decodable {
    init(from decoder: Decoder) throws {
        // Accepts any JSON object or empty container.
        _ = try? decoder.container(keyedBy: IgnoredCodingKey.self)
    }
}

private struct IgnoredCodingKey: CodingKey {
    var stringValue: String
    var intValue: Int?
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { self.stringValue = "\(intValue)"; self.intValue = intValue }
}

private struct LiveServerContentDTO: Decodable {
    let inputTranscription: LiveTranscriptionDTO?
    let interimInputTranscription: LiveTranscriptionDTO?
    let outputTranscription: LiveTranscriptionDTO?
    let outputAudioTranscription: LiveTranscriptionDTO?
    // `modelTurn` intentionally omitted so raw 24kHz audio PCM Base64 payloads are skipped at decode time.
}

private struct LiveTranscriptionDTO: Decodable {
    let text: String?
    let finished: Bool?
}

private struct LiveToolCallDTO: Decodable {
    let functionCalls: [LiveFunctionCallDTO]?
}

private struct LiveFunctionCallDTO: Decodable {
    let id: String?
    let name: String
    let args: [String: LiveToolArgValue]?
}

private enum LiveToolArgValue: Decodable {
    case string(String)
    case bool(Bool)
    case number(Double)
    case other

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .other
        } else if let boolVal = try? container.decode(Bool.self) {
            self = .bool(boolVal)
        } else if let stringVal = try? container.decode(String.self) {
            self = .string(stringVal)
        } else if let doubleVal = try? container.decode(Double.self) {
            self = .number(doubleVal)
        } else {
            self = .other
        }
    }

    var stringValue: String {
        switch self {
        case .string(let s):
            return s.trimmingCharacters(in: .whitespacesAndNewlines)
        default:
            return ""
        }
    }

    var doubleValue: Double? {
        switch self {
        case .number(let n):
            return n.isFinite ? n : nil
        case .string(let s):
            return LiveWireCodec.parseDurationString(s)
        case .bool, .other:
            return nil
        }
    }

    var boolValue: Bool {
        switch self {
        case .bool(let b):
            return b
        case .number(let n):
            return n != 0
        case .string(let s):
            switch s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "1", "yes":
                return true
            default:
                return false
            }
        case .other:
            return false
        }
    }
}

private struct LiveToolCallCancellationDTO: Decodable {
    let ids: [String]?
}

private struct LiveSessionResumptionUpdateDTO: Decodable {
    let newHandle: String?
    let resumable: Bool?
}

private struct LiveGoAwayDTO: Decodable {
    let timeLeft: LiveDurationDTO?
}

private struct LiveDurationDTO: Decodable {
    let seconds: Double?

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self.seconds = nil
        } else if (try? container.decode(Bool.self)) != nil {
            // Explicitly reject booleans so JSON `true`/`false` never coerce to 1.0/0.0.
            self.seconds = nil
        } else if let str = try? container.decode(String.self) {
            self.seconds = LiveWireCodec.parseDurationString(str)
        } else if let num = try? container.decode(Double.self) {
            self.seconds = (num.isFinite && num >= 0) ? num : nil
        } else {
            self.seconds = nil
        }
    }
}

private struct LiveErrorDTO: Decodable {
    let message: String?
}

// MARK: - Outgoing Wire DTOs

private struct EmptyObject: Encodable {}

private struct SetupEnvelope: Encodable {
    let setup: SetupPayload
}

private struct SetupPayload: Encodable {
    let model: String
    let generationConfig: SetupGenerationConfig
    let systemInstruction: SetupSystemInstruction?
    let tools: [SetupTool]
    let inputAudioTranscription: EmptyObject
    let outputAudioTranscription: EmptyObject
    let contextWindowCompression: SetupContextWindowCompression
    let sessionResumption: SetupSessionResumption
    let proactivity: SetupProactivity
}

private struct SetupGenerationConfig: Encodable {
    let responseModalities: [String]
    let mediaResolution: String
}

private struct SetupSystemInstruction: Encodable {
    let parts: [SetupTextPart]
}

private struct SetupTextPart: Encodable {
    let text: String
}

private struct SetupTool: Encodable {
    let functionDeclarations: [SetupFunctionDeclaration]
}

private struct SetupFunctionDeclaration: Encodable {
    let name: String
    let description: String
    let behavior: String
    let parameters: SetupParameterSchema
}

private struct SetupParameterSchema: Encodable {
    let type: String
    let properties: [String: SetupPropertySchema]
    let required: [String]
}

private struct SetupPropertySchema: Encodable {
    let type: String
    let description: String
    let enumValues: [String]?

    private enum CodingKeys: String, CodingKey {
        case type
        case description
        case enumValues = "enum"
    }
}

private struct SetupContextWindowCompression: Encodable {
    let slidingWindow: EmptyObject
}

private struct SetupSessionResumption: Encodable {
    let handle: String?
}

private struct SetupProactivity: Encodable {
    let proactiveAudio: Bool
    let proactiveVideo: Bool
}

private struct ClientContentEnvelope: Encodable {
    let clientContent: ClientContentPayload
}

private struct ClientContentPayload: Encodable {
    let turns: [ClientContentTurn]
    let turnComplete: Bool
}

private struct ClientContentTurn: Encodable {
    let role: String
    let parts: [SetupTextPart]
}

private struct ToolResponseEnvelope: Encodable {
    let toolResponse: ToolResponsePayload
}

private struct ToolResponsePayload: Encodable {
    let functionResponses: [ToolFunctionResponse]
}

private struct ToolFunctionResponse: Encodable {
    let id: String
    let name: String
    let response: ToolFunctionResponseBody
}

private struct ToolFunctionResponseBody: Encodable {
    let result: String
    let scheduling: String
}
