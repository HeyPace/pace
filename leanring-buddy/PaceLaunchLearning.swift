import Combine
import Foundation

/// A pattern has a slot for a destination. No stored value supplies an action or a target.
@MainActor
final class PaceLaunchLearning: ObservableObject {
    static let shared = PaceLaunchLearning()
    private static let key = "pace.localLaunchPatterns.v1"

    struct Pattern: Codable {
        let phrase: String
        let plannerMilliseconds: Int
        var successes = 0
    }

    struct Evidence: Codable {
        var enabled = true
        var patterns: [Pattern] = []
        var hits = 0
        var withdrawals = 0
    }

    struct Match {
        let pattern: String
        let command: PaceFastActionParseResult

        func agrees(with plan: PaceActionExecutionPlan) -> Bool {
            let actions = plan.flattenedActions
            guard actions.count == 1 else { return false }
            switch (command.executionPlan.flattenedActions.first, actions.first) {
            case (.openApplication(let expected), .openApplication(let actual)):
                return expected.caseInsensitiveCompare(actual) == .orderedSame
            case (.openURL(let expected), .openURL(let actual)):
                return actual == expected || actual == expected + "/"
            default: return false
            }
        }

        func succeeded(_ observations: [PaceActionExecutionObservation]) -> Bool {
            guard observations.count == 1, let observation = observations.first, !observation.stopsActionPlan else {
                return false
            }
            switch command.executionPlan.flattenedActions.first {
            case .openApplication: return observation.toolName == "open_app" && observation.confirmedAction
            case .openURL: return observation.toolName == "open_url" && observation.didOpenURL
            default: return false
            }
        }
    }

    private let defaults: UserDefaults
    @Published private(set) var evidence: Evidence {
        didSet {
            if let data = try? JSONEncoder().encode(evidence) { defaults.set(data, forKey: Self.key) }
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        evidence =
            defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Evidence.self, from: $0) }
            ?? Evidence()
    }

    func setEnabled(_ enabled: Bool) { evidence.enabled = enabled }
    func reset() { evidence = Evidence(enabled: false) }

    func route(_ transcript: String) -> Match? {
        guard evidence.enabled, !evidence.patterns.isEmpty, let match = Self.candidate(transcript),
            evidence.patterns.contains(where: { $0.phrase == match.pattern })
        else { return nil }
        return match
    }

    func observe(
        _ transcript: String, plannerMilliseconds: Int, plan: PaceActionExecutionPlan,
        observations: [PaceActionExecutionObservation]
    ) {
        guard evidence.enabled, plannerMilliseconds >= 2000, let match = Self.candidate(transcript),
            match.agrees(with: plan), match.succeeded(observations),
            !evidence.patterns.contains(where: { $0.phrase == match.pattern })
        else { return }
        let learned = Pattern(phrase: match.pattern, plannerMilliseconds: plannerMilliseconds)
        evidence.patterns = Array((evidence.patterns + [learned]).suffix(32))
    }

    func record(_ match: Match, observations: [PaceActionExecutionObservation]) {
        guard evidence.enabled, let index = evidence.patterns.firstIndex(where: { $0.phrase == match.pattern }) else {
            return
        }
        var updated = evidence
        if match.succeeded(observations) {
            updated.hits += 1
            updated.patterns[index].successes += 1
        } else {
            updated.patterns.remove(at: index)
            updated.withdrawals += 1
        }
        evidence = updated
    }

    // Consume only whole, benign phrases. An extra word (including a negation,
    // profile, condition or second instruction) prevents an exact alias match.
    private static func candidate(_ transcript: String) -> Match? {
        guard transcript.utf8.count <= 160, PaceFastActionCommandParser.parse(transcript: transcript) == nil else {
            return nil
        }
        var remaining = transcript.lowercased().trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(in: CharacterSet(charactersIn: ".?!"))
        func consume(_ choices: [String]) -> String {
            guard let phrase = choices.first(where: { remaining.hasPrefix($0 + " ") }) else { return "" }
            remaining.removeFirst(phrase.count + 1)
            return phrase + " "
        }
        let request =
            consume(["hey pace", "pace"])
            + consume(["can you", "could you", "would you mind", "would you", "will you"])
        let modifiers = consume(["please", "kindly"]) + consume(["quickly", "just", "go ahead and"])
        let verb = consume([
            "open up", "open", "pull up", "bring up", "take me to", "go to", "visit", "launch", "start", "opening",
        ])
        guard !verb.isEmpty, request.hasSuffix("would you mind ") == (verb == "opening ") else { return nil }
        var suffix = ""
        for ending in ["please", "for me", "right now"] {
            for separator in [", ", " "] where remaining.hasSuffix(separator + ending) {
                remaining.removeLast(separator.count + ending.count)
                suffix = " " + ending + suffix
                break
            }
        }
        guard let command = PaceFastActionCommandParser.knownLaunch(remaining) else { return nil }
        let slot: String
        switch command.executionPlan.flattenedActions.first {
        case .openApplication:
            guard !["visit ", "go to ", "take me to "].contains(verb) else { return nil }
            slot = "[app]"
        case .openURL:
            guard !["launch ", "start "].contains(verb) else { return nil }
            slot = "[site]"
        default: return nil
        }
        return Match(pattern: request + modifiers + verb + slot + suffix, command: command)
    }
}
