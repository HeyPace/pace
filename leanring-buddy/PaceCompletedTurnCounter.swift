import Combine
import Foundation

/// Stores only daily totals, using UTC days so the reporting window is stable across travel.
@MainActor
final class PaceCompletedTurnCounter: ObservableObject {
    static let shared = PaceCompletedTurnCounter()
    private static let enabledKey = "completedTurnCounterEnabled"
    private static let dailyCountsKey = "completedTurnDailyCounts"
    private static let retentionDays = 30

    private let defaults: UserDefaults
    private var lastRecordedTurn: PaceTurnLease?
    @Published private(set) var isEnabled: Bool
    @Published private(set) var weeklyCount = 0

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        isEnabled = defaults.bool(forKey: Self.enabledKey)
        refresh()
    }

    func setEnabled(_ enabled: Bool) {
        defaults.set(enabled, forKey: Self.enabledKey)
        isEnabled = enabled
        refresh()
    }

    static func isScreenReply(
        intent: PaceIntent, usedScreenEvidence: Bool, hasActions: Bool, reply: String
    ) -> Bool {
        intent == .screenDescription && usedScreenEvidence && !hasActions
            && !reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func isConfirmedSingleAction(
        plan: PaceActionExecutionPlan, observations: [PaceActionExecutionObservation]
    ) -> Bool {
        plan.flattenedActions.count == 1 && observations.count == 1
            && observations.first?.confirmedAction == true
    }

    func record(_ turn: PaceTurnLease, now: Date = Date()) {
        guard isEnabled, lastRecordedTurn != turn else { return }
        let today = dayNumber(for: now)
        var counts = recentCounts(endingOn: today)
        counts[String(today), default: 0] += 1
        defaults.set(counts, forKey: Self.dailyCountsKey)
        lastRecordedTurn = turn
        weeklyCount = countInLastWeek(now: now)
    }

    func countInLastWeek(now: Date = Date()) -> Int {
        let today = dayNumber(for: now)
        let counts = storedCounts
        return (today - 6...today).reduce(0) { total, day in
            total + (counts[String(day)] ?? 0)
        }
    }

    func refresh(now: Date = Date()) {
        let kept = isEnabled ? recentCounts(endingOn: dayNumber(for: now)) : [:]
        if kept.isEmpty {
            defaults.removeObject(forKey: Self.dailyCountsKey)
        } else if kept != storedCounts {
            defaults.set(kept, forKey: Self.dailyCountsKey)
        }
        weeklyCount = countInLastWeek(now: now)
    }

    private var storedCounts: [String: Int] {
        defaults.dictionary(forKey: Self.dailyCountsKey) as? [String: Int] ?? [:]
    }

    private func recentCounts(endingOn today: Int) -> [String: Int] {
        storedCounts.filter { key, _ in
            guard let day = Int(key) else { return false }
            return day >= today - Self.retentionDays + 1
        }
    }

    private func dayNumber(for date: Date) -> Int {
        Int(floor(date.timeIntervalSince1970 / 86400))
    }
}
