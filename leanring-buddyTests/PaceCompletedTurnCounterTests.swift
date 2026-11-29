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
        let now = Date(timeIntervalSince1970: 86_400 * 20_000)
        let first = leases.beginTurn()

        counter.record(first, now: now)
        #expect(counter.countInLastWeek(now: now) == 0)
        defaults.set(true, forKey: PaceCompletedTurnCounter.enabledKey)
        counter.record(first, now: now)
        counter.record(first, now: now)
        counter.record(leases.beginTurn(), now: now.addingTimeInterval(-1))
        #expect(counter.countInLastWeek(now: now) == 2)
        #expect(counter.countInLastWeek(now: now.addingTimeInterval(86_400 * 6)) == 1)
        #expect(counter.countInLastWeek(now: now.addingTimeInterval(86_400 * 7)) == 0)

        defaults.set(false, forKey: PaceCompletedTurnCounter.enabledKey)
        counter.record(leases.beginTurn(), now: now)
        #expect(counter.countInLastWeek(now: now) == 2)
    }
}
