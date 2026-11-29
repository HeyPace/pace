import Foundation

/// Stores only daily totals, using UTC days so the reporting window is stable across travel.
@MainActor
final class PaceCompletedTurnCounter {
    static let shared = PaceCompletedTurnCounter()
    nonisolated static let enabledKey = "completedTurnCounterEnabled"
    private static let dailyCountsKey = "completedTurnDailyCounts"
    private static let retentionDays = 30

    private let defaults: UserDefaults
    private var lastRecordedTurn: PaceTurnLease?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func record(_ turn: PaceTurnLease, now: Date = Date()) {
        guard defaults.bool(forKey: Self.enabledKey), lastRecordedTurn != turn else { return }
        let today = dayNumber(for: now)
        var counts = recentCounts(endingOn: today, days: Self.retentionDays)
        counts[String(today), default: 0] += 1
        defaults.set(counts, forKey: Self.dailyCountsKey)
        lastRecordedTurn = turn
    }

    func countInLastWeek(now: Date = Date()) -> Int {
        recentCounts(endingOn: dayNumber(for: now), days: 7).values.reduce(0, +)
    }

    private func recentCounts(endingOn today: Int, days: Int) -> [String: Int] {
        let counts = defaults.dictionary(forKey: Self.dailyCountsKey) as? [String: Int] ?? [:]
        return counts.filter { key, _ in
            guard let day = Int(key) else { return false }
            return (today - days + 1...today).contains(day)
        }
    }

    private func dayNumber(for date: Date) -> Int {
        Int(floor(date.timeIntervalSince1970 / 86_400))
    }
}
