import Speech
import SwiftUI

struct PaceChatQuickControls: View {
    @ObservedObject var companionManager: CompanionManager

    var body: some View {
        ViewThatFits(in: .horizontal) {
            controls(showWakeLabel: true, showModelName: true)
            controls(showWakeLabel: true, showModelName: false)
            controls(showWakeLabel: false, showModelName: false)
        }
        .font(DS.Typography.calloutStrong)
        .lineLimit(1)
    }

    private func controls(showWakeLabel: Bool, showModelName: Bool) -> some View {
        HStack(spacing: 5) {
            wakeWordToggle(showLabel: showWakeLabel)
            plannerMenu(showName: showModelName)
        }
        .fixedSize()
    }

    // The wake spotter always uses Apple Speech, even when dictation uses WhisperKit.
    static func needsWakeSpeechPermission(
        status: SFSpeechRecognizerAuthorizationStatus = SFSpeechRecognizer.authorizationStatus()
    ) -> Bool {
        status != .authorized
    }

    private func wakeWordToggle(showLabel: Bool) -> some View {
        let enabled = companionManager.isAlwaysListeningEnabled
        let enabledIcon = companionManager.isWakeWordRunning ? "waveform" : "pause.fill"
        return Toggle(
            isOn: Binding(
                get: { companionManager.isAlwaysListeningEnabled },
                set: { requested in
                    if requested && !companionManager.hasMicrophonePermission {
                        companionManager.requestMicrophoneAccess()
                    } else if requested && Self.needsWakeSpeechPermission() {
                        companionManager.requestSpeechRecognitionPermission()
                    } else {
                        companionManager.setAlwaysListeningEnabled(requested)
                    }
                }
            )
        ) {
            HStack(spacing: 5) {
                Image(systemName: enabled ? enabledIcon : "mic")
                if showLabel { Text("Hey Pace") }
            }
            .padding(.horizontal, 7)
            .frame(minWidth: 28, minHeight: 28)
            .contentShape(Rectangle())
        }
        .toggleStyle(.button)
        .buttonStyle(.plain)
        .foregroundStyle(enabled ? DS.Colors.textPrimary : DS.Colors.textSecondary)
        .background(enabled ? DS.Colors.accent.opacity(0.32) : .clear, in: Capsule())
        .paceControlHoverHighlight(cornerRadius: 14)
        .pointerCursor()
        .accessibilityLabel("Always listening for Hey Pace")
        .accessibilityIdentifier("pace.chat.wakeWord")
        .help(wakeWordHelp)
    }

    private var wakeWordHelp: String {
        if companionManager.isAlwaysListeningEnabled {
            return companionManager.isWakeWordRunning
                ? "Turn off always listening"
                : "Hey Pace is paused. Check on-device speech recognition, microphone access and Low Power Mode."
        }
        if !companionManager.hasMicrophonePermission { return "Allow microphone access, then turn on Hey Pace" }
        if Self.needsWakeSpeechPermission() { return "Allow speech recognition, then turn on Hey Pace" }
        return "Keep the microphone on to listen for “Hey Pace” on this Mac"
    }

    private func plannerMenu(showName: Bool) -> some View {
        Menu {
            Text("Default planner")
            Button {
                guard companionManager.activePlannerTierCLIDirectUpstream == .codex,
                    PaceGlimmerRuntime.setupIssue == nil
                else {
                    showPlanner()
                    return
                }
                companionManager.selectAutomaticGlimmer()
            } label: {
                Label(
                    "Auto · Glimmer + off-device Codex",
                    systemImage: companionManager.usesAutomaticGlimmer ? "checkmark" : "arrow.triangle.branch")
            }
            .help("Simple standalone questions stay local. Other planner requests can use Codex.")
            Button {
                companionManager.selectPlannerTierWithConsent(.museGlimmer)
                if PaceGlimmerRuntime.setupIssue != nil { showPlanner() }
            } label: {
                Label(
                    "Muse Glimmer 1.5 · Local",
                    systemImage: companionManager.activePlannerTier == .museGlimmer ? "checkmark" : "desktopcomputer")
            }
            if PacePlannerTierStore.isAppleIntelligenceAvailableOnThisDevice() {
                Button("Apple Intelligence · Local") {
                    companionManager.selectPlannerTierWithConsent(.appleFoundationModels)
                }
            }
            Button("Codex · Off device") {
                if companionManager.activePlannerTierCLIDirectUpstream == .codex {
                    companionManager.selectPlannerTierWithConsent(.cliDirect)
                } else {
                    showPlanner()
                }
            }
            Divider()
            Button("All models and settings…", action: showPlanner)
        } label: {
            HStack(spacing: 4) {
                if showName {
                    Text(plannerName)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                } else {
                    Image(systemName: "cpu")
                }
            }
            .padding(.horizontal, 5)
            .frame(minWidth: 28, minHeight: 28)
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .foregroundStyle(DS.Colors.textSecondary)
        .paceControlHoverHighlight(cornerRadius: DS.Radius.control)
        .pointerCursor()
        .accessibilityLabel("Choose planner, currently \(plannerName)")
        .accessibilityIdentifier("pace.chat.planner")
        .help("Choose how Pace thinks")
    }

    private var plannerName: String {
        if companionManager.usesAutomaticGlimmer { return "Auto" }
        switch companionManager.activePlannerTier {
        case .museGlimmer: return "Glimmer"
        case .appleFoundationModels: return "Apple"
        case .cliDirect: return companionManager.activePlannerTierCLIDirectUpstream.displayLabel
        case .directAPI: return "API"
        case .cliBridge: return "Bridge"
        case .local: return companionManager.defaultPlannerBoundary == .onDevice ? "Local" : "Hybrid"
        }
    }

    private func showPlanner() {
        PaceSettingsWindowManager.shared.show(companionManager: companionManager, destination: .planner)
    }
}
