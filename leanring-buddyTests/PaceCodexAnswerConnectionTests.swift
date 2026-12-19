import Foundation
import Testing

@testable import Pace

private actor AnswerWire: PaceCodingTransport {
    enum Mode { case normal, unsafe, repeatThread, stall, failed, wrongTurn, tool }
    private let mode: Mode
    private let channel = AsyncStream<PaceCodingTransportEvent>.makeStream()
    private(set) var threads = 0
    private(set) var prompts: [String] = []
    private(set) var released = 0
    private(set) var closed = false
    init(_ mode: Mode) { self.mode = mode }
    func open() {}
    func events() -> AsyncStream<PaceCodingTransportEvent> { channel.stream }
    func reply(id: PaceMCPJSONValue, result: PaceMCPJSONValue?, error: String?) { Issue.record("Unexpected reply") }
    func shutdown() {
        closed = true
        channel.continuation.finish()
    }

    func request(_ method: String, params: [String: PaceMCPJSONValue]) throws -> PaceMCPJSONValue {
        switch method {
        case "model/list":
            return .object(["data": .array([.object(["id": .string("automatic"), "isDefault": .bool(true)])])])
        case "thread/start":
            threads += 1
            #expect(params["input"] == nil)
            #expect(params["ephemeral"] == .bool(true))
            #expect(params["isolatedDynamicTools"] == .bool(true))
            #expect(params["dynamicTools"] == .array([]))
            #expect(params["environments"] == .array([]))
            return .object([
                "model": params["model"]!, "modelProvider": .string("openai"), "approvalPolicy": .string("never"),
                "thread": .object([
                    "id": .string(mode == .repeatThread ? "1" : String(threads)),
                    "ephemeral": .bool(true), "turns": .array([]),
                ]),
                "isolatedDynamicTools": .bool(mode != .unsafe), "instructionSources": .array([]),
                "sandbox": .object(["type": .string("readOnly"), "networkAccess": .bool(false)]),
            ])
        case "turn/start":
            let thread = params["threadId"]!
            prompts.append(params["input"]!.codingArray!.first!.codingObject!["text"]!.codingString!)
            if mode != .stall {
                func send(_ method: String, _ fields: [String: PaceMCPJSONValue]) {
                    channel.continuation.yield(.message(["method": .string(method), "params": .object(fields)]))
                }
                let finalItem: PaceMCPJSONValue = .object([
                    "type": .string(mode == .tool ? "commandExecution" : "agentMessage"),
                    "phase": .string("final_answer"), "text": .string("answer-\(threads)"),
                ])
                send("item/completed", ["threadId": .string("old"), "turnId": .string("stale"), "item": finalItem])
                send(
                    "item/completed",
                    ["threadId": thread, "turnId": .string(mode == .wrongTurn ? "other" : "turn"), "item": finalItem])
                send(
                    "turn/completed",
                    [
                        "threadId": thread,
                        "turn": .object([
                            "id": .string("turn"),
                            "status": .string(mode == .failed ? "failed" : "completed"),
                        ]),
                    ])
            }
            return .object(["turn": .object(["id": .string("turn")])])
        case "thread/unsubscribe":
            released += 1
            return .object(["status": .string("unsubscribed")])
        default: throw PaceCodingError.invalidProtocol
        }
    }
}

@MainActor
struct PaceCodexAnswerConnectionTests {
    private func ready(_ wire: AnswerWire) async throws -> PaceCodexAnswerConnection {
        let connection = PaceCodexAnswerConnection(isAuthorized: { true }, makeTransport: { _ in wire })
        connection.prepare()
        for _ in 0..<100 where !connection.isReady { try await Task.sleep(for: .milliseconds(5)) }
        try #require(connection.isReady)
        return connection
    }

    @Test func revocationBeforeSubmissionStopsTheTurnWithoutFallback() async throws {
        let wire = AnswerWire(.normal)
        var authorized = true
        let connection = PaceCodexAnswerConnection(isAuthorized: { authorized }, makeTransport: { _ in wire })
        connection.prepare()
        for _ in 0..<100 where !connection.isReady { try await Task.sleep(for: .milliseconds(5)) }
        try #require(connection.isReady)
        authorized = false
        do {
            _ = try await connection.answer(prompt: "private", everyday: true)
            Issue.record("Should not fall back after consent changed")
        } catch PaceCodingError.permissionDenied {}
        #expect(await wire.prompts.isEmpty)
        #expect(await wire.closed)
    }

    @Test func coldConnectionReturnsImmediatelyWithoutQueuingPrompt() async throws {
        let wire = AnswerWire(.normal)
        let connection = PaceCodexAnswerConnection(isAuthorized: { true }, makeTransport: { _ in wire })
        let result = try await connection.answer(prompt: "handled by exec", everyday: true)
        #expect(result == nil)
        for _ in 0..<100 where !connection.isReady { try await Task.sleep(for: .milliseconds(5)) }
        try #require(connection.isReady)
        #expect(await wire.prompts.isEmpty)
        await connection.shutdown()
    }

    @Test func automaticTextFactoryDeliversOneSealedAnswerPerRequest() async throws {
        let wire = AnswerWire(.normal)
        let connection = try await ready(wire)
        let selected = PaceLocalCLIPlannerClient(upstream: .codex, modelIdentifier: nil)
        var messages: [String] = []
        for purpose in [PaceTextAnswerPurpose.selectedPlanner, .boundedEverydayAnswer] {
            let planner = BuddyPlannerClientFactory.makeTextAnswerPlanner(
                purpose: purpose, selectedPlanner: selected, tier: .cliDirect, upstream: .codex,
                hasAcceptedDirectSpawnConsent: true, canRunDirectSpawnTurn: true,
                everydaySystemPrompt: "Everyday", answerConnection: connection)
            let response = try await planner.generateResponseStreaming(
                images: [], systemPrompt: "General", conversationHistory: [],
                userPrompt: "Question", onTextChunk: { messages.append($0) })
            #expect(response.text == messages.last)
        }
        #expect(messages == ["answer-1", "answer-2"])
        let prompts = await wire.prompts
        try #require(prompts.count == 2)
        #expect(prompts[0].contains("General"))
        #expect(prompts[1].contains("Everyday"))
        #expect(!prompts[1].contains("General"))
        await connection.shutdown()
    }

    @Test func onlyProcessIsReused() async throws {
        let wire = AnswerWire(.normal)
        let connection = try await ready(wire)
        #expect(try await connection.answer(prompt: "first", everyday: true) == "answer-1")
        #expect(try await connection.answer(prompt: "second", everyday: false) == "answer-2")
        #expect(await wire.prompts == ["first", "second"])
        #expect(await wire.released == 2)
        await connection.shutdown()
        #expect(await wire.closed)
    }

    @Test func refusesUnisolatedOrRepeatedThreadBeforeSending() async throws {
        for mode in [AnswerWire.Mode.unsafe, .repeatThread] {
            let wire = AnswerWire(mode)
            let connection = try await ready(wire)
            if mode == .repeatThread { _ = try await connection.answer(prompt: "first", everyday: true) }
            #expect(try await connection.answer(prompt: "private", everyday: false) == nil)
            #expect(await wire.prompts.contains("private") == false)
            #expect(await wire.closed)
        }
    }

    @Test func rejectsInvalidCompletionWithoutReplay() async throws {
        for mode in [AnswerWire.Mode.failed, .wrongTurn, .tool] {
            let wire = AnswerWire(mode)
            let connection = try await ready(wire)
            do {
                _ = try await connection.answer(prompt: "once", everyday: true)
                Issue.record("Expected terminal failure")
            } catch is PaceCodingError {}
            #expect(await wire.closed)
            #expect(await wire.prompts == ["once"])
        }
    }

    @Test func cancellationTearsDownOwnedProcess() async throws {
        let wire = AnswerWire(.stall)
        let connection = try await ready(wire)
        let task = Task { try await connection.answer(prompt: "cancel", everyday: true) }
        for _ in 0..<100 {
            if await !wire.prompts.isEmpty { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        task.cancel()
        do {
            _ = try await task.value
            Issue.record("Cancellation returned an answer")
        } catch is CancellationError {}
        #expect(await wire.prompts == ["cancel"])
        #expect(await wire.closed)
    }

    @Test func noConsentNeverStartsTransport() async throws {
        let connection = PaceCodexAnswerConnection(
            isAuthorized: { false },
            makeTransport: { _ in
                Issue.record("Should not launch")
                return AnswerWire(.normal)
            })
        do {
            _ = try await connection.answer(prompt: "private", everyday: true)
            Issue.record("Revoked consent permitted fallback")
        } catch PaceCodingError.permissionDenied {}
    }

    @Test func processIsReadOnlyAndToolFree() {
        let flags = PaceCodingAppServerTransport.arguments(mcpOverrides: [:], isAnswerPlanner: true)
        #expect(flags.contains("shell_tool"))
        #expect(flags.contains("plugins"))
        #expect(flags.contains("sandbox_mode=\"read-only\""))
        #expect(flags.contains("approval_policy=\"never\""))
        #expect(!flags.joined().contains("workspace-write"))
    }
}
