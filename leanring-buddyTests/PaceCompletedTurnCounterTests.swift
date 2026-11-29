import Foundation
import Testing

@testable import Pace

@MainActor
struct PaceCompletedTurnCounterTests {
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
