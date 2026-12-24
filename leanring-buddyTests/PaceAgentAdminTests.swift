import AppKit
import SwiftUI
import XCTest

@testable import Pace

@MainActor
final class PaceAgentAdminTests: XCTestCase {
    func testSlowLaunchTeachesPhrasingWithoutReplayingTheDestination() throws {
        let suite = "launch-tests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let learner = PaceLaunchLearning(defaults: defaults)
        let input = "Could you quickly pull up GitHub for me?"
        let next = "Could you quickly pull up Hacker News for me?"
        let success = PaceActionExecutionObservation(toolName: "open_url", summary: "", didOpenURL: true)
        let failure = PaceActionExecutionObservation(toolName: "open_url", summary: "Opened URL: https://github.com")
        let github = PaceParsedAction.openURL("https://github.com/")
        func observe(_ actions: [PaceParsedAction], _ time: Int, _ result: PaceActionExecutionObservation) {
            learner.observe(input, plannerMilliseconds: time, plan: .serial(actions: actions), observations: [result])
        }
        observe([github], 1999, success)
        observe([github], 2000, failure)
        observe([github, github], 2300, success)
        observe([.openURL("https://github.com.evil.invalid")], 2100, success)
        observe([.openURL("https://github.com/settings")], 2100, success)
        XCTAssertNil(learner.route(input))
        observe([github], 2000, success)
        XCTAssertEqual(learner.evidence.patterns.map(\.phrase), ["could you quickly pull up [site] for me"])
        XCTAssertNil(PaceFastActionCommandParser.parse(transcript: next, isFinalTranscript: false))
        let restarted = PaceLaunchLearning(defaults: defaults)
        let shortcut = try XCTUnwrap(restarted.route(next))
        XCTAssertTrue(shortcut.agrees(with: .serial(actions: [.openURL("https://news.ycombinator.com")])))
        XCTAssertFalse(shortcut.agrees(with: .serial(actions: [github])))
        for target in [
            "not GitHub", "GitHub and Slack", "my bank", "github.com", "Slack", "GitHub in Safari",
            "GitHub if possible", "GitHub then type yes", "GitHub/settings", "GitHub tomorrow",
        ] {
            XCTAssertNil(restarted.route("Could you quickly pull up \(target) for me?"))
        }
        restarted.record(shortcut, observations: [success])
        XCTAssertEqual(restarted.evidence.hits, 1)
        XCTAssertEqual(restarted.evidence.patterns.first?.successes, 1)
        XCTAssertEqual(restarted.evidence.patterns.first?.plannerMilliseconds, 2000)
        XCTAssertFalse(
            String(decoding: try JSONEncoder().encode(restarted.evidence), as: UTF8.self).lowercased().contains(
                "github"))
        restarted.setEnabled(false)
        XCTAssertNil(restarted.route(next))
        restarted.setEnabled(true)
        restarted.record(shortcut, observations: [failure])
        XCTAssertEqual(restarted.evidence.withdrawals, 1)
        XCTAssertNil(PaceLaunchLearning(defaults: defaults).route(input))
    }

    func testAppLearningRequiresConfirmedSingleLaunchAndRespectsReset() throws {
        let suite = "launch-tests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let learner = PaceLaunchLearning(defaults: defaults)
        let input = "Would you mind opening Slack?"
        let next = "Would you mind opening Notes?"
        let confirmed = PaceActionExecutionObservation(toolName: "open_app", summary: "", confirmedAction: true)
        func observe() {
            learner.observe(
                input, plannerMilliseconds: 4000, plan: .serial(actions: [.openApplication("Slack")]),
                observations: [confirmed])
        }
        observe()
        let match = try XCTUnwrap(learner.route(next))
        XCTAssertTrue(match.agrees(with: .serial(actions: [.openApplication("Notes")])))
        XCTAssertNil(learner.route("Would you mind opening YouTube?"))
        learner.record(match, observations: [])
        XCTAssertNil(learner.route(next))
        observe()
        learner.reset()
        observe()
        XCTAssertFalse(learner.evidence.enabled)
        XCTAssertTrue(learner.evidence.patterns.isEmpty)
        XCTAssertNil(learner.route(input))
    }

    func testQuickCommandsAvoidPlanningAndDuplicateLaunches() async throws {
        let fixture = PacePowerManagerTests()
        let (root, manager, _, _) = try fixture.fixture()
        defer {
            manager.cancelActiveTurnTasks()
            try? FileManager.default.removeItem(at: root)
        }
        let planner = PacePowerManagerTests.Author()
        manager.plannerClient = planner
        manager.textOnlyPlannerClient = planner
        XCTAssertFalse(manager.showQuickCommandHelp("preview the PDF on my desktop"))
        var staleScroll = PaceScrollContinuation(direction: .down, windowNumber: 1, threadID: "other")
        XCTAssertFalse(manager.handleQuickCommand("again", previousScroll: staleScroll, turnID: nil))
        staleScroll = PaceScrollContinuation(direction: .down, windowNumber: 1, threadID: nil, expires: .now)
        XCTAssertFalse(manager.handleQuickCommand("a little more", previousScroll: staleScroll, turnID: nil))
        let classifier = LaunchClassifier()
        manager.intentClassifier = classifier
        manager.captureScreensForPlanner = {
            XCTFail("Quick command requested a screenshot")
            return []
        }
        var destinations: [String] = []
        let executor = manager.actionExecutor
        executor.websiteDispatchOverride = { url in
            destinations.append(url.absoluteString)
            return true
        }
        for transcript in ["show commands", "preview open Hacker News", "dry run delete files", "open Hacker News"] {
            fixture.begin(transcript, manager: manager)
            await manager.sendTranscriptToPlannerWithScreenshotAsync(
                transcript: transcript, turnLease: manager.turnLeaseRegistry.currentLease)
            await manager.currentResponseTask?.value
            XCTAssertEqual(destinations.count, transcript == "open Hacker News" ? 1 : 0)
        }
        XCTAssertEqual(classifier.calls, 0)
        XCTAssertEqual(planner.calls, 0)
        XCTAssertEqual(destinations, ["https://news.ycombinator.com"])
        executor.beginUserTurn()
        let launch = PaceActionExecutionPlan.serial(actions: [.openURL("https://github.com")])
        _ = await executor.executeActionPlanWithReceipt(launch, screenCaptures: [], checksRepeatedClick: true)
        executor.hasAttemptedInspectionRecovery = true
        let stopped = await executor.executeActionPlanWithReceipt(
            .serial(actions: [.openURL("https://github.com/"), .openURL("https://reddit.com")]),
            screenCaptures: [], checksRepeatedClick: true)
        XCTAssertTrue(stopped.executedPlan.flattenedActions.isEmpty)
        XCTAssertEqual(stopped.observations.first?.terminalReason, .inspectionInterrupted)
        XCTAssertEqual(destinations.count, 2)
        executor.beginUserTurn()
        _ = await executor.executeActionPlanWithReceipt(launch, screenCaptures: [], checksRepeatedClick: true)
        XCTAssertEqual(destinations.count, 3)
    }

    func testFocusedShortcutsAndScrollContinuation() throws {
        for phrase in ["next tab", "previous tab", "new tab", "zoom in", "zoom out", "reset zoom", "press cmd+t"] {
            let shortcut = PaceFastActionCommandParser.parseBrowserNavigation(
                transcript: phrase, frontmostApplication: { ("com.apple.Safari", 42) })
            XCTAssertEqual(shortcut?.browserProcessIdentifier, 42)
            XCTAssertNil(
                PaceFastActionCommandParser.parseBrowserNavigation(
                    transcript: phrase, frontmostApplication: { ("com.apple.Terminal", 43) }))
        }
        XCTAssertNil(PaceFastActionCommandParser.browserShortcut("next tab and send a message"))
        XCTAssertNil(PaceFastActionCommandParser.parse(transcript: "scroll down a bit", isFinalTranscript: false))
        var scroll = PaceScrollContinuation(direction: .up, windowNumber: 5, threadID: "one")
        let result = scroll.repeatScroll("a little more", window: 5, thread: "one")
        guard case .scroll(.up, 1, _) = result?.executionPlan.flattenedActions.first else { return XCTFail() }
        XCTAssertNil(scroll.repeatScroll("again", window: 6, thread: "one"))
        XCTAssertNil(scroll.repeatScroll("again", window: 5, thread: "two"))
        scroll.expires = .now
        XCTAssertNil(scroll.repeatScroll("again", window: 5, thread: "one"))
    }

    func testStandaloneShortcutSkipsSettlingButRechecksFocus() async throws {
        let executor = PaceActionExecutor(actionsAreEnabledOverride: true)
        let target: Int32 = 42
        var posted: [CGEventType] = []
        let stale = await executor.pressKey(
            named: "r", withModifiers: [.command], standaloneShortcutTarget: -1, focusedProcess: { target },
            post: { posted.append($0.type) })
        XCTAssertEqual(stale.terminalReason, .staleApplicationTarget)
        XCTAssertTrue(posted.isEmpty)
        let started = ContinuousClock.now
        _ = await executor.pressKey(
            named: "r", withModifiers: [.command], standaloneShortcutTarget: target, focusedProcess: { target },
            post: { posted.append($0.type) })
        let standalone = started.duration(to: .now)
        XCTAssertEqual(posted, [.keyDown, .keyUp])
        let plannedStart = ContinuousClock.now
        _ = await executor.pressKey(named: "r", withModifiers: [.command], post: { posted.append($0.type) })
        let planned = plannedStart.duration(to: .now)
        print("Shortcut timing standalone \(standalone), planned \(planned)")
        XCTAssertGreaterThan(planned, .milliseconds(240))
        XCTAssertLessThan(standalone, .milliseconds(200))
    }

    func testIdleVoiceTurnRemainsStoppableOnlyUntilItFinishes() throws {
        let (root, manager, _, _) = try PacePowerManagerTests().fixture()
        defer {
            manager.cancelActiveTurnTasks()
            try? FileManager.default.removeItem(at: root)
        }
        manager.beginConversationRequest("read it")
        manager.voiceState = .idle
        XCTAssertTrue(manager.hasWorkToStop)
        manager.recordConversationTurn(userTranscript: "read it", assistantResponse: "done")
        XCTAssertFalse(manager.hasWorkToStop)
        for request in ["preview delete the file", "preview close the document", "preview rename this file"] {
            XCTAssertTrue(manager.showQuickCommandHelp(request))
        }
    }

    func testDoubleEscapeDoesNotConsumeKeyboardEvents() throws {
        let monitor = GlobalPushToTalkShortcutMonitor(shortcutOption: .rightOption)
        var stops = 0
        monitor.onStopRequested = { stops += 1 }
        let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true))
        event.flags = []
        for timestamp: UInt64 in [1, 600_000_000, 700_000_000] {
            event.timestamp = timestamp
            XCTAssertNotNil(monitor.handleGlobalEventTap(eventType: .keyDown, event: event))
        }
        XCTAssertEqual(stops, 1)
        event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        for timestamp: UInt64 in [800_000_000, 900_000_000] {
            event.timestamp = timestamp
            _ = monitor.handleGlobalEventTap(eventType: .keyDown, event: event)
        }
        XCTAssertEqual(stops, 1)
    }

    private final class LaunchClassifier: PaceIntentClassifying {
        var calls = 0
        func classify(_ transcript: String) async -> PaceIntentPrediction {
            calls += 1
            return .init(intent: .screenAction, confidence: 1)
        }
        func classify(_ transcript: String, conversationHistory: [(userTranscript: String, assistantResponse: String)])
            async -> PaceIntentPrediction
        {
            await classify(transcript)
        }
    }

    func testLearnedRouteReachesLocalExecutorOnceAndWithdrawsOnFailure() async throws {
        let suite = "launch-integration-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let fixture = PacePowerManagerTests()
        let (root, manager, _, _) = try fixture.fixture()
        defer {
            manager.cancelActiveTurnTasks()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        manager.launchLearning = PaceLaunchLearning(defaults: defaults)
        manager.launchLearning.observe(
            "Pull up GitHub for me", plannerMilliseconds: 3500,
            plan: .serial(actions: [.openURL("https://github.com")]),
            observations: [.init(toolName: "open_url", summary: "", didOpenURL: true)])
        let planner = PacePowerManagerTests.Author()
        manager.plannerClient = planner
        manager.textOnlyPlannerClient = planner
        manager.intentClassifier = LaunchClassifier()
        manager.captureScreensForPlanner = {
            XCTFail("Learned launch requested screen context")
            return []
        }
        var destinations: [String] = []
        manager.actionExecutor.websiteDispatchOverride = { url in
            destinations.append(url.absoluteString)
            return destinations.count == 1
        }
        for name in ["Hacker News", "Reddit"] {
            let transcript = "Pull up \(name) for me"
            fixture.begin(transcript, manager: manager)
            await manager.sendTranscriptToPlannerWithScreenshotAsync(
                transcript: transcript, turnLease: manager.turnLeaseRegistry.currentLease)
            await manager.currentResponseTask?.value
            XCTAssertEqual(manager.recentToolCallDebugRecords.first?.lane, .fastPath)
        }
        XCTAssertEqual(planner.calls, 0)
        XCTAssertEqual(destinations, ["https://news.ycombinator.com", "https://reddit.com"])
        XCTAssertEqual(manager.launchLearning.evidence.hits, 1)
        XCTAssertEqual(manager.launchLearning.evidence.withdrawals, 1)
        XCTAssertNil(manager.launchLearning.route("Pull up GitHub for me"))
    }

    func testOfflineChecksAndRaces() {
        let results = PaceLabCheck.run()
        XCTAssertEqual(results.count, 6)
        XCTAssertEqual(results.filter { !$0.passed }.map(\.id), [])
        for (stop, count) in [(240, 0), (300, 0), (350, 1), (380, 1), (400, 2)] {
            let result = PaceCancellationTrial(stop: stop, ignored: false)
            XCTAssertEqual(result.effects.count, count)
            XCTAssertTrue(result.passed)
            XCTAssertEqual(PaceCancellationTrial(stop: stop, ignored: true).passed, count == 2)
        }
    }

    func testLearningAndRollbackOnlyChangeTheOrderOfTies() throws {
        let suite = "admin-tests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let experiment = PaceSearchExperiment(defaults: defaults)
        let results = ["Airplane", "Plan day", "Plan", "Cooking"].map { name in
            PacePowerBrowserResult.power(
                .init(
                    id: name, name: name, summary: "", source: "", category: .saved, isEnabled: true, actions: [.show]))
        }
        func choose(_ name: String) { experiment.chose("power/" + name, query: "plan", results: results) }
        let baseline = PaceSearchOrder.ranked(results, query: "plan", candidate: false)
        let candidate = PaceSearchOrder.ranked(results, query: "plan", candidate: true)
        XCTAssertEqual(baseline.map(\.name), ["Plan", "Airplane", "Plan day"])
        XCTAssertEqual(candidate.map(\.name), ["Plan", "Plan day", "Airplane"])
        XCTAssertEqual(
            PaceSearchOrder.ranked(results, query: "", candidate: true).map(\.id),
            PaceSearchOrder.ranked(results, query: "", candidate: false).map(\.id))
        choose("Plan day")
        XCTAssertEqual(experiment.evidence, PaceSearchEvidence())
        experiment.setEnabled(true)
        choose("Plan")
        choose("Missing")
        XCTAssertEqual(experiment.evidence.ties, 1)
        for _ in 0..<9 { choose("Plan day") }
        XCTAssertFalse(experiment.evidence.usesCandidate)
        choose("Airplane")
        XCTAssertTrue(experiment.evidence.usesCandidate)
        XCTAssertEqual(experiment.evidence.lastWins, 9)
        XCTAssertEqual(PaceSearchExperiment(defaults: defaults).evidence, experiment.evidence)
        experiment.setEnabled(false)
        XCTAssertFalse(experiment.evidence.usesCandidate)
        choose("Airplane")
        XCTAssertEqual(experiment.evidence.losses, 0)
        experiment.setEnabled(true)
        for _ in 0..<5 {
            choose("Plan day")
            choose("Airplane")
        }
        XCTAssertFalse(experiment.evidence.usesCandidate)
        XCTAssertEqual(experiment.evidence.lastWins, 5)
        XCTAssertEqual(experiment.evidence.batches, 2)
        let stored = try JSONEncoder().encode(experiment.evidence)
        XCTAssertFalse(String(decoding: stored, as: UTF8.self).lowercased().contains("plan"))
        experiment.reset()
        XCTAssertEqual(PaceSearchExperiment(defaults: defaults).evidence, PaceSearchEvidence())
    }

    private func sample() throws -> PaceAgentTrace {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        return try XCTUnwrap(
            PaceAgentTrace(
                trigger: .pushToTalk,
                timestamps: [
                    .pttPress: start, .firstDraft: start + 0.5, .audioCaptured: start + 0.75, .sttComplete: start + 1,
                    .intentClassified: start + 1.125,
                    .vlmStart: start + 1.125, .vlmComplete: start + 1.375, .plannerStart: start + 1.25,
                    .plannerFirstToken: start + 1.5, .plannerComplete: start + 2, .toolExecStart: start + 2,
                    .toolExecComplete: start + 2.25, .ttsFirstDispatch: start + 1.75, .ttsComplete: start + 3,
                ]))
    }

    func testMissingMeasurementsAreNotZeroAndOverlapIsPreserved() throws {
        let trace = try sample()
        XCTAssertEqual(trace.total, 3000)
        XCTAssertEqual(trace.firstDraft, 500)
        XCTAssertEqual(trace.finalization, 250)
        XCTAssertEqual(trace.firstToken, 250)
        XCTAssertEqual(trace.firstDispatch, 750)
        XCTAssertEqual(trace.spans.count, 6)
        XCTAssertGreaterThan(trace.spans.reduce(0) { $0 + $1.duration }, trace.total)
        let now = Date()
        let incomplete = try XCTUnwrap(
            PaceAgentTrace(
                trigger: .deeplink,
                timestamps: [
                    .pttPress: now, .ttsComplete: now + 1, .plannerStart: now + 0.5, .plannerComplete: now,
                ]))
        XCTAssertTrue(incomplete.spans.isEmpty)
        XCTAssertNil(incomplete.firstToken)
        XCTAssertNil(incomplete.firstDraft)
        XCTAssertNil(incomplete.finalization)
        XCTAssertNil(incomplete.firstDispatch)
        XCTAssertNil(PaceAgentTrace(trigger: .pushToTalk, timestamps: [:]))
    }

    func testConsoleRendering() throws {
        let trace = try sample()
        let manager = CompanionManager()
        func record(_ lane: PaceToolCallDebugRecord.Lane, _ latency: Int?) -> PaceToolCallDebugRecord {
            .init(
                transcript: "", lane: lane, routingDetail: "", screenElementCount: lane == .planner ? 3 : nil,
                rawPlannerOutput: "", spokenText: "", parsedActionsSummary: "", dispatchSummary: "",
                plannerLatencyMs: latency)
        }
        manager.recentToolCallDebugRecords = [
            record(.textOnly, 300), record(.textOnly, nil), record(.textOnly, 100),
            record(.planner, 500), record(.fastPath, nil),
        ]
        for milliseconds in [1999, 2000, 13843] {
            manager.recentToolCallDebugRecords.append(
                .init(
                    transcript: "", lane: .planner, routingDetail: "", rawPlannerOutput: "", spokenText: "",
                    parsedActionsSummary: "open_url: example", dispatchSummary: "", plannerLatencyMs: milliseconds))
        }
        XCTAssertEqual(PaceDebugSettingsTab.slowWebsitePlans(manager.recentToolCallDebugRecords), [2000, 13843])
        for section in PaceDebugSettingsTab.Section.allCases {
            try render(
                PaceDebugSettingsTab(companionManager: manager, navigate: { _ in }, initialSection: section),
                width: 620, name: section.rawValue)
        }
        let admin = PaceDebugSettingsTab(companionManager: manager, navigate: { _ in })
        for width in [390, 520, 744, 1024] {
            try render(
                PaceDialogueMessageView(
                    message: .init(
                        id: "live-speech-draft", author: .user,
                        bodyText: "Can you please open GitHub and show me my latest pull requests?",
                        createdAt: .distantFuture),
                    appearance: .default
                ).frame(minHeight: 95), width: width, name: "draft")
        }
        for width in [390, 744, 1024] {
            try render(admin.launchControls, width: width, name: "launches")
        }
        for width in [620, 700, 744] {
            try render(PaceTraceConsole(traces: [trace], selected: .constant(trace.id)), width: width, name: "trace")
            try render(PaceCancellationView(stop: .constant(350), ignore: .constant(false)), width: width, name: "race")
        }
    }

    func testTimingRecordsSurviveRestartWithoutBorrowingPreviousTurn() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let audit = PaceAPIAuditLog(logFileURL: url)
        _ = audit.beginTurn()
        let budget = PaceLatencyBudget(audit: audit)
        _ = budget.startTurn(trigger: .pushToTalk)
        budget.mark(.sttComplete)
        _ = budget.startTurn(trigger: .deeplink)
        budget.cancelTurn()
        budget.cancelTurn()
        _ = budget.startTurn(trigger: .pushToTalk)
        budget.finishTurn()
        budget.finishTurn()
        audit.waitForPendingWrites()
        let reopened = PaceAPIAuditLog(logFileURL: url)
        let entries = reopened.readAllEntries()
        XCTAssertEqual(entries.map(\.outcome), ["replaced", "cancelled", "completed"])
        XCTAssertTrue(entries.allSatisfy { $0.turnId == nil && $0.durationWasMeasured == true })
        XCTAssertTrue(entries.first?.detail?.contains("sttComplete=") == true)
        XCTAssertEqual(budget.recentTurns.count, 1)
        let snapshot = PaceUsageSnapshot(logData: reopened.retainedLogData(), now: Date())
        XCTAssertEqual(snapshot.findings.completed, 1)
        XCTAssertEqual(snapshot.findings.replaced, 1)
        XCTAssertEqual(snapshot.findings.cancelled, 1)
        XCTAssertEqual(snapshot.eventCount, 3)
        XCTAssertEqual(snapshot.rows.map(\.timedCount).reduce(0, +), 1)
        XCTAssertEqual(snapshot.rows.first { $0.target == "deeplink" }?.timedCount, 0)
        XCTAssertEqual(snapshot.failureCount, 0)
    }

    func testFindingsUseFixedLabelsAndSeparateMissingEvidence() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func event(_ subsystem: String, _ operation: String, _ outcome: String) throws -> Data {
            try JSONSerialization.data(withJSONObject: [
                "at": now.formatted(.iso8601), "subsystem": subsystem, "operation": operation,
                "outcome": outcome, "target": "private", "detail": "private",
            ])
        }
        let failure = try event("planner.private", "private", "transport_error")
        let snapshot = try PaceUsageSnapshot(
            logData: [
                failure, failure, Data("broken".utf8), event("private", "private", ""),
                event("dictation", "capture_summary", "no_samples"),
                event("dictation", "whisper_final_decode", "empty"), event("private", "private", "cancelled"),
            ], now: now)
        let findings = snapshot.findings
        XCTAssertEqual(findings.ranked.first?.key, "Planner · transport failure")
        XCTAssertEqual(findings.ranked.first?.value, 2)
        XCTAssertEqual(findings.counts.count, 3)
        XCTAssertFalse(findings.counts.keys.joined().contains("private"))
        XCTAssertEqual(findings.unlinkedFailures, 2)
        XCTAssertEqual(findings.unreadable, 1)
        XCTAssertEqual(findings.missingOutcome, 1)
        XCTAssertEqual(snapshot.failureCount, 2)
        let admin = PaceDebugSettingsTab(companionManager: CompanionManager(), navigate: { _ in })
        for width in [390, 620, 744, 1024] {
            try render(admin.diagnosticSummary(findings), width: width, name: "diagnostics")
        }
    }

    func testReliabilityAcrossSubsystems() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func event(_ subsystem: String, _ outcome: String, at timestamp: Date) throws -> Data {
            try JSONSerialization.data(withJSONObject: [
                "at": timestamp.formatted(.iso8601), "subsystem": subsystem, "operation": "fixture",
                "outcome": outcome, "turnId": "one",
            ])
        }
        let snapshot = try PaceUsageSnapshot(
            logData: [
                event("planner.local", "ok", at: now), event("planner.local", "error", at: now),
                event("mcp", "error", at: now), event("action", "ok", at: now),
                event("tts", "ok", at: now), event("tts", "error", at: now - 86401),
            ], now: now)
        XCTAssertEqual(snapshot.eventCount, 5)
        XCTAssertEqual(snapshot.turnCount, 1)
        XCTAssertEqual(snapshot.failureCount, 2)
        XCTAssertEqual(snapshot.rows.first { $0.subsystem == "planner.local" }?.failureCount, 1)
        let admin = PaceDebugSettingsTab(
            companionManager: CompanionManager(), navigate: { _ in }, initialSection: .health)
        try render(admin.health(snapshot), width: 620, name: "subsystems")
    }

    private func render<Content: View>(_ content: Content, width: Int, name: String) throws {
        let hosting = NSHostingView(
            rootView: VStack(alignment: .leading, spacing: 18) { content }
                .padding(20).frame(width: CGFloat(width)).background(DS.Colors.surface)
                .foregroundStyle(DS.Colors.textPrimary).font(DS.Typography.body).environment(\.colorScheme, .dark))
        hosting.setFrameSize(hosting.fittingSize)
        hosting.layoutSubtreeIfNeeded()
        XCTAssertEqual(hosting.bounds.width, CGFloat(width))
        XCTAssertGreaterThan(hosting.bounds.height, 100)
        if ProcessInfo.processInfo.environment["PACE_RENDER_SEAM_PREVIEWS"] == "1" {
            let bitmap = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(
                to: URL(filePath: "/tmp/pace-admin-\(name)-\(width).png"))
        }
    }
}
