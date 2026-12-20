import Foundation

struct PaceAgentTrace: Identifiable {
    enum Stage: String, CaseIterable, Identifiable {
        case input = "Input"
        case intent = "Routing"
        case vision = "Vision"
        case planner = "Planner"
        case tools = "Tools"
        case speech = "Speech"
        var id: Self { self }
    }
    struct Span: Identifiable {
        let id: Stage
        let start: Int
        let end: Int
        var duration: Int { end - start }
    }
    let id: Date
    let trigger: String
    let total: Int
    let spans: [Span]
    let firstDraft: Int?
    let finalization: Int?
    let firstToken: Int?
    let firstDispatch: Int?

    init?(trigger: TurnBudget.TurnTrigger, timestamps: [TurnBudget.Stage: Date]) {
        guard let start = timestamps[.pttPress], let end = timestamps[.ttsComplete], end >= start else { return nil }
        id = start
        self.trigger = trigger.rawValue
        func offset(_ time: Date) -> Int { Int(time.timeIntervalSince(start) * 1000) }
        total = offset(end)
        func span(_ stage: Stage, _ from: TurnBudget.Stage, _ to: TurnBudget.Stage) -> Span? {
            guard let lower = timestamps[from], let upper = timestamps[to],
                lower >= start, upper >= lower, upper <= end
            else { return nil }
            return Span(id: stage, start: offset(lower), end: offset(upper))
        }
        spans = [
            span(.input, .pttPress, .sttComplete), span(.intent, .sttComplete, .intentClassified),
            span(.vision, .vlmStart, .vlmComplete), span(.planner, .plannerStart, .plannerComplete),
            span(.tools, .toolExecStart, .toolExecComplete), span(.speech, .ttsFirstDispatch, .ttsComplete),
        ].compactMap { $0 }
        firstDraft = span(.input, .pttPress, .firstDraft)?.duration
        finalization = span(.input, .audioCaptured, .sttComplete)?.duration
        firstToken = span(.planner, .plannerStart, .plannerFirstToken)?.duration
        firstDispatch = span(.speech, .sttComplete, .ttsFirstDispatch)?.duration
    }
}

struct PaceLabCheck: Identifiable {
    let id: String
    let passed: Bool
    let detail: String

    @MainActor
    static func run() -> [Self] {
        let parsed = PaceActionTagParser.parseActions(
            from: #"{"spokenText":"","intent":"action","payload":{"name":"App.launch","args":{"name":"Safari"}}}"#)
        let launch: Bool
        if case .openApplication("Safari") = parsed.actions.first {
            launch = parsed.actions.count == 1
        } else {
            launch = false
        }
        let approval = PaceActionApprovalRequest(approvalSummary: "Example action", requiresActionApproval: true)
        let denied = BuddyPlannerClientFactory.cliDirectDispatchDecision(
            hasAcceptedDirectSpawnConsent: false, canRunDirectSpawnTurn: true)
        var registry = PaceTurnLeaseRegistry()
        let previous = registry.beginTurn()
        let replacement = registry.beginTurn()
        return [
            .init(id: "Action decoding", passed: launch, detail: "Decode exactly one Safari launch from a v10 plan."),
            .init(
                id: "Observation only",
                passed: launch
                    && !PaceActionApprovalPolicy.permitsObservationOnly(parsed.executionPlan, configuredServers: [:]),
                detail: "Block an app launch during a read-only request."),
            .init(
                id: "Cloud consent", passed: denied != .spawnCLI, detail: "Reject direct CLI planning without consent."),
            .init(
                id: "Approval",
                passed: approval != nil
                    && !PaceActionApprovalPolicy.shouldExecuteActions(request: approval, decision: .cancel),
                detail: "A cancelled approval must prevent execution."),
            .init(
                id: "Turn ownership", passed: !registry.isCurrent(previous) && registry.isCurrent(replacement),
                detail: "Reject a late response from the previous turn."),
            .init(
                id: "Power catalog", passed: PacePowerCatalog.preinstalled.validationIssues().isEmpty,
                detail: "Validate built-in tools and their ownership."),
        ]
    }
}

/// Fixed virtual times make a cancellation race reproducible. No executor is attached.
struct PaceCancellationTrial {
    let stop: Int
    let ignored: Bool
    var effects: [String] {
        var registry = PaceTurnLeaseRegistry()
        let owner = registry.beginTurn()
        var result: [String] = []
        for (time, effect) in [(300, "Open Safari"), (380, "Lower volume")] {
            if stop <= time && registry.isCurrent(owner) { registry.invalidateCurrentTurn() }
            if ignored || registry.isCurrent(owner) { result.append(effect) }
        }
        return result
    }
    var passed: Bool { effects.count == (stop > 380 ? 2 : stop > 300 ? 1 : 0) }
}
