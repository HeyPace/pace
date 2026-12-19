import Foundation

/// Only the process is reused. No user text is sent until the server proves that
/// the new thread has no history, inherited instructions, tools or write access.
@MainActor
final class PaceCodexAnswerConnection {
    static let shared = PaceCodexAnswerConnection(isAuthorized: {
        let configuration = PacePlannerTierStore.loadConfiguration()
        return configuration.tier == .cliDirect && configuration.cliDirectUpstream == .codex
            && PaceCloudBridgeConsent.canRunDirectSpawnTurn(now: Date())
    })

    private final class Session {
        let directory: URL
        let transport: any PaceCodingTransport
        var defaultModel: String?
        var usedThreads = Set<String>()
        var busy = false
        var startup: Task<Void, Never>?
        var idleTimer: Task<Void, Never>?

        init(directory: URL, transport: any PaceCodingTransport) {
            self.directory = directory
            self.transport = transport
        }
    }

    private let isAuthorized: () -> Bool
    private let makeTransport: (URL) -> any PaceCodingTransport
    private var current: Session?
    private var retryAfter = Date.distantPast

    init(
        isAuthorized: @escaping () -> Bool,
        makeTransport: @escaping (URL) -> any PaceCodingTransport = {
            PaceCodingAppServerTransport(workingDirectory: $0, isAnswerPlanner: true)
        }
    ) {
        self.isAuthorized = isAuthorized
        self.makeTransport = makeTransport
    }

    var isReady: Bool { current?.defaultModel != nil && current?.busy == false }

    func prepare() {
        guard current == nil, isAuthorized(), !Task.isCancelled, Date() >= retryAfter else { return }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "pace-answer-" + UUID().uuidString)
        do {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        } catch { return }
        let session = Session(directory: directory, transport: makeTransport(directory))
        current = session
        session.startup = Task {
            defer { session.startup = nil }
            do {
                try await session.transport.open()
                let models = try await session.transport.request("model/list", params: [:])
                guard current === session, isAuthorized(),
                    let model = models.codingObject?["data"]?.codingArray?.compactMap({ $0.codingObject })
                        .first(where: { $0["isDefault"] == .bool(true) })?["id"]?.codingString,
                    !model.isEmpty
                else { throw PaceCodingError.unavailable }
                session.defaultModel = model
                scheduleExpiry(session)
            } catch {
                if current === session {
                    retryAfter = Date().addingTimeInterval(60)
                    await shutdown()
                }
            }
        }
    }

    private func scheduleExpiry(_ session: Session) {
        session.idleTimer?.cancel()
        session.idleTimer = Task { [weak self, weak session] in
            do { try await Task.sleep(for: .seconds(180)) } catch { return }
            guard let self, let session, current === session, !session.busy else { return }
            await shutdown()
        }
    }

    func shutdown() async {
        guard let session = current else { return }
        current = nil
        session.startup?.cancel()
        session.idleTimer?.cancel()
        await session.transport.shutdown()
        try? FileManager.default.removeItem(at: session.directory)
    }

    /// nil permits the normal CLI path only before sending any part of the prompt.
    func answer(prompt: String, everyday: Bool, onSubmit: (String) -> Void = { _ in }) async throws -> String? {
        try Task.checkCancellation()
        guard isAuthorized() else {
            await shutdown()
            throw PaceCodingError.permissionDenied
        }
        prepare()
        guard let session = current, !session.busy, let defaultModel = session.defaultModel else { return nil }
        session.busy = true
        session.idleTimer?.cancel()
        defer { session.busy = false }
        let model = everyday ? "gpt-6-luna" : defaultModel
        let transport = session.transport
        let timer = Task {
            do { try await Task.sleep(for: .seconds(everyday ? 10 : 120)) } catch { return }
            await transport.shutdown()
        }
        defer { timer.cancel() }
        var submitted = false
        do {
            let response = try await transport.request(
                "thread/start",
                params: [
                    "model": .string(model), "modelProvider": .string("openai"),
                    "allowProviderModelFallback": .bool(false),
                    "cwd": .string(session.directory.path), "approvalPolicy": .string("never"),
                    "sandbox": .string("read-only"), "ephemeral": .bool(true), "isolatedDynamicTools": .bool(true),
                    "dynamicTools": .array([]), "environments": .array([]),
                    "baseInstructions": .string("You are Pace, a voice assistant. Do not execute tools."),
                    "developerInstructions": .string(
                        "Follow Pace's system instructions. Return only the requested answer."),
                ])
            guard let policy = response.codingObject, let thread = policy["thread"]?.codingObject,
                let identifier = thread["id"]?.codingString, !identifier.isEmpty,
                session.usedThreads.insert(identifier).inserted, thread["ephemeral"] == .bool(true),
                thread["turns"] == .array([]), policy["isolatedDynamicTools"] == .bool(true),
                policy["instructionSources"] == .array([]), policy["model"] == .string(model),
                policy["modelProvider"] == .string("openai"), policy["approvalPolicy"] == .string("never"),
                let sandbox = policy["sandbox"]?.codingObject, sandbox["type"] == .string("readOnly"),
                sandbox["networkAccess"] == .bool(false)
            else { throw PaceCodingError.unsafePolicy }
            let events = await transport.events()
            var params: [String: PaceMCPJSONValue] = [
                "threadId": .string(identifier),
                "input": .array([.object(["type": .string("text"), "text": .string(prompt)])]),
            ]
            if everyday { params["effort"] = .string("low") }
            try Task.checkCancellation()
            guard current === session, isAuthorized() else { throw PaceCodingError.permissionDenied }
            onSubmit(model)
            submitted = true
            let started = try await transport.request("turn/start", params: params)
            guard let turn = started.codingObject?["turn"]?.codingObject?["id"]?.codingString, !turn.isEmpty
            else { throw PaceCodingError.invalidProtocol }
            let text = try await Self.completedAnswer(events: events, thread: identifier, turn: turn)
            let released = try await transport.request("thread/unsubscribe", params: ["threadId": .string(identifier)])
            guard released.codingObject?["status"] == .string("unsubscribed"), current === session, isAuthorized()
            else { throw PaceCodingError.invalidProtocol }
            try Task.checkCancellation()
            if session.usedThreads.count >= 64 { await shutdown() } else { scheduleExpiry(session) }
            return text
        } catch {
            if current === session { await shutdown() }
            try Task.checkCancellation()
            guard isAuthorized() else { throw PaceCodingError.permissionDenied }
            if submitted { throw error }
            retryAfter = Date().addingTimeInterval(60)
            return nil
        }
    }

    private static func completedAnswer(
        events: AsyncStream<PaceCodingTransportEvent>, thread: String, turn: String
    ) async throws -> String {
        var finalAnswer: String?
        for await event in events {
            try Task.checkCancellation()
            guard case .message(let message) = event, message["id"] == nil,
                let method = message["method"]?.codingString
            else { throw PaceCodingError.invalidProtocol }
            guard let params = message["params"]?.codingObject, params["threadId"] == .string(thread) else { continue }
            switch method {
            case "item/completed":
                guard params["turnId"] == .string(turn), let item = params["item"]?.codingObject
                else { throw PaceCodingError.invalidProtocol }
                switch item["type"]?.codingString {
                case "userMessage", "reasoning": continue
                case "agentMessage":
                    if item["phase"] == .string("commentary") { continue }
                    guard item["phase"] == .string("final_answer"), finalAnswer == nil,
                        let text = item["text"]?.codingString,
                        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    else { throw PaceCodingError.invalidProtocol }
                    finalAnswer = text
                default: throw PaceCodingError.unsafePolicy
                }
            case "turn/completed":
                guard let completed = params["turn"]?.codingObject, completed["id"] == .string(turn),
                    completed["status"] == .string("completed"),
                    completed["error"] == nil || completed["error"] == .null,
                    let finalAnswer
                else { throw PaceCodingError.invalidProtocol }
                return finalAnswer
            case "error": throw PaceCodingError.invalidProtocol
            default: continue
            }
        }
        throw PaceCodingError.disconnected
    }
}
