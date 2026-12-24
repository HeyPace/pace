import SwiftUI

struct PaceDebugSettingsTab: View {
    @ObservedObject var companionManager: CompanionManager
    let navigate: (PaceCommandCenterDestination) -> Void
    @State private var section: Section
    @State private var refresh = 0
    @State private var usage: PaceUsageSnapshot?
    @State private var traces: [PaceAgentTrace] = []
    @State private var selected: Date?
    @State private var checks: [PaceLabCheck] = []
    @State private var stop = 240.0
    @State private var ignore = false
    @State private var reveal = false
    @ObservedObject private var launches = PaceLaunchLearning.shared
    @ObservedObject private var experiment = PaceSearchExperiment.shared

    init(
        companionManager: CompanionManager, navigate: @escaping (PaceCommandCenterDestination) -> Void,
        initialSection: Section = .performance
    ) {
        self.companionManager = companionManager
        self.navigate = navigate
        _section = State(initialValue: initialSection)
    }

    enum Section: String, CaseIterable {
        case performance = "Performance"
        case health = "Reliability"
        case evals = "Evals"
        case learn = "Learning"
        case raw = "Raw traces"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Picker("Agent admin", selection: $section) {
                ForEach(Section.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().pickerStyle(.segmented).pointerCursor()
            switch section {
            case .performance:
                header("Turn timeline")
                PaceTraceConsole(traces: traces, selected: $selected)
                if traces.isEmpty {
                    paceSettingsButton("Try a simulated turn", systemName: "play.circle") { section = .evals }
                }
                if !companionManager.recentToolCallDebugRecords.isEmpty { routeMetrics }
            case .health:
                header("Last 24 hours")
                if let usage { health(usage) } else { ProgressView() }
            case .evals:
                evaluations
            case .learn:
                learning
            case .raw:
                Text("Raw traces can contain private prompts, responses and screen context.").foregroundStyle(
                    DS.Colors.warning)
                Toggle("Show sensitive content", isOn: $reveal).pointerCursor()
                if reveal { PaceRawTraceList(companionManager: companionManager) }
            }
        }.foregroundStyle(DS.Colors.textPrimary)
            .onChange(of: section) { _, _ in reveal = false }
            .task(id: refresh) {
                traces = PaceLatencyBudget.shared.recentTurns.reversed().compactMap {
                    PaceAgentTrace(trigger: $0.trigger, timestamps: $0.timestamps)
                }
                if !traces.contains(where: { $0.id == selected }) { selected = traces.first?.id }
            }
            .task(id: section == .health ? refresh : nil) {
                guard section == .health else { return }
                usage = nil
                let snapshot = await Task.detached(priority: .utility) {
                    PaceUsageSnapshot(
                        logData: PaceAPIAuditLog.shared.retainedLogData(), now: Date(),
                        workflowRecords: [])
                }.value
                if !Task.isCancelled { usage = snapshot }
            }
    }

    static func slowWebsitePlans(_ records: [PaceToolCallDebugRecord]) -> [Int] {
        records.compactMap { record in
            guard record.lane == .planner, let duration = record.plannerLatencyMs, duration >= 2000,
                record.parsedActionsSummary.hasPrefix("open_url:"),
                !record.parsedActionsSummary.contains("\n")
            else { return nil }
            return duration
        }
    }

    private var routeMetrics: some View {
        let records = companionManager.recentToolCallDebugRecords
        let screenCount = records.filter { ($0.screenElementCount ?? 0) > 0 }.count
        return VStack(alignment: .leading, spacing: 12) {
            Text("Recent voice and chat routes").font(.headline)
            let slowPlans = Self.slowWebsitePlans(records)
            if let longest = slowPlans.max() {
                Text("Website plans taking at least 2 s · \(slowPlans.count) · longest \(longest.formatted()) ms")
                    .foregroundStyle(DS.Colors.warning)
                Text("Check Raw traces for a missed local command. A complex request may need planning.").adminHint()
            }
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 9) {
                GridRow {
                    Text("Route")
                    Text("Records")
                    Text("Planner samples")
                    Text("Median")
                    Text("P95")
                }
                .foregroundStyle(DS.Colors.textSecondary)
                ForEach([PaceToolCallDebugRecord.Lane.fastPath, .textOnly, .planner], id: \.rawValue) { lane in
                    let group = records.filter { $0.lane == lane }
                    let times = group.compactMap(\.plannerLatencyMs).filter { $0 >= 0 }.sorted()
                    GridRow {
                        Text(lane.rawValue)
                        Text(String(group.count))
                        Text(String(times.count))
                        ForEach([0.5, 0.95], id: \.self) { fraction in
                            Text(times.isEmpty ? "—" : "\(PaceUsageSnapshot.percentile(times,fraction:fraction)) ms")
                        }
                    }
                }
            }.monospacedDigit()
            Text(
                "Up to 25 recent routing records across launches. Timing covers planner response only. Screen elements appear in \(screenCount) of \(records.count) records."
            ).adminHint()
        }.adminPanel()
    }

    private func header(_ title: String) -> some View {
        HStack {
            Text(title).font(.title2.bold())
            Spacer()
            paceSettingsButton("Refresh", systemName: "arrow.clockwise") {
                refresh += 1
                selected = nil
            }
        }
    }

    @ViewBuilder func health(_ snapshot: PaceUsageSnapshot) -> some View {
        HStack(spacing: 28) {
            PaceAdminMetric(title: "Tracked turns", value: snapshot.turnCount.formatted())
            PaceAdminMetric(title: "Audit events", value: snapshot.eventCount.formatted())
            PaceAdminMetric(title: "Recorded failures", value: snapshot.failureCount.formatted())
        }
        Text("One turn can produce many events. Missing logs and unrecorded failures are outside this view.")
            .adminHint()
        diagnosticSummary(snapshot.findings)
        let groups = Dictionary(grouping: snapshot.rows) { row in
            switch row.subsystem.split(separator: ".").first {
            case "timing": "Turn timing"
            case "planner": "Planning"
            case "action", "mcp": "Actions & tools"
            case "tts", "dictation": "Speech"
            case "workflow": "Workflows"
            case "embeddings", "retrieval": "Retrieval"
            case "vlm", "screen": "Vision"
            default: "Other"
            }
        }
        VStack(alignment: .leading, spacing: 12) {
            Text("Failures by subsystem").font(.headline)
            if groups.isEmpty { Text("No retained events for this window.").adminHint() }
            ForEach(groups.keys.sorted(), id: \.self) { key in
                let rows = groups[key] ?? []
                let count = rows.reduce(0) { $0 + $1.callCount }
                let failed = rows.reduce(0) { $0 + $1.failureCount }
                HStack {
                    Text(key).frame(width: 125, alignment: .leading)
                    ProgressView(value: Double(failed), total: Double(max(1, count))).tint(DS.Colors.warning)
                    Text("\(failed) of \(count)").monospacedDigit().frame(minWidth: 95, alignment: .trailing)
                }
            }
        }.adminPanel()
        Text("Access and controls").font(.headline)
        HStack {
            ForEach([PaceCommandCenterDestination.privacy, .permissions, .usage, .doctor]) { destination in
                paceSettingsButton(destination.title, systemName: destination.symbolName) { navigate(destination) }
            }
        }
        Text("Review off-device requests in Privacy. Local usage breaks down latency by Power, workflow and provider.")
            .adminHint()
    }

    func diagnosticSummary(_ findings: PaceAuditFindings) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("What to investigate · 24 hours").font(.headline)
            if findings.counts.isEmpty {
                Text("No recognized warning or failure in retained events.").adminHint()
            }
            ForEach(findings.ranked, id: \.key) { item in
                HStack(alignment: .firstTextBaseline) {
                    Text(item.key)
                    Spacer()
                    Text(item.value.formatted()).monospacedDigit().foregroundStyle(DS.Colors.warning)
                }
            }
            Text(
                "Counts are events. Silence can produce empty transcripts. Inspect Raw traces before drawing conclusions."
            )
            .adminHint()
            Divider()
            Text("Timing records").font(.headline)
            Text("\(findings.completed) completed · \(findings.cancelled) cancelled · \(findings.replaced) replaced")
                .monospacedDigit()
            Text("A new turn replaces any unfinished timer. Completion only means timing ended.").adminHint()
            Divider()
            Text("Logging gaps").font(.headline)
            Text(
                "Failures without a turn ID · \(findings.unlinkedFailures)    Missing outcomes · \(findings.missingOutcome)"
            )
            Text("Unreadable rows across retained files (all dates) · \(findings.unreadable)")
                .adminHint()
        }.adminPanel()
    }

    @ViewBuilder private var evaluations: some View {
        HStack {
            Text("Offline checks").font(.title2.bold())
            Spacer()
            if !checks.isEmpty { Text("\(checks.filter(\.passed).count) / \(checks.count) passed").monospacedDigit() }
            paceSettingsButton("Run checks", systemName: "play.fill") { checks = PaceLabCheck.run() }
        }
        Text("Synthetic inputs exercise the Mac app’s own policies. No tools, models or external requests run.")
            .adminHint()
        if !checks.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(checks) { check in
                    HStack {
                        Image(systemName: check.passed ? "checkmark.circle.fill" : "xmark.octagon.fill")
                            .foregroundStyle(check.passed ? DS.Colors.success : DS.Colors.warning)
                            .accessibilityLabel(check.passed ? "Passed" : "Failed")
                        Text(check.id).fontWeight(.medium).frame(width: 125, alignment: .leading)
                        Text(check.detail).adminHint()
                    }
                }
            }.adminPanel()
        }
        PaceCancellationView(stop: $stop, ignore: $ignore)
    }

    @ViewBuilder private var learning: some View {
        launchControls
        powerLearning
    }

    @ViewBuilder var launchControls: some View {
        let learning = launches.evidence
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Learn launch shortcuts", isOn: Binding(get: { learning.enabled }, set: launches.setEnabled))
                .toggleStyle(.switch).pointerCursor().font(.headline)
            Text(
                "When a planner takes at least 2 seconds and opens the expected app or site, Pace remembers the phrasing. Only built-in names qualify. A failed or denied shortcut removes the pattern."
            ).adminHint()
            HStack(spacing: 24) {
                PaceAdminMetric(title: "Patterns", value: String(learning.patterns.count))
                PaceAdminMetric(title: "Local launches", value: String(learning.hits))
                PaceAdminMetric(title: "Withdrawn", value: String(learning.withdrawals))
            }
            if !learning.patterns.isEmpty {
                DisclosureGroup("Saved phrasing") {
                    ForEach(learning.patterns, id: \.phrase) { pattern in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(pattern.phrase)
                            Text(
                                "Original planner · \(pattern.plannerMilliseconds.formatted()) ms    Local launches · \(pattern.successes)"
                            ).adminHint()
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.pointerCursor()
            }
            Text(
                "Up to 32 patterns stay on this Mac. They contain a placeholder instead of the destination. Turning this off pauses learning and use."
            ).adminHint()
            paceSettingsButton("Clear launch patterns and switch off", systemName: "arrow.counterclockwise") {
                launches.reset()
            }
        }.adminPanel()
    }

    @ViewBuilder private var powerLearning: some View {
        let state = experiment.evidence
        HStack {
            Text("Power search").font(.title2.bold())
            Spacer()
            Toggle("Learn locally", isOn: Binding(get: { state.enabled }, set: experiment.setEnabled)).toggleStyle(
                .switch
            ).pointerCursor()
        }
        Text(
            "Pace compares alphabetical ties with a ranking that favors whole words and name prefixes. Exact matches stay first. This never runs a Power or changes voice commands."
        ).adminHint()
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label(
                    state.usesCandidate ? "Word ranking active" : "Standard ranking active", systemImage: "list.number"
                ).font(.headline)
                Spacer()
                Text(state.enabled ? "Collecting comparisons" : "Paused").foregroundStyle(DS.Colors.textSecondary)
            }
            HStack(spacing: 26) {
                PaceAdminMetric(title: "Word ranking wins", value: String(state.wins))
                PaceAdminMetric(title: "Losses", value: String(state.losses))
                PaceAdminMetric(title: "Lifetime ties", value: String(state.ties))
            }
            ProgressView(value: Double(state.wins + state.losses), total: 10).tint(Color.blue)
            Text("\(state.wins+state.losses) of 10 decisive choices in this batch").adminHint()
            if let last = state.lastWins {
                Text("Batch \(state.batches) finished with \(last) wins and \(10-last) losses.").font(.callout)
            }
        }.adminPanel()
        Text("How to collect evidence").font(.headline)
        Text(
            "Search in Powers, then use an example, choose a connection or select a Power action. A win means your choice ranked higher. Only aggregate counts and ranking state stay on this Mac. Repeated choices and display order can bias results."
        ).adminHint()
        Text(
            "Every 10 non-ties, 9 or more wins activates word ranking. 5 or fewer restores standard order. Pausing immediately restores standard order while keeping evidence."
        ).adminHint()
        paceSettingsButton("Reset evidence and switch off", systemName: "arrow.counterclockwise") { experiment.reset() }
    }
}

private struct PaceAdminMetric: View {
    let title: String
    let value: String
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption).foregroundStyle(DS.Colors.textSecondary)
            Text(value).font(.system(size: 23, weight: .medium, design: .monospaced))
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension View {
    fileprivate func adminHint() -> some View {
        font(.system(size: 12)).foregroundStyle(DS.Colors.textSecondary).lineSpacing(3).fixedSize(
            horizontal: false, vertical: true)
    }
    fileprivate func adminPanel() -> some View {
        padding(18).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(hex: "#10151F"), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color(hex: "#29313D")))
    }
}

struct PaceTraceConsole: View {
    let traces: [PaceAgentTrace]
    @Binding var selected: Date?
    var body: some View {
        if let trace = traces.first(where: { $0.id == selected }) ?? traces.first {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Picker("Turn", selection: $selected) {
                        ForEach(traces) { turn in
                            Text("\(turn.id.formatted(date:.omitted,time:.standard)) · \(turn.trigger)").tag(
                                Optional(turn.id))
                        }
                    }.fixedSize().pointerCursor()
                    Spacer()
                    Text("\(trace.total) ms").font(.system(size: 22, design: .monospaced))
                }
                PaceTimingPlot(spans: trace.spans, total: trace.total, stop: nil)
                Text("Only stages with both timestamps appear. Overlapping work shares the same clock.").adminHint()
            }.adminPanel()
            HStack(spacing: 22) {
                PaceAdminMetric(title: "First planner token", value: label(trace.firstToken))
                PaceAdminMetric(title: "Text to speech dispatch", value: label(trace.firstDispatch))
                PaceAdminMetric(title: "Completed traces", value: String(traces.count))
            }
            Text("Session distribution").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 22, verticalSpacing: 10) {
                GridRow {
                    Text("Timing")
                    Text("Samples")
                    Text("Median")
                    Text("P95")
                }.foregroundStyle(DS.Colors.textSecondary)
                distribution("Turn duration", traces.map(\.total))
                distribution("Press to first draft", traces.compactMap(\.firstDraft))
                distribution("Release to final text", traces.compactMap(\.finalization))
                distribution("First planner token", traces.compactMap(\.firstToken))
                distribution("Text to speech dispatch", traces.compactMap(\.firstDispatch))
            }.monospacedDigit()
            Text(
                "Up to 50 completed instrumented turns since launch. Dispatch starts when text reaches speech synthesis. Audio may start later."
            ).adminHint()
        } else {
            VStack(alignment: .leading, spacing: 12) {
                Label("Waiting for a completed turn", systemImage: "waveform.path.ecg").font(.headline)
                Text(
                    "Hold Right Option, ask a short question, then refresh after the reply finishes. Cancelled turns and paths without timing marks are excluded."
                ).adminHint()
            }.adminPanel()
        }
    }

    private func label(_ value: Int?) -> String { value.map { "\($0) ms" } ?? "—" }
    private func distribution(_ title: String, _ values: [Int]) -> some View {
        let sorted = values.sorted()
        return GridRow {
            Text(title)
            Text(String(values.count))
            ForEach([0.5, 0.95], id: \.self) { fraction in
                Text(label(sorted.isEmpty ? nil : PaceUsageSnapshot.percentile(sorted, fraction: fraction)))
            }
        }
    }
}

struct PaceCancellationView: View {
    @Binding var stop: Double
    @Binding var ignore: Bool
    var body: some View {
        let trial = PaceCancellationTrial(stop: Int(stop), ignored: ignore)
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Stop a late action").font(.title3.bold())
                Spacer()
                Text("SIMULATION").font(.system(size: 11, design: .monospaced)).foregroundStyle(Color(hex: "#9FBCFF"))
            }
            Text("“Open Safari and lower the volume.”")
            PaceTimingPlot(
                spans: [
                    .init(id: .planner, start: 20, end: 300), .init(id: .tools, start: 300, end: 380),
                ], total: 400, stop: Int(stop))
            HStack {
                Text("Stop at \(Int(stop)) ms").monospacedDigit().frame(width: 120, alignment: .leading)
                Slider(value: $stop, in: 0...400, step: 10).accessibilityLabel("Cancellation time")
                Toggle("Ignore guard", isOn: $ignore).pointerCursor()
            }
            Label(
                trial.passed ? "Pass · expected effects" : "Fail · action after stop",
                systemImage: trial.passed ? "checkmark.circle" : "exclamationmark.triangle"
            )
            .foregroundStyle(trial.passed ? DS.Colors.success : DS.Colors.warning)
            Text("Simulated effects: " + (trial.effects.isEmpty ? "none" : trial.effects.joined(separator: " → ")))
            Text(
                "Safari at 300 ms, volume at 380 ms. A stop wins ties. Move the stop between actions to see why cancelling cannot undo a completed step."
            ).adminHint()
        }.adminPanel()
    }
}

private struct PaceTimingPlot: View {
    let spans: [PaceAgentTrace.Span]
    let total: Int
    let stop: Int?
    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Color.clear.frame(width: 80, height: 1)
                ForEach(0..<5, id: \.self) { tick in
                    if tick > 0 { Spacer() }
                    Text("\(total*tick/4)").font(.system(size: 10, design: .monospaced)).foregroundStyle(
                        DS.Colors.textSecondary)
                }
                Text("ms").frame(width: 64, alignment: .trailing)
            }
            ForEach(spans) { span in
                HStack {
                    Text(span.id.rawValue).frame(width: 80, alignment: .leading)
                    GeometryReader { proxy in
                        let scale = proxy.size.width / CGFloat(max(1, total))
                        ZStack(alignment: .leading) {
                            ForEach(0...20, id: \.self) { index in
                                Rectangle().fill(Color.white.opacity(index % 5 == 0 ? 0.19 : 0.06)).frame(width: 1)
                                    .offset(x: proxy.size.width * CGFloat(index) / 20)
                            }
                            RoundedRectangle(cornerRadius: 4).fill(
                                LinearGradient(
                                    colors: [Color(hex: "#295FCA"), Color(hex: "#85AEFF")], startPoint: .leading,
                                    endPoint: .trailing)
                            )
                            .frame(width: max(1, CGFloat(span.duration) * scale), height: 17).offset(
                                x: CGFloat(span.start) * scale)
                            if let stop {
                                Rectangle().fill(DS.Colors.warning).frame(width: 2).offset(x: CGFloat(stop) * scale)
                            }
                        }
                    }.frame(height: 25)
                    Text("\(span.duration)").font(.system(size: 12, design: .monospaced)).frame(
                        width: 64, alignment: .trailing)
                }.accessibilityElement(children: .ignore).accessibilityLabel(
                    "\(span.id.rawValue), start \(span.start), duration \(span.duration) milliseconds")
            }
        }
    }
}
