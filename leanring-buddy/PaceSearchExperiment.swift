import Combine
import Foundation

/// The two orders always contain the same entries. Only ties within a match tier can change.
enum PaceSearchOrder {
    static func ranked(_ results: [PacePowerBrowserResult], query: String, candidate: Bool) -> [PacePowerBrowserResult]
    {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        return results.compactMap { result -> (result: PacePowerBrowserResult, rank: Int, score: Int)? in
            guard let rank = result.searchRank(for: query) else { return nil }
            var score = 0
            if candidate && rank > 0 {
                let words = result.name.components(separatedBy: CharacterSet.alphanumerics.inverted)
                for term in terms {
                    if words.contains(where: { $0.localizedCaseInsensitiveCompare(term) == .orderedSame }) {
                        score += 2
                    } else if result.name.range(of: term, options: [.caseInsensitive, .anchored]) != nil {
                        score += 1
                    }
                }
            }
            return (result, rank, score)
        }.sorted { first, second in
            if first.rank != second.rank { return first.rank < second.rank }
            if first.score != second.score { return first.score > second.score }
            let comparison = first.result.name.localizedStandardCompare(second.result.name)
            return comparison == .orderedSame ? first.result.id < second.result.id : comparison == .orderedAscending
        }.map(\.result)
    }
}

struct PaceSearchEvidence: Codable, Equatable {
    var enabled = false
    private(set) var promoted = false
    private(set) var wins = 0
    private(set) var losses = 0
    private(set) var ties = 0
    private(set) var lastWins: Int?
    private(set) var batches = 0
    var usesCandidate: Bool { enabled && promoted }

    mutating func record(baseline: Int, candidate: Int) {
        guard enabled else { return }
        if candidate == baseline {
            ties += 1
            return
        }
        if candidate < baseline { wins += 1 } else { losses += 1 }
        guard wins + losses == 10 else { return }
        if wins >= 9 { promoted = true }
        if wins <= 5 { promoted = false }
        lastWins = wins
        batches += 1
        wins = 0
        losses = 0
    }
}

@MainActor
final class PaceSearchExperiment: ObservableObject {
    static let shared = PaceSearchExperiment()
    private static let key = "pace.powerSearch.experiment.v1"
    private let defaults: UserDefaults
    @Published private(set) var evidence: PaceSearchEvidence {
        didSet {
            if let data = try? JSONEncoder().encode(evidence) { defaults.set(data, forKey: Self.key) }
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        evidence =
            defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(PaceSearchEvidence.self, from: $0) }
            ?? PaceSearchEvidence()
    }

    func setEnabled(_ enabled: Bool) { evidence.enabled = enabled }
    func reset() { evidence = PaceSearchEvidence() }

    func chose(_ id: String, query: String, results: [PacePowerBrowserResult]) {
        guard evidence.enabled, !query.isEmpty, results.count > 1,
            let baseline = PaceSearchOrder.ranked(results, query: query, candidate: false).firstIndex(where: {
                $0.id == id
            }),
            let candidate = PaceSearchOrder.ranked(results, query: query, candidate: true).firstIndex(where: {
                $0.id == id
            })
        else { return }
        evidence.record(baseline: baseline, candidate: candidate)
    }
}
