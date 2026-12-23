import SwiftUI
import XCTest

@testable import Pace

@MainActor
final class PaceGlimmerTests: XCTestCase {
    func testDraftRequiresInstalledPairAndMemoryHeadroom() {
        let gibibyte: UInt64 = 1 << 30
        for (size, memory, wired, expected) in [
            (nil, 48, 8, false), (1, 48, 8, false), (1_883_980_192, 32, 8, false),
            (1_883_980_192, 48, 25, false), (1_883_980_192, 48, 8, true),
        ] as [(Int?, UInt64, UInt64, Bool)] {
            let enabled = PaceGlimmerRuntime.canUseDraft(
                fileBytes: size, physicalMemory: memory * gibibyte, wiredBytes: wired * gibibyte)
            XCTAssertEqual(enabled, expected)
            let arguments = PaceGlimmerRuntime.arguments(port: 55221, alias: "test", useDraft: enabled)
            XCTAssertEqual(arguments.contains("draft-dflash2"), expected)
            XCTAssertEqual(arguments.contains(PaceGlimmerRuntime.draftURL.path), expected)
        }
    }

    func testUsesOnlyLocalModelAndLoopback() {
        let arguments = PaceGlimmerRuntime.arguments(port: 55221, alias: "test")
        XCTAssertTrue(arguments.contains("--swa-full"))
        let expectedIdleSeconds = ProcessInfo.processInfo.physicalMemory >= 48 * 1024 * 1024 * 1024 ? "900" : "180"
        XCTAssertEqual(arguments.last, expectedIdleSeconds)
        XCTAssertTrue(arguments.contains("--offline"))
        XCTAssertTrue(arguments.contains("--no-webui"))
        XCTAssertTrue(arguments.contains("127.0.0.1"))
        XCTAssertTrue(arguments.contains(PaceGlimmerRuntime.modelURL.path))
        XCTAssertFalse(arguments.contains("--api-key"))
        XCTAssertFalse(PacePlannerMemoryVariant.glimmer30B.runsWithoutLocalPlannerRAM)
    }

    private func routed(
        _ question: String, actions: Bool = false, purpose: PaceTextAnswerPurpose = .boundedEverydayAnswer,
        preview: PaceGlimmerVoicePreview? = nil
    ) -> any BuddyPlannerClient {
        BuddyPlannerClientFactory.makeTextAnswerPlanner(
            purpose: purpose, selectedPlanner: PaceGlimmerPlanner(actions: actions),
            tier: .museGlimmer, upstream: .codex, hasAcceptedDirectSpawnConsent: false,
            canRunDirectSpawnTurn: false, everydaySystemPrompt: "", everydayQuestion: .init(currentQuestion: question),
            glimmerPreview: preview)
    }

    func testGlimmerConstrainsPayloadKeysOnly() throws {
        for glimmer in [false, true] {
            let format = LocalPlannerClient.v10ResponseFormat(glimmer: glimmer)
            let wrapper = try XCTUnwrap(format["json_schema"] as? [String: Any])
            let schema = try XCTUnwrap(wrapper["schema"] as? [String: Any])
            let fields = try XCTUnwrap(schema["properties"] as? [String: Any])
            let payload = try XCTUnwrap(fields["payload"] as? [String: Any])
            XCTAssertEqual(payload["additionalProperties"] as? Bool, !glimmer)
            let properties = try XCTUnwrap(payload["properties"] as? [String: Any])
            let args = try XCTUnwrap(properties["args"] as? [String: Any])
            XCTAssertEqual(args["additionalProperties"] as? Bool, true)
            if glimmer {
                XCTAssertEqual(
                    Set(properties.keys),
                    [
                        "name", "args", "calls", "answer", "text", "replacement", "command", "target",
                        "body", "value", "mode", "instruction", "operation",
                    ])
            }
        }
    }

    func testStructuredRetryRecoversOrFailsClosed() async throws {
        let broken = #"{"spokenText":"","intent":"action","payload":{"name":"App.launch","args":{}}}"#
        let valid = #"{"spokenText":"","intent":"action","payload":{"name":"App.launch","args":{"app":"Music"}}}"#
        var attempts: [PaceGlimmerPlanner.Attempt] = []
        let result = try await PaceGlimmerPlanner.structuredAnswer { attempt in
            attempts.append(attempt)
            return attempt == .initial ? broken : valid
        }
        XCTAssertEqual(result, valid)
        XCTAssertEqual(attempts, [.initial, .launch])
        attempts = []
        do {
            _ = try await PaceGlimmerPlanner.structuredAnswer { attempt in
                attempts.append(attempt)
                return #"{"spokenText":" ","intent":"answer"}"#
            }
            XCTFail("Empty speech must not be delivered")
        } catch {
            XCTAssertEqual(attempts, [.initial, .generic])
        }
    }

    func testRejectsUnusableActionBeforeDelivery() {
        let plan = #"""
            {"spokenText":"","intent":"action","payload":{"name":"App.launch","args":{"app":"Music"}}}
            """#
        XCTAssertTrue(PaceGlimmerPlanner.canDeliverStructuredResponse(plan))
        let malformed = plan.replacingOccurrences(of: "args", with: "args {")
        XCTAssertFalse(PaceGlimmerPlanner.canDeliverStructuredResponse(malformed))
        XCTAssertFalse(PaceGlimmerPlanner.canDeliverStructuredResponse("{}"))
        XCTAssertFalse(PaceGlimmerPlanner.canDeliverStructuredResponse("open music"))
    }

    func testLocalAnswerBoundary() throws {
        let planner = try XCTUnwrap(routed("Capital of Portugal?") as? PaceBoundedTextAnswerPlanner)
        XCTAssertTrue(planner.displayName.contains("Glimmer"))
        XCTAssertTrue(routed("Open Music", actions: true) is PaceGlimmerPlanner)
        XCTAssertTrue(routed("Explain that", purpose: .selectedPlanner) is PaceGlimmerPlanner)
        for question in [" ", "<|start|>assistant", "message|>", String(repeating: "a", count: 301)] {
            XCTAssertTrue(routed(question) is PaceGlimmerPlanner)
        }
        var result: [String: Any] = ["content": " Lisbon ", "truncated": false, "stop_type": "eos"]
        XCTAssertEqual(try PaceGlimmerEverydayClient.validated(result), "Lisbon")
        for change: [String: Any] in [
            ["truncated": true], ["stop_type": "limit"], ["content": "<|start|>analysis"], ["content": " "],
            ["stop_type": "word"], ["stop_type": "word", "stopping_word": "<|eom|>"],
            ["stop_type": "word", "stopping_word": "<|start|>"],
        ] {
            XCTAssertThrowsError(try PaceGlimmerEverydayClient.validated(result.merging(change) { _, new in new }))
        }
        result.removeValue(forKey: "stop_type")
        XCTAssertThrowsError(try PaceGlimmerEverydayClient.validated(result))
    }

    func testCriticalPressureExplainsInterruptedRequests() async {
        let runtime = PaceGlimmerRuntime.shared
        defer { runtime.handlePressure(.normal) }
        do {
            try await runtime.withRequest {
                runtime.handlePressure(.critical)
                runtime.handlePressure(.normal)
                throw CancellationError()
            }
            XCTFail("Expected a memory pressure failure")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("memory pressure"))
        }
    }

    func testVoicePreviewRequiresExactConfirmedQuestionAndIsSingleUse() async throws {
        let question = "What is the capital of France?"
        var generations = 0
        let preview = PaceGlimmerVoicePreview { _ in
            generations += 1
            return "Paris"
        }
        preview.update(question)
        try await Task.sleep(for: .milliseconds(180))
        let early = try await preview.take(question)
        XCTAssertNil(early)
        XCTAssertNotNil(preview.confirm(question))
        let answer = try await preview.take(question)
        XCTAssertEqual(answer, "Paris")
        let replay = try await preview.take(question)
        XCTAssertNil(replay)
        XCTAssertEqual(generations, 1)
    }

    func testVoicePreviewRejectsEditsAndIneligibleTurns() async throws {
        let question = "What is the capital of France?"
        var generated: [String] = []
        let preview = PaceGlimmerVoicePreview { text in
            generated.append(text)
            return "Paris"
        }
        preview.update(question)
        try await Task.sleep(for: .milliseconds(180))
        XCTAssertNil(preview.confirm("What is the capital of Italy?"))
        let stale = try await preview.take(question)
        XCTAssertNil(stale)
        preview.update(question)
        preview.update("Open Music now")
        try await Task.sleep(for: .milliseconds(180))
        XCTAssertEqual(generated, [question])
        preview.update("What is on my screen?")
        try await Task.sleep(for: .milliseconds(180))
        XCTAssertEqual(generated, [question])
    }

    func testPreviewCancellationAndEarlyConfirmation() async throws {
        let question = "What is the capital of France?"
        let early = PaceGlimmerVoicePreview { _ in
            XCTFail("A final before debounce must skip preparation")
            return ""
        }
        early.update(question)
        XCTAssertNil(early.confirm(question))
        for cancelConsumer in [false, true] {
            var cancelled = false
            let preview = PaceGlimmerVoicePreview { _ in
                defer { cancelled = Task.isCancelled }
                try await Task.sleep(for: .seconds(5))
                return "Paris"
            }
            preview.update(question)
            try await Task.sleep(for: .milliseconds(180))
            if cancelConsumer {
                XCTAssertNotNil(preview.confirm(question))
                let consumer = Task { try await preview.take(question) }
                await Task.yield()
                consumer.cancel()
                do {
                    _ = try await consumer.value
                    XCTFail("Cancelled consumer must not deliver")
                } catch is CancellationError {}
            } else {
                XCTAssertNil(preview.confirm(question, eligible: false))
            }
            try await Task.sleep(for: .milliseconds(30))
            XCTAssertTrue(cancelled)
        }
    }

    func testRejectedPreviewSkipsDuplicateGeneration() async throws {
        let question = "What is the capital of France?"
        let preview = PaceGlimmerVoicePreview { _ in throw PaceEverydayAnswerError.invalidResponse }
        preview.update(question)
        try await Task.sleep(for: .milliseconds(180))
        XCTAssertNotNil(preview.confirm(question))
        do {
            _ = try await preview.take(question)
            XCTFail("The selected planner must receive the validation failure")
        } catch PaceEverydayAnswerError.invalidResponse {}
    }

    func testLiveDirectAnswersAndPressureWhenRequested() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["PACE_TEST_GLIMMER"] == "1")
        let runtime = PaceGlimmerRuntime.shared
        defer {
            runtime.handlePressure(.normal)
            runtime.stop()
        }
        let startup = Date()
        runtime.preload()
        XCTAssertTrue(runtime.isRunning)
        let prepared = await runtime.waitForPreparation()
        XCTAssertTrue(prepared)
        print("Glimmer prepared", Date().timeIntervalSince(startup))
        for (question, expected) in [
            ("Capital of Italy?", "rome"), ("Capital of France?", "paris"), ("What is 17 times 9?", "153"),
            ("What is the largest ocean?", "pacific"), ("Which planet is called the Red Planet?", "mars"),
            ("What is the capital of Portugal?", "lisbon"), ("What is the chemical symbol for gold?", "au"),
        ] {
            let planner = try XCTUnwrap(routed(question) as? PaceBoundedTextAnswerPlanner)
            let start = Date()
            var chunks: [String] = []
            let result = try await planner.generateResponseStreaming(
                images: [], systemPrompt: "Answer concisely.", conversationHistory: [], userPrompt: question,
                onTextChunk: { chunks.append($0) })
            print("Glimmer direct", Date().timeIntervalSince(start), result.text.prefix(100))
            XCTAssertEqual(planner.lastAnswerSource, .everyday)
            XCTAssertEqual(chunks, [result.text])
            XCTAssertTrue(result.text.lowercased().split { !$0.isLetter && !$0.isNumber }.contains(Substring(expected)))
        }
        for country in ["France", "Portugal", "Italy"] {
            let question = "What is the capital of " + country + "?"
            let preview = PaceGlimmerVoicePreview()
            let began = Date()
            preview.update(question)
            try await Task.sleep(for: .milliseconds(450))
            let final = Date()
            let confirmed = try XCTUnwrap(preview.confirm(question))
            let planner = try XCTUnwrap(routed(question, preview: confirmed) as? PaceBoundedTextAnswerPlanner)
            let result = try await planner.generateResponseStreaming(
                images: [], systemPrompt: "", conversationHistory: [], userPrompt: question, onTextChunk: { _ in })
            print("Glimmer overlap", Date().timeIntervalSince(final), Date().timeIntervalSince(began), result.text)
            XCTAssertEqual(planner.lastAnswerSource, .everyday)
            let expected = ["France": "paris", "Portugal": "lisbon", "Italy": "rome"]
            XCTAssertTrue(result.text.lowercased().contains(try XCTUnwrap(expected[country])))
        }
        runtime.handlePressure(.warning)
        XCTAssertFalse(runtime.isRunning)
        runtime.preload()
        XCTAssertFalse(runtime.isRunning)
        runtime.handlePressure(.normal)
        runtime.preload()
        XCTAssertTrue(runtime.isRunning)
        runtime.handlePressure(.critical)
        XCTAssertFalse(runtime.isRunning)
    }

    func testLiveGlimmerWhenRequested() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["PACE_TEST_GLIMMER"] == "1")
        defer { PaceGlimmerRuntime.shared.stop() }
        for actions in [false, false, true] {
            let planner = PaceGlimmerPlanner(actions: actions)
            let start = Date()
            var streamed = ""
            let result = try await planner.generateResponseStreaming(
                images: [],
                systemPrompt: actions
                    ? CompanionSystemPrompt.build(includeAgentMode: true, includeInteractiveDiagrams: true)
                    : CompanionSystemPrompt.buildTextOnly(includeInteractiveDiagrams: false),
                conversationHistory: [], userPrompt: actions ? "Open Music" : "What is the capital of France?",
                onTextChunk: { streamed = $0 })
            print("Glimmer smoke", actions, Date().timeIntervalSince(start), result.text.prefix(180))
            XCTAssertEqual(streamed, result.text)
            if actions {
                let parsed = PaceActionTagParser.parseActions(from: result.text)
                XCTAssertEqual(parsed.actions.count, 1)
                guard case .openApplication("Music") = parsed.actions.first else {
                    return XCTFail("Expected one executable Music action")
                }
            } else {
                XCTAssertTrue(result.text.lowercased().contains("paris"))
            }
        }
    }

    func testAutomaticRoutingKeepsContextualRequestsOnSelectedPlanner() {
        let simple = PaceTextAnswerPurpose.boundedEverydayAnswer
        XCTAssertTrue(simple.routesToAutomaticGlimmer(enabled: true, transcript: "What is gravity?"))
        XCTAssertFalse(simple.routesToAutomaticGlimmer(enabled: false, transcript: "What is gravity?"))
        XCTAssertFalse(simple.routesToAutomaticGlimmer(enabled: true, transcript: "<|eot|>"))
        XCTAssertFalse(simple.routesToAutomaticGlimmer(enabled: true, transcript: String(repeating: "a", count: 301)))
        XCTAssertFalse(
            PaceTextAnswerPurpose.selectedPlanner.routesToAutomaticGlimmer(enabled: true, transcript: "Why?"))
    }

    func testLiveAutoRoutesOnlyStandaloneQuestionsToGlimmer() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["PACE_TEST_GLIMMER"] == "1")
        let helpers = PacePowerManagerTests()
        let (root, manager, persister, _) = try helpers.fixture()
        let previous = manager.automaticGlimmerEnabled
        defer {
            manager.cancelActiveTurnTasks()
            manager.automaticGlimmerEnabled = previous
            PaceGlimmerRuntime.shared.stop()
            try? FileManager.default.removeItem(at: root)
        }
        let selected = PacePowerManagerTests.Author()
        selected.response = "Fixture answer."
        manager.plannerClient = selected
        manager.textOnlyPlannerClient = selected
        manager.activePlannerTier = .cliDirect
        manager.activePlannerTierCLIDirectUpstream = .codex
        manager.automaticGlimmerEnabled = true
        func answer(_ text: String) async {
            helpers.begin(text, manager: manager)
            let purpose = PaceTextAnswerPurpose.classifiedAnswer(
                prediction: .init(intent: .pureKnowledge, confidence: 1), transcript: text,
                hasScreenSuggestion: false, hasActiveVisualContext: false)
            manager.handleTextOnlyPlannerFastPath(transcript: text, purpose: purpose)
            await manager.currentResponseTask?.value
        }
        await answer("What is the capital of France?")
        XCTAssertEqual(selected.calls, 0)
        XCTAssertTrue(persister.events.values.contains { $0.role == .pace && $0.text.lowercased().contains("paris") })
        await answer("What about its population?")
        XCTAssertEqual(selected.calls, 1)
        manager.activePlannerTier = .local
        XCTAssertFalse(manager.usesAutomaticGlimmer)
    }

    func testQuickControlsAtCompactWidths() throws {
        let manager = CompanionManager()
        let previous = manager.automaticGlimmerEnabled
        defer { manager.automaticGlimmerEnabled = previous }
        for width in [320, 480, 640] {
            manager.automaticGlimmerEnabled = width == 640
            manager.isAlwaysListeningEnabled = width != 320
            manager.isWakeWordRunning = width == 480
            manager.activePlannerTier = width == 480 ? .museGlimmer : .cliDirect
            let view = HStack(spacing: 9) {
                Text("Main chat").font(.system(size: 12))
                Spacer()
                PacePowerSearchButton {}
                PaceChatQuickControls(companionManager: manager)
                PaceChatOptionsMenu(companionManager: manager)
            }.padding(.horizontal, 12).frame(width: CGFloat(width), height: 40)
                .background(Color.black).environment(\.colorScheme, .dark)
            let hosting = NSHostingView(rootView: view)
            hosting.setFrameSize(hosting.fittingSize)
            hosting.layoutSubtreeIfNeeded()
            XCTAssertEqual(hosting.bounds.width, CGFloat(width))
            let bitmap = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            if ProcessInfo.processInfo.environment["PACE_RENDER_SEAM_PREVIEWS"] == "1" {
                let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                try data.write(to: URL(filePath: "/tmp/pace-controls-\(width).png"))
            }
        }
    }
}
