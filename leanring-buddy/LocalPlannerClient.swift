//
//  LocalPlannerClient.swift
//  leanring-buddy
//
//  Text-only OpenAI-compatible chat-completions client that drives a
//  local reasoning model (LM Studio by default). The only conformer to
//  `BuddyPlannerClient` today.
//
//  This client has no vision — it relies on the local VLM's element-map
//  text being prepended to the user prompt upstream by
//  `CompanionManager.buildUserPromptWithLocalVLMContextIfEnabled`.
//

import Foundation

private enum PaceLMStudioNativeChatFailure: Error {
    case beforeFirstText(underlyingError: Error)
    case afterFirstText(underlyingError: Error)
}

final class LocalPlannerClient: BuddyPlannerClient {
    let displayName: String

    /// Local 4-8B reasoners are text-only. CompanionManager will skip
    /// attaching screenshots when this is false and rely on the VLM's
    /// element-map text instead.
    let supportsImageInput = false

    /// Surfaces the decode-constraint flag to the agent loop so it can run
    /// structured turns single-shot (see BuddyPlannerClient).
    var usesStructuredActionOutput: Bool { requestsStructuredActionOutput }

    private let baseURL: URL
    private let modelIdentifier: String
    private let urlSession: URLSession
    private let glimmerAuthorization: String?
    var repairingGlimmerLaunch = false

    /// When true, every request pins `response_format: json_schema` to the
    /// v10 envelope so the model is DECODE-CONSTRAINED to emit a valid
    /// `{spokenText,intent,payload}` object — it physically cannot drift to
    /// plain prose and silently drop the action. Set only on the MAIN
    /// (action) planner; the text-only/answer planner stays free-form so its
    /// prose still streams sentence-by-sentence to TTS.
    private let requestsStructuredActionOutput: Bool

    init(
        baseURL: URL,
        modelIdentifier: String,
        requestsStructuredActionOutput: Bool = false,
        glimmerSession: URLSession? = nil, glimmerAuthorization: String? = nil
    ) {
        self.glimmerAuthorization = glimmerAuthorization
        self.baseURL = PaceLocalEndpointGuard.resolvedLocalOpenAICompatibleBaseURL(
            configuredURL: baseURL,
            settingName: "LocalPlannerBaseURL"
        )
        self.modelIdentifier = modelIdentifier
        self.requestsStructuredActionOutput = requestsStructuredActionOutput
        self.displayName = "Local Planner (\(modelIdentifier))"

        let urlSessionConfiguration = URLSessionConfiguration.default
        // Local inference on small CPUs can spend a while on the first
        // token. 180s gives a cold-load model time without hanging the UI
        // indefinitely; warm calls are typically <5s.
        urlSessionConfiguration.timeoutIntervalForRequest = 180
        urlSessionConfiguration.timeoutIntervalForResource = 240
        urlSessionConfiguration.waitsForConnectivity = false
        urlSessionConfiguration.urlCache = nil
        urlSessionConfiguration.httpCookieStorage = nil
        self.urlSession = glimmerSession ?? URLSession(configuration: urlSessionConfiguration)
    }

    /// Construct from Info.plist values. Falls back to 127.0.0.1:1234
    /// (LM Studio default) + a small Qwen reasoner when unset.
    /// Consults `PacePlannerModelResolver.resolvedIdentifier` first so
    /// that if the warmup step picked a different model (because the
    /// configured one wasn't loaded), every subsequent request uses
    /// the resolved one instead of 404ing.
    @MainActor
    static func makeFromInfoPlist(
        requestsStructuredActionOutput: Bool = false
    ) -> LocalPlannerClient {
        let configuredBaseURL =
            AppBundleConfiguration
            .stringValue(forKey: "LocalPlannerBaseURL")
            ?? "http://127.0.0.1:1234/v1"
        let configuredModelIdentifier =
            AppBundleConfiguration
            .stringValue(forKey: "LocalPlannerModelIdentifier")
            ?? "qwen3-4b-instruct"

        let resolvedBaseURL = PaceLocalEndpointGuard.resolvedLocalOpenAICompatibleBaseURL(
            configuredURLString: configuredBaseURL,
            settingName: "LocalPlannerBaseURL"
        )

        let effectiveModelIdentifier =
            PacePlannerModelResolver.resolvedIdentifier
            ?? configuredModelIdentifier

        return LocalPlannerClient(
            baseURL: resolvedBaseURL,
            modelIdentifier: effectiveModelIdentifier,
            requestsStructuredActionOutput: requestsStructuredActionOutput
        )
    }

    /// One entry in a multi-step `payload.calls` array. Typing THIS
    /// substructure (and only this) inside the otherwise-free payload is
    /// what forces the decoder to emit `{name, args:{}}` OBJECTS for
    /// multi-step tasks instead of collapsing them (the live failure:
    /// `"args":"Safari"` string collapse, and runaway malformed JSON that
    /// decoded to nothing — so steps 2+ silently vanished). Typing calls
    /// also raises the model's structural discipline generally, so
    /// single-action Draw.annotation shapes come out as correct shape
    /// objects too (paired with the agent-mode prompt's shape-object
    /// rule). We deliberately do NOT type `payload.args.shapes`: doing so
    /// made the decoder hallucinate a `shapes` field into every action's
    /// args (open_app got shapes and dropped `app`) — a measured
    /// regression. `required:[name]` only; args stays fully free.
    private static let v10CallSchema: [String: Any] = [
        "type": "object",
        "properties": [
            "name": ["type": "string"],
            "args": ["type": "object", "additionalProperties": true],
        ],
        "required": ["name"],
    ]

    /// JSON-schema response format pinning the v10 envelope. Matches the
    /// shape `PaceActionTagParser.parsePlannerResponseJSON` accepts and
    /// validates: exactly `spokenText` (required), `intent` (required enum),
    /// and an optional flexible `payload`. Sending this as `response_format`
    /// forces LM Studio's decoder to emit a conforming object — no prose.
    ///
    /// LM Studio keeps its flexible payload. Glimmer limits the payload keys
    /// to the parser vocabulary. Both leave action-specific arguments open.
    static func v10ResponseFormat(glimmer: Bool, repairingLaunch: Bool = false) -> [String: Any] {
        var payloadProperties: [String: Any] = [
            "name": ["type": "string"],
            "args": ["type": "object", "additionalProperties": true],
            "calls": ["type": "array", "items": v10CallSchema],
        ]
        // Glimmer can otherwise invent near-miss keys like "args {". Keep tool arguments open.
        if glimmer {
            for key in [
                "answer", "text", "replacement", "command", "target", "body", "value", "mode", "instruction",
                "operation",
            ] {
                payloadProperties[key] = ["type": "string"]
            }
        }
        let launch = glimmer && repairingLaunch
        if launch {
            payloadProperties = [
                "name": ["type": "string", "enum": ["App.launch"]],
                "args": [
                    "type": "object", "required": ["app"], "additionalProperties": false,
                    "properties": ["app": ["type": "string"]],
                ],
            ]
        }
        var payload: [String: Any] = [
            "type": "object", "additionalProperties": !glimmer, "properties": payloadProperties,
        ]
        if launch { payload["required"] = ["name", "args"] }
        return [
            "type": "json_schema",
            "json_schema": [
                "name": "pace_planner_v10",
                "strict": false,
                "schema": [
                    "type": "object",
                    "additionalProperties": false,
                    "required": ["spokenText", "intent"],
                    "properties": [
                        "spokenText": ["type": "string"],
                        "intent": [
                            "type": "string",
                            "enum": ["answer", "action", "dictate", "edit", "clarify", "refuse"],
                        ],
                        "payload": payload,
                    ],
                ],
            ],
        ]
    }

    func generateResponseStreaming(
        images: [(data: Data, label: String)],
        systemPrompt: String,
        conversationHistory: [(userPlaceholder: String, assistantResponse: String)],
        userPrompt: String,
        onTextChunk: @MainActor @Sendable (String) -> Void
    ) async throws -> (text: String, duration: TimeInterval) {
        // Local reasoners are text-only. We discard images and rely on
        // the upstream local VLM having produced an element-map text
        // block that's already inside `userPrompt`. Log if images came
        // in so the user notices the mismatched config.
        if !images.isEmpty {
            print("ℹ️ LocalPlannerClient: received \(images.count) image(s) but model is text-only — ignoring")
        }

        // LM Studio's OpenAI-compatible endpoint currently ignores the
        // non-thinking controls for Qwen 3.5. Its native API exposes the
        // explicit `reasoning: off` contract, so use that faster path for
        // ordinary spoken answers. Structured action turns stay on Chat
        // Completions because they need `response_format: json_schema`.
        if !requestsStructuredActionOutput && glimmerAuthorization == nil {
            do {
                return try await generateLMStudioNativeStreamingResponse(
                    systemPrompt: systemPrompt,
                    conversationHistory: conversationHistory,
                    userPrompt: userPrompt,
                    onTextChunk: onTextChunk
                )
            } catch let nativeChatFailure as PaceLMStudioNativeChatFailure {
                switch nativeChatFailure {
                case .beforeFirstText(let underlyingError):
                    print(
                        "ℹ️ LocalPlannerClient: LM Studio native chat unavailable (\(underlyingError.localizedDescription)); using OpenAI-compatible fallback"
                    )
                case .afterFirstText(let underlyingError):
                    // Do not restart the response after the user has already
                    // seen or heard part of it; that would duplicate speech.
                    throw underlyingError
                }
            }
        }

        let chatCompletionsURL = baseURL.appendingPathComponent("chat/completions")

        let messages = PaceOpenAIChatMessages.build(
            systemPrompt: systemPrompt,
            conversationHistory: conversationHistory,
            userPrompt: userPrompt
        )

        // 1024 max_tokens balances "thinking models need room for the
        // <think> block + answer" against "shorter cap = faster end-to-
        // end + TTS starts sooner". For voice UX, response brevity is
        // already enforced by the system prompt, so 1024 is plenty.
        //
        // `cache_prompt: true` is a hint understood by LM Studio's
        // llama.cpp engine (and llama-server directly) to reuse the KV
        // cache across requests that share a prefix. The MLX engine
        // auto-caches prefixes regardless. Unknown JSON fields are
        // ignored by spec-compliant OpenAI-compatible servers, so
        // sending it costs nothing if the runtime doesn't support it.
        //
        // The system prompt is a `static let` and the conversation
        // history is appended in order, so the request prefix is
        // byte-stable across turns — exactly what the cache wants.
        var requestBody: [String: Any] = [
            "model": modelIdentifier,
            "messages": messages,
            "max_tokens": 1024,
            "temperature": 0.4,
            "stream": true,
            "cache_prompt": true,
        ]
        if glimmerAuthorization == nil {
            PaceLocalOpenAIRequestTuning.apply(to: &requestBody)
        } else {
            requestBody["chat_template_kwargs"] = ["reasoning_effort": "low"]
            requestBody["temperature"] = 0
        }
        // Decode-constrain the MAIN planner to the v10 envelope so it can't
        // emit prose-only (the "opening chrome" narration with no action).
        // The answer planner leaves this off so its prose still streams.
        if requestsStructuredActionOutput {
            requestBody["response_format"] = LocalPlannerClient.v10ResponseFormat(
                glimmer: glimmerAuthorization != nil, repairingLaunch: repairingGlimmerLaunch)
        }

        let maximumPlannerAttempts = 3

        for plannerAttemptNumber in 1...maximumPlannerAttempts {
            let startTime = Date()
            var requestBodyForAttempt = requestBody
            if plannerAttemptNumber > 1 {
                requestBodyForAttempt["cache_prompt"] = false
            }
            let requestBodyData = try JSONSerialization.data(withJSONObject: requestBodyForAttempt)
            var request = URLRequest(url: chatCompletionsURL)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            // LM Studio doesn't require a real token; harmless dummy keeps
            // OpenAI-compatible proxies (LiteLLM, vLLM with auth) happy.
            request.setValue(glimmerAuthorization ?? "Bearer lm-studio", forHTTPHeaderField: "Authorization")
            request.httpBody = requestBodyData

            let (byteStream, response) = try await urlSession.bytes(for: request)

            guard let httpResponse = response as? HTTPURLResponse else {
                throw NSError(
                    domain: "LocalPlannerClient",
                    code: -1,
                    userInfo: [NSLocalizedDescriptionKey: "Local planner returned a non-HTTP response."]
                )
            }

            guard (200...299).contains(httpResponse.statusCode) else {
                var errorBodyChunks: [String] = []
                for try await line in byteStream.lines {
                    errorBodyChunks.append(line)
                }
                let errorBody = errorBodyChunks.joined(separator: "\n")
                PaceAPIAuditLog.shared.record(
                    subsystem: "planner",
                    operation: "chat.completions.stream",
                    target: modelIdentifier,
                    durationMilliseconds: Int(Date().timeIntervalSince(startTime) * 1000),
                    outcome: "http_\(httpResponse.statusCode)",
                    detail: String(errorBody.prefix(160))
                )
                throw NSError(
                    domain: "LocalPlannerClient",
                    code: httpResponse.statusCode,
                    userInfo: [NSLocalizedDescriptionKey: "Local planner HTTP \(httpResponse.statusCode): \(errorBody)"]
                )
            }

            var accumulatedResponseText = ""
            var hasLoggedTimeToFirstToken = false

            for try await line in byteStream.lines {
                // OpenAI-compatible SSE: every event is prefixed with `data: `.
                guard line.hasPrefix("data: ") else { continue }
                let jsonString = String(line.dropFirst(6))

                // End-of-stream sentinel.
                guard jsonString != "[DONE]" else { break }

                guard let jsonData = jsonString.data(using: .utf8),
                    let eventPayload = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
                    let choices = eventPayload["choices"] as? [[String: Any]],
                    let firstChoice = choices.first,
                    let delta = firstChoice["delta"] as? [String: Any]
                else {
                    continue
                }

                // Some local servers also stream `reasoning_content` for
                // thinking models. We only surface the user-facing `content`.
                if let textChunk = delta["content"] as? String, !textChunk.isEmpty {
                    if !hasLoggedTimeToFirstToken {
                        let timeToFirstTokenMs = Int(Date().timeIntervalSince(startTime) * 1000)
                        print(
                            "⚡ Planner TTFT: \(timeToFirstTokenMs)ms (model=\(modelIdentifier), \(messages.count) msgs)"
                        )
                        PaceTelemetryLog.recordPlannerTimeToFirstToken(
                            milliseconds: timeToFirstTokenMs,
                            modelIdentifier: modelIdentifier,
                            messageCount: messages.count
                        )
                        hasLoggedTimeToFirstToken = true
                    }
                    accumulatedResponseText += textChunk
                    // Thinking models (Qwen3-Thinking, DeepSeek-R1-Distill, etc.)
                    // sometimes emit `<think>…</think>` blocks inline inside
                    // `content` rather than via a separate `reasoning_content`
                    // field. We strip them defensively so the spoken response
                    // and downstream action-tag parser never see thinking
                    // output. Stripping happens on every chunk so the UI
                    // preview (and the final `text` return) are both clean.
                    let strippedSoFar = LocalPlannerClient.stripThinkingBlocks(from: accumulatedResponseText)
                    let snapshotOfStrippedText = strippedSoFar
                    onTextChunk(snapshotOfStrippedText)
                }
            }

            let duration = Date().timeIntervalSince(startTime)
            let strippedFinalText = LocalPlannerClient.stripThinkingBlocks(from: accumulatedResponseText)
            if !strippedFinalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                // Structured turns are decode-constrained to the v10 envelope,
                // so the final text MUST parse as JSON. Live-observed failure
                // mode (2026-07-12): under prompt-cache reuse / server load the
                // constrained stream occasionally comes back as escaped-quote
                // soup with trailing junk — technically non-empty, so the old
                // "non-empty means success" check returned garbage the action
                // parser then dropped ("no actions parsed"). Treat invalid JSON
                // like an empty stream: retry (attempt 2+ already disables
                // cache_prompt, which is the suspected trigger).
                let structuredOutputIsInvalidJSON: Bool = {
                    guard requestsStructuredActionOutput else { return false }
                    guard let finalTextData = strippedFinalText.data(using: .utf8) else { return true }
                    return (try? JSONSerialization.jsonObject(with: finalTextData)) == nil
                }()
                if structuredOutputIsInvalidJSON {
                    print(
                        "⚠️ LocalPlannerClient: structured stream returned invalid JSON (attempt \(plannerAttemptNumber)); retrying without prompt cache"
                    )
                    PaceAPIAuditLog.shared.record(
                        subsystem: "planner",
                        operation: "chat.completions.stream",
                        target: modelIdentifier,
                        durationMilliseconds: Int(duration * 1000),
                        outcome: "invalid_structured_json",
                        outputCharacterCount: strippedFinalText.count,
                        detail: "attempt \(plannerAttemptNumber)"
                    )
                    continue
                }
                PaceAPIAuditLog.shared.record(
                    subsystem: "planner",
                    operation: "chat.completions.stream",
                    target: modelIdentifier,
                    durationMilliseconds: Int(duration * 1000),
                    outcome: "ok",
                    outputCharacterCount: strippedFinalText.count,
                    detail: "\(messages.count) msgs"
                )
                return (text: strippedFinalText, duration: duration)
            }

            print("⚠️ LocalPlannerClient: empty planner stream from \(modelIdentifier); retrying")
        }

        print("⚠️ LocalPlannerClient: streaming stayed empty; falling back to non-streaming completion")
        return try await generateNonStreamingFallbackResponse(
            chatCompletionsURL: chatCompletionsURL,
            requestBody: requestBody,
            messageCount: messages.count,
            onTextChunk: onTextChunk
        )
    }

    private func generateLMStudioNativeStreamingResponse(
        systemPrompt: String,
        conversationHistory: [(userPlaceholder: String, assistantResponse: String)],
        userPrompt: String,
        onTextChunk: @MainActor @Sendable (String) -> Void
    ) async throws -> (text: String, duration: TimeInterval) {
        let startTime = Date()
        var hasEmittedUserFacingText = false

        do {
            let nativeChatURL = Self.lmStudioNativeChatURL(
                openAICompatibleBaseURL: baseURL
            )
            let requestBody = Self.lmStudioNativeChatRequestBody(
                modelIdentifier: modelIdentifier,
                systemPrompt: systemPrompt,
                conversationHistory: conversationHistory,
                userPrompt: userPrompt
            )

            var request = URLRequest(url: nativeChatURL)
            request.httpMethod = "POST"
            request.timeoutInterval = 45
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(glimmerAuthorization ?? "Bearer lm-studio", forHTTPHeaderField: "Authorization")
            request.httpBody = try JSONSerialization.data(withJSONObject: requestBody)

            let (byteStream, response) = try await urlSession.bytes(for: request)
            guard let httpResponse = response as? HTTPURLResponse else {
                throw NSError(
                    domain: "LocalPlannerClient",
                    code: -10,
                    userInfo: [NSLocalizedDescriptionKey: "LM Studio native chat returned a non-HTTP response."]
                )
            }
            guard (200...299).contains(httpResponse.statusCode) else {
                var errorBodyLines: [String] = []
                for try await line in byteStream.lines {
                    errorBodyLines.append(line)
                }
                throw NSError(
                    domain: "LocalPlannerClient",
                    code: httpResponse.statusCode,
                    userInfo: [
                        NSLocalizedDescriptionKey:
                            "LM Studio native chat HTTP \(httpResponse.statusCode): \(errorBodyLines.joined(separator: "\n"))"
                    ]
                )
            }

            var accumulatedResponseText = ""
            var hasLoggedTimeToFirstToken = false
            for try await line in byteStream.lines {
                guard let textDelta = Self.lmStudioNativeMessageDelta(fromSSELine: line),
                    !textDelta.isEmpty
                else {
                    continue
                }

                if !hasLoggedTimeToFirstToken {
                    let timeToFirstTokenMilliseconds = Int(
                        Date().timeIntervalSince(startTime) * 1000
                    )
                    print("⚡ Planner native TTFT: \(timeToFirstTokenMilliseconds)ms (model=\(modelIdentifier))")
                    PaceTelemetryLog.recordPlannerTimeToFirstToken(
                        milliseconds: timeToFirstTokenMilliseconds,
                        modelIdentifier: modelIdentifier,
                        messageCount: (conversationHistory.count * 2) + 2
                    )
                    hasLoggedTimeToFirstToken = true
                }

                hasEmittedUserFacingText = true
                accumulatedResponseText += textDelta
                onTextChunk(Self.stripThinkingBlocks(from: accumulatedResponseText))
            }

            let finalResponseText = Self.stripThinkingBlocks(
                from: accumulatedResponseText
            )
            guard !finalResponseText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw NSError(
                    domain: "LocalPlannerClient",
                    code: -11,
                    userInfo: [NSLocalizedDescriptionKey: "LM Studio native chat returned no user-facing text."]
                )
            }

            let duration = Date().timeIntervalSince(startTime)
            PaceAPIAuditLog.shared.record(
                subsystem: "planner",
                operation: "chat.native.stream",
                target: modelIdentifier,
                durationMilliseconds: Int(duration * 1000),
                outcome: "ok",
                outputCharacterCount: finalResponseText.count,
                detail: "reasoning off"
            )
            return (text: finalResponseText, duration: duration)
        } catch let cancellationError as CancellationError {
            throw cancellationError
        } catch {
            if Task.isCancelled {
                throw CancellationError()
            }
            if hasEmittedUserFacingText {
                throw PaceLMStudioNativeChatFailure.afterFirstText(
                    underlyingError: error
                )
            }
            throw PaceLMStudioNativeChatFailure.beforeFirstText(
                underlyingError: error
            )
        }
    }

    nonisolated static func lmStudioNativeChatURL(
        openAICompatibleBaseURL: URL
    ) -> URL {
        var serverRootURL = openAICompatibleBaseURL
        if serverRootURL.lastPathComponent.lowercased() == "v1" {
            serverRootURL.deleteLastPathComponent()
        }
        return
            serverRootURL
            .appendingPathComponent("api")
            .appendingPathComponent("v1")
            .appendingPathComponent("chat")
    }

    nonisolated static func lmStudioNativeChatRequestBody(
        modelIdentifier: String,
        systemPrompt: String,
        conversationHistory: [(userPlaceholder: String, assistantResponse: String)],
        userPrompt: String
    ) -> [String: Any] {
        let inputText: String
        if conversationHistory.isEmpty {
            inputText = userPrompt
        } else {
            let priorTurns = conversationHistory.map { conversationTurn in
                "User: \(conversationTurn.userPlaceholder)\nAssistant: \(conversationTurn.assistantResponse)"
            }.joined(separator: "\n\n")
            inputText = "\(priorTurns)\n\nUser: \(userPrompt)\nAssistant:"
        }

        return [
            "model": modelIdentifier,
            "input": inputText,
            "system_prompt": systemPrompt,
            "reasoning": "off",
            "store": false,
            "stream": true,
            "max_output_tokens": 384,
            "temperature": 0.2,
            "top_p": 0.8,
        ]
    }

    nonisolated static func lmStudioNativeMessageDelta(
        fromSSELine line: String
    ) -> String? {
        guard line.hasPrefix("data:") else { return nil }
        let jsonString =
            line
            .dropFirst(5)
            .trimmingCharacters(in: .whitespaces)
        guard let jsonData = jsonString.data(using: .utf8),
            let eventPayload = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
            eventPayload["type"] as? String == "message.delta"
        else {
            return nil
        }
        return eventPayload["content"] as? String
    }

    private func generateNonStreamingFallbackResponse(
        chatCompletionsURL: URL,
        requestBody: [String: Any],
        messageCount: Int,
        onTextChunk: @MainActor @Sendable (String) -> Void
    ) async throws -> (text: String, duration: TimeInterval) {
        let startTime = Date()
        var fallbackRequestBody = requestBody
        fallbackRequestBody["stream"] = false
        fallbackRequestBody["cache_prompt"] = false

        var request = URLRequest(url: chatCompletionsURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(glimmerAuthorization ?? "Bearer lm-studio", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: fallbackRequestBody)

        let (data, response) = try await urlSession.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw NSError(
                domain: "LocalPlannerClient",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Local planner fallback returned a non-HTTP response."]
            )
        }
        guard (200...299).contains(httpResponse.statusCode) else {
            let errorBody = String(data: data, encoding: .utf8) ?? ""
            throw NSError(
                domain: "LocalPlannerClient",
                code: httpResponse.statusCode,
                userInfo: [
                    NSLocalizedDescriptionKey: "Local planner fallback HTTP \(httpResponse.statusCode): \(errorBody)"
                ]
            )
        }

        guard let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let choices = payload["choices"] as? [[String: Any]],
            let firstChoice = choices.first,
            let message = firstChoice["message"] as? [String: Any],
            let rawContent = message["content"] as? String
        else {
            throw NSError(
                domain: "LocalPlannerClient",
                code: -2,
                userInfo: [NSLocalizedDescriptionKey: "Local planner fallback returned an unexpected payload."]
            )
        }

        let strippedContent = LocalPlannerClient.stripThinkingBlocks(from: rawContent)
        let duration = Date().timeIntervalSince(startTime)
        let fallbackLatencyMs = Int(duration * 1000)
        print("⚡ Planner fallback response: \(fallbackLatencyMs)ms (model=\(modelIdentifier), \(messageCount) msgs)")
        onTextChunk(strippedContent)
        return (text: strippedContent, duration: duration)
    }

    /// Removes any `<think>…</think>` blocks (case-insensitive) from `rawAssistantText`.
    /// An unterminated open `<think>` at the tail of a still-streaming response
    /// is also dropped — that's the common mid-stream case where the closing
    /// tag hasn't arrived yet, and we don't want partial thinking output in
    /// the spoken preview.
    nonisolated static func stripThinkingBlocks(from rawAssistantText: String) -> String {
        guard !rawAssistantText.isEmpty else { return rawAssistantText }

        let lowercasedOpeningTag = "<think>"
        let lowercasedClosingTag = "</think>"

        var currentText = rawAssistantText
        // Repeat in case there are multiple complete blocks.
        while true {
            let lowercasedSnapshot = currentText.lowercased()
            guard let openingTagRange = lowercasedSnapshot.range(of: lowercasedOpeningTag) else {
                break
            }
            let closingSearchStart = openingTagRange.upperBound
            if let closingTagRange = lowercasedSnapshot.range(
                of: lowercasedClosingTag,
                range: closingSearchStart..<lowercasedSnapshot.endIndex
            ) {
                // Mirror the range from the lowercased snapshot into the
                // original-case text so we strip the exact bytes the user
                // sees, preserving any surrounding capitalisation.
                let originalStartOffset = lowercasedSnapshot.distance(
                    from: lowercasedSnapshot.startIndex,
                    to: openingTagRange.lowerBound
                )
                let originalEndOffset = lowercasedSnapshot.distance(
                    from: lowercasedSnapshot.startIndex,
                    to: closingTagRange.upperBound
                )
                let originalStart = currentText.index(currentText.startIndex, offsetBy: originalStartOffset)
                let originalEnd = currentText.index(currentText.startIndex, offsetBy: originalEndOffset)
                currentText.removeSubrange(originalStart..<originalEnd)
            } else {
                // Unterminated open tag — happens mid-stream before the
                // closing tag arrives. Drop everything from the opening
                // tag onward; the closing tag (and the rest of the
                // thinking body) will arrive in later chunks and be
                // stripped on the next call.
                let originalStartOffset = lowercasedSnapshot.distance(
                    from: lowercasedSnapshot.startIndex,
                    to: openingTagRange.lowerBound
                )
                let originalStart = currentText.index(currentText.startIndex, offsetBy: originalStartOffset)
                currentText.removeSubrange(originalStart..<currentText.endIndex)
                break
            }
        }

        return currentText.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
