import AppKit
import SwiftUI
import XCTest

@testable import Pace

@MainActor
final class PaceAgentAdminTests: XCTestCase {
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
                    .pttPress: start, .sttComplete: start + 1, .intentClassified: start + 1.125,
                    .vlmStart: start + 1.125, .vlmComplete: start + 1.375, .plannerStart: start + 1.25,
                    .plannerFirstToken: start + 1.5, .plannerComplete: start + 2, .toolExecStart: start + 2,
                    .toolExecComplete: start + 2.25, .ttsFirstDispatch: start + 1.75, .ttsComplete: start + 3,
                ]))
    }

    func testMissingMeasurementsAreNotZeroAndOverlapIsPreserved() throws {
        let trace = try sample()
        XCTAssertEqual(trace.total, 3000)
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
        XCTAssertNil(incomplete.firstDispatch)
        XCTAssertNil(PaceAgentTrace(trigger: .pushToTalk, timestamps: [:]))
    }

    func testConsoleRendering() throws {
        let trace = try sample()
        let manager = CompanionManager()
        for section in [PaceDebugSettingsTab.Section.performance, .learn, .evals, .raw] {
            try render(
                PaceDebugSettingsTab(companionManager: manager, navigate: { _ in }, initialSection: section),
                width: 620, name: section.rawValue)
        }
        for width in [620, 700, 744] {
            try render(PaceTraceConsole(traces: [trace], selected: .constant(trace.id)), width: width, name: "trace")
            try render(PaceCancellationView(stop: .constant(350), ignore: .constant(false)), width: width, name: "race")
        }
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
