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
        let client = try await PaceGlimmerRuntime.shared.client(actions: usesStructuredActionOutput)
        try Task.checkCancellation()
        return try await client.generateResponseStreaming(
            images: [], systemPrompt: systemPrompt, conversationHistory: conversationHistory,
            userPrompt: userPrompt, onTextChunk: onTextChunk)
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

    private var instance: Instance?

    func stop() {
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
            "--sleep-idle-seconds", "180",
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

    func client(actions: Bool) async throws -> LocalPlannerClient {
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
                return LocalPlannerClient(
                    baseURL: running.endpoint, modelIdentifier: running.alias,
                    requestsStructuredActionOutput: actions, glimmerSession: running.session,
                    glimmerAuthorization: running.authorization)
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
