import Foundation

@MainActor
final class PaceGlimmerPlanner: BuddyPlannerClient {
    let displayName = "Muse Glimmer 1.5 · 30B"
    let supportsImageInput = false
    let usesStructuredActionOutput: Bool

    init(actions: Bool) {
        usesStructuredActionOutput = actions
    }

    func generateResponseStreaming(
        images: [(data: Data, label: String)],
        systemPrompt: String,
        conversationHistory: [(userPlaceholder: String, assistantResponse: String)],
        userPrompt: String,
        onTextChunk: @MainActor @Sendable (String) -> Void
    ) async throws -> (text: String, duration: TimeInterval) {
        let runtime = PaceGlimmerRuntime.shared
        return try await runtime.withRequest {
            let client = try await runtime.client(actions: usesStructuredActionOutput)
            try Task.checkCancellation()
            if usesStructuredActionOutput {
                let startedAt = Date()
                let text = try await Self.structuredAnswer { retry in
                    client.repairingGlimmerLaunch = retry == .launch
                    let instructions: String
                    switch retry {
                    case .initial: instructions = systemPrompt
                    case .generic:
                        instructions = systemPrompt + "\nUse exact payload keys name and args for one action."
                    case .launch:
                        instructions =
                            systemPrompt
                            + "\nFor App.launch use payload.args.app for the requested app name. Clarify if unsure."
                    }
                    let result = try await client.generateResponseStreaming(
                        images: [], systemPrompt: instructions, conversationHistory: conversationHistory,
                        userPrompt: userPrompt, onTextChunk: { _ in })
                    return result.text
                }
                onTextChunk(text)
                return (text, Date().timeIntervalSince(startedAt))
            }
            return try await client.generateResponseStreaming(
                images: [], systemPrompt: systemPrompt, conversationHistory: conversationHistory,
                userPrompt: userPrompt, onTextChunk: onTextChunk)
        }
    }

    enum Attempt {
        case initial, generic, launch
    }

    static func structuredAnswer(_ generate: (Attempt) async throws -> String) async throws -> String {
        try Task.checkCancellation()
        let first = try await generate(.initial)
        try Task.checkCancellation()
        if canDeliverStructuredResponse(first) { return first }
        let envelope = try? JSONSerialization.jsonObject(with: Data(first.utf8)) as? [String: Any]
        let payload = envelope?["payload"] as? [String: Any]
        let singleLaunch =
            envelope?["intent"] as? String == "action" && payload?["name"] as? String == "App.launch"
            && payload?["calls"] == nil
        let second = try await generate(singleLaunch ? .launch : .generic)
        try Task.checkCancellation()
        guard canDeliverStructuredResponse(second) else { throw InvalidPlan() }
        return second
    }

    static func canDeliverStructuredResponse(_ text: String) -> Bool {
        guard let envelope = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
            let intent = envelope["intent"] as? String, let spoken = envelope["spokenText"] as? String
        else { return false }
        switch intent {
        case "action": return !PaceActionTagParser.parseActions(from: text).actions.isEmpty
        case "answer", "clarify", "refuse": return !spoken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case "dictate", "edit": return !PaceActionTagParser.parseActions(from: text).actions.isEmpty
        default: return false
        }
    }

    private struct InvalidPlan: LocalizedError {
        var errorDescription: String? { "Glimmer could not produce a valid plan. No action was taken." }
    }
}

nonisolated private final class GlimmerLoopbackDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

@MainActor
final class PaceGlimmerRuntime {
    static let shared = PaceGlimmerRuntime()
    static let modelName = "Muse-Glimmer-1.5-30B-INT4-Q4_K.gguf"
    static let modelURL = URL.applicationSupportDirectory
        .appending(path: "Pace/Models/Muse-Glimmer-1.5").appending(path: modelName)
    static let modelBytes = 15_686_273_440
    static let executable = URL(filePath: "/opt/homebrew/bin/llama-server")

    static var installed: Bool {
        (try? modelURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) == modelBytes
    }

    static var setupIssue: String? {
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            return "Install llama.cpp with Homebrew to use Muse Glimmer 1.5."
        }
        guard installed else { return "Download the 15.7 GB Glimmer model in Planner settings." }
        return nil
    }

    private struct Instance {
        let process: Process
        let endpoint: URL
        let alias: String
        let session: URLSession
        let authorization: String
    }

    static var idleMinutes: Int {
        ProcessInfo.processInfo.physicalMemory >= 48 * 1024 * 1024 * 1024 ? 15 : 3
    }

    private var instance: Instance?
    private var activeRequests = 0
    private var preparation: Task<Bool, Never>?
    private var lastActivity: ContinuousClock.Instant?
    fileprivate var processID: String? { instance?.alias }
    private var underPressure = false
    private var criticalPressureGeneration = 0
    private let pressureFailure = RuntimeFailure(
        message: "Glimmer paused for memory pressure. Free memory and try again.")
    private let pressureSource = DispatchSource.makeMemoryPressureSource(
        eventMask: [.normal, .warning, .critical], queue: .main)

    private init() {
        pressureSource.setEventHandler { [weak self] in
            guard let self else { return }
            self.handlePressure(self.pressureSource.data)
        }
        pressureSource.resume()
    }

    var isRunning: Bool { instance?.process.isRunning == true }

    func preload() {
        let environment = ProcessInfo.processInfo.environment
        guard environment["XCTestConfigurationFilePath"] == nil || environment["PACE_TEST_GLIMMER"] == "1",
            !underPressure, activeRequests == 0, Self.setupIssue == nil
        else { return }
        if isRunning {
            let refreshAfter = Self.idleMinutes * 60 - 10
            if let lastActivity, lastActivity.duration(to: .now) < .seconds(refreshAfter) { return }
        } else {
            stop()
            guard (try? launch()) != nil else { return }
        }
        guard preparation == nil else { return }
        let expectedProcess = processID
        preparation = Task { [weak self] in
            guard let self, !Task.isCancelled, self.processID == expectedProcess else { return false }
            defer { if self.processID == expectedProcess { self.preparation = nil } }
            guard self.activeRequests == 0, !self.underPressure else { return false }
            do {
                _ = try await self.directAnswer("", preparing: true)
                self.lastActivity = .now
                return true
            } catch {
                return false
            }
        }
    }

    func waitForPreparation() async -> Bool {
        await preparation?.value ?? false
    }

    func handlePressure(_ event: DispatchSource.MemoryPressureEvent) {
        if event.contains(.critical) { criticalPressureGeneration += 1 }
        underPressure = !event.isDisjoint(with: [.warning, .critical])
        if underPressure && (activeRequests == 0 || event.contains(.critical)) { stop() }
    }

    func withRequest<Result>(_ operation: @MainActor () async throws -> Result) async throws -> Result {
        try Task.checkCancellation()
        guard !underPressure else { throw pressureFailure }
        let generation = criticalPressureGeneration
        if let preparation {
            let expectedProcess = processID
            _ = await preparation.value
            try Task.checkCancellation()
            guard generation == criticalPressureGeneration, !underPressure else { throw pressureFailure }
            guard expectedProcess == processID else { throw CancellationError() }
        }
        activeRequests += 1
        defer {
            activeRequests -= 1
            if isRunning { lastActivity = .now }
            if activeRequests == 0 && underPressure { stop() }
        }
        do {
            let result = try await operation()
            try Task.checkCancellation()
            guard generation == criticalPressureGeneration else { throw pressureFailure }
            return result
        } catch {
            try Task.checkCancellation()
            if generation != criticalPressureGeneration { throw pressureFailure }
            throw error
        }
    }

    func stop() {
        preparation?.cancel()
        preparation = nil
        lastActivity = nil
        guard let instance else { return }
        self.instance = nil
        instance.session.invalidateAndCancel()
        if instance.process.isRunning { instance.process.terminate() }
    }

    static func arguments(port: Int, alias: String) -> [String] {
        [
            "--offline", "--no-webui", "--host", "127.0.0.1", "--port", String(port),
            "--model", modelURL.path, "--alias", alias, "--ctx-size", "16384",
            "--parallel", "1", "--reasoning-effort", "low", "--reasoning-budget", "0",
            "--swa-full", "--sleep-idle-seconds", String(idleMinutes * 60),
        ]
    }

    private func launch() throws -> Instance {
        if let issue = Self.setupIssue { throw RuntimeFailure(message: issue) }
        let port = Int.random(in: 49152...65535)
        let alias = "pace-glimmer-" + UUID().uuidString
        let token = UUID().uuidString
        let process = Process()
        process.executableURL = Self.executable
        process.arguments = Self.arguments(port: port, alias: alias)
        // Do not inherit provider credentials, proxies or global llama.cpp overrides.
        process.environment = ["LLAMA_API_KEY": token, "HOME": NSHomeDirectory(), "TMPDIR": NSTemporaryDirectory()]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.timeoutIntervalForRequest = 180
        let running = Instance(
            process: process, endpoint: URL(string: "http://127.0.0.1:\(port)/v1")!, alias: alias,
            session: URLSession(configuration: configuration, delegate: GlimmerLoopbackDelegate(), delegateQueue: nil),
            authorization: "Bearer " + token)
        instance = running
        return running
    }

    fileprivate func client(actions: Bool) async throws -> LocalPlannerClient {
        let running = try await readyInstance()
        return LocalPlannerClient(
            baseURL: running.endpoint, modelIdentifier: running.alias,
            requestsStructuredActionOutput: actions, glimmerSession: running.session,
            glimmerAuthorization: running.authorization)
    }

    fileprivate func directAnswer(_ question: String, preparing: Bool = false) async throws -> String {
        let running = try await readyInstance()
        func post(_ path: String, body: [String: Any]) async throws -> [String: Any] {
            try Task.checkCancellation()
            guard instance?.process === running.process else { throw CancellationError() }
            let url = running.endpoint.deletingLastPathComponent().appending(path: path)
            var request = URLRequest(url: url, timeoutInterval: 15)
            request.httpMethod = "POST"
            request.setValue(running.authorization, forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await running.session.data(for: request)
            try Task.checkCancellation()
            guard instance?.process === running.process else { throw CancellationError() }
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { throw PaceEverydayAnswerError.invalidResponse }
            return object
        }
        let template = try await post(
            "apply-template",
            body: [
                "messages": [
                    ["role": "system", "content": PaceGlimmerEverydayClient.instructions],
                    ["role": "user", "content": question],
                ],
                "chat_template_kwargs": ["reasoning_effort": "low"],
            ])
        // Only continue a known Glimmer assistant header in its user-facing channel.
        guard let prompt = template["prompt"] as? String, prompt.hasSuffix("<|start|>assistant") else {
            throw PaceEverydayAnswerError.invalidResponse
        }
        let result = try await post(
            "completion",
            body: [
                "prompt": prompt + " to=user<|message|>", "temperature": 0, "n_predict": preparing ? 1 : 80,
                "stream": false, "cache_prompt": true, "stop": ["<|eot|>", "<|eom|>", "<|start|>"],
            ])
        if preparing { return "" }
        return try PaceGlimmerEverydayClient.validated(result)
    }

    private func readyInstance() async throws -> Instance {
        try Task.checkCancellation()
        if instance?.process.isRunning == false { stop() }
        let running = try instance ?? launch()
        let deadline = ContinuousClock.now + .seconds(120)
        var request = URLRequest(url: running.endpoint.appending(path: "models"), timeoutInterval: 2)
        request.setValue(running.authorization, forHTTPHeaderField: "Authorization")
        while running.process.isRunning && ContinuousClock.now < deadline {
            try Task.checkCancellation()
            if let (data, response) = try? await running.session.data(for: request),
                (response as? HTTPURLResponse)?.statusCode == 200,
                let models = try? JSONDecoder().decode(ModelList.self, from: data),
                models.data.contains(where: { $0.id == running.alias }),
                instance?.process === running.process, running.process.isRunning
            {
                return running
            }
            guard instance?.process === running.process else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(150))
        }
        if instance?.process === running.process { stop() }
        throw RuntimeFailure(message: "Glimmer could not start. Check llama.cpp, model files and free memory.")
    }

    private struct ModelList: Decodable {
        struct Model: Decodable { let id: String }
        let data: [Model]
    }

    private struct RuntimeFailure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
}

@MainActor
struct PaceGlimmerEverydayClient: PaceEverydayAnswerClient {
    var voicePreview: PaceGlimmerVoicePreview? = nil

    static let instructions =
        "You are Pace, a concise voice assistant. Answer in one short sentence. "
        + PaceBoundedTextAnswerPlanner.answerInstructions

    static func accepts(_ question: String) -> Bool {
        question.utf8.count <= 300 && !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !question.contains("<|") && !question.contains("|>")
    }

    static func validated(_ result: [String: Any]) throws -> String {
        guard let stop = result["stop_type"] as? String,
            stop == "eos" || (stop == "word" && result["stopping_word"] as? String == "<|eot|>"),
            result["truncated"] as? Bool == false,
            let text = result["content"] as? String, !text.contains("<|"), !text.contains("|>")
        else { throw PaceEverydayAnswerError.invalidResponse }
        let answer = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !answer.isEmpty else { throw PaceEverydayAnswerError.invalidResponse }
        return answer
    }

    func answer(_ question: PaceEverydayQuestion) async throws -> String {
        guard Self.accepts(question.currentQuestion) else { throw PaceEverydayAnswerError.invalidResponse }
        if let prepared = try await voicePreview?.take(question.currentQuestion) { return prepared }
        let runtime = PaceGlimmerRuntime.shared
        return try await runtime.withRequest {
            try await runtime.directAnswer(question.currentQuestion)
        }
    }
}

/// Owned by one push-to-talk capture. No partial answer reaches speech, history or actions.
@MainActor
final class PaceGlimmerVoicePreview {
    private var candidate: String?
    private var pending: Task<String?, Error>?
    private var process: String?
    private var confirmed = false
    private var started = false
    private let generate: @MainActor (String) async throws -> String

    init(
        generate: @escaping @MainActor (String) async throws -> String = { text in
            try await PaceGlimmerEverydayClient().answer(.init(currentQuestion: text))
        }
    ) {
        self.generate = generate
    }

    deinit { pending?.cancel() }

    func update(_ text: String) {
        guard !confirmed, text != candidate else { return }
        discard()
        guard PaceGlimmerEverydayClient.accepts(text),
            text.split(whereSeparator: { $0.isWhitespace }).count >= 3,
            PaceDeterministicAnswerParser.parse(transcript: text) == nil,
            PaceTextAnswerPurpose.classifiedAnswer(
                prediction: PaceIntentClassifier().classify(text), transcript: text,
                hasScreenSuggestion: false, hasActiveVisualContext: false) == .boundedEverydayAnswer
        else { return }
        candidate = text
        process = PaceGlimmerRuntime.shared.processID
        pending = Task { [weak self, generate, process] in
            do {
                try await Task.sleep(for: .milliseconds(120))
                try Task.checkCancellation()
                guard process == PaceGlimmerRuntime.shared.processID, self?.confirmed == false else { return nil }
                self?.started = true
                return try await generate(text)
            } catch PaceEverydayAnswerError.invalidResponse {
                throw PaceEverydayAnswerError.invalidResponse
            } catch {
                return nil
            }
        }
    }

    func confirm(_ final: String, eligible: Bool = true) -> PaceGlimmerVoicePreview? {
        guard eligible, final == candidate, started, pending != nil else {
            discard()
            return nil
        }
        confirmed = true
        return self
    }

    func take(_ question: String) async throws -> String? {
        guard confirmed, question == candidate, let pending,
            process == PaceGlimmerRuntime.shared.processID
        else { return nil }
        self.pending = nil
        let result = await withTaskCancellationHandler {
            await pending.result
        } onCancel: {
            pending.cancel()
        }
        try Task.checkCancellation()
        guard process == PaceGlimmerRuntime.shared.processID else { return nil }
        return try result.get()
    }

    func discard() {
        pending?.cancel()
        pending = nil
        candidate = nil
        started = false
    }
}
