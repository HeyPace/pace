import Foundation
import Testing

@testable import Pace

@MainActor
struct PaceCompletedTurnCounterTests {
    @Test
    func requiresScreenEvidenceOrOneConfirmedAction() {
        #expect(
            PaceCompletedTurnCounter.isScreenReply(
                intent: .screenDescription, usedScreenEvidence: true, hasActions: false, reply: "A settings window."))
        #expect(
            !PaceCompletedTurnCounter.isScreenReply(
                intent: .screenDescription, usedScreenEvidence: false, hasActions: false, reply: "A settings window."))
        #expect(
            !PaceCompletedTurnCounter.isScreenReply(
                intent: .screenDescription, usedScreenEvidence: true, hasActions: false, reply: " "))

        let action = PaceParsedAction.openApplication("Calculator")
        let singleAction = PaceActionExecutionPlan.serial(actions: [action])
        let twoActions = PaceActionExecutionPlan.serial(actions: [action, action])
        let confirmed = PaceActionExecutionObservation(toolName: "open_app", summary: "Opened.", confirmedAction: true)
        let failed = PaceActionExecutionObservation(toolName: "open_app", summary: "Could not open.")
        #expect(PaceCompletedTurnCounter.isConfirmedSingleAction(plan: singleAction, observations: [confirmed]))
        #expect(!PaceCompletedTurnCounter.isConfirmedSingleAction(plan: singleAction, observations: [failed]))
        #expect(!PaceCompletedTurnCounter.isConfirmedSingleAction(plan: twoActions, observations: [confirmed]))
    }

    @Test
    func requiresOptInAndCountsEachTurnOnceWithinTheWindow() throws {
        let suite = "PaceCompletedTurnCounterTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let counter = PaceCompletedTurnCounter(defaults: defaults)
        var leases = PaceTurnLeaseRegistry()
        let now = Date(timeIntervalSince1970: 86400 * 20000)
        let first = leases.beginTurn()

        counter.record(first, now: now)
        #expect(counter.countInLastWeek(now: now) == 0)
        counter.setEnabled(true)
        counter.record(first, now: now)
        counter.record(first, now: now)
        counter.record(leases.beginTurn(), now: now.addingTimeInterval(-1))
        #expect(counter.countInLastWeek(now: now) == 2)
        #expect(counter.countInLastWeek(now: now.addingTimeInterval(86400 * 6)) == 1)
        #expect(counter.countInLastWeek(now: now.addingTimeInterval(86400 * 7)) == 0)

        counter.setEnabled(false)
        counter.record(leases.beginTurn(), now: now)
        #expect(counter.countInLastWeek(now: now) == 0)
    }
}
