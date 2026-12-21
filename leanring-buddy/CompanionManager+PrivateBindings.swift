//
//  CompanionManager+PrivateBindings.swift
//  leanring-buddy
//
//  Extracted from CompanionManager.swift (god-class decomposition):
//  permission polling, LM Studio reachability, barge-in VAD, wake-word, and shortcut bindings.
//

import AppKit
import Combine
import Foundation

@MainActor
extension CompanionManager {

    // MARK: - Private bindings

    func startPermissionPolling() {
        accessibilityCheckTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshAllPermissions()
            }
        }
    }

    /// Polls the configured LM Studio HTTP root every 5 seconds so the
    /// panel can show a live "is the backend up?" indicator. 5s is fast
    /// enough that flipping LM Studio on/off feels responsive while
    /// staying well under one request per second of background traffic.
    func startLMStudioReachabilityPolling() {
        // Fire once immediately so the panel doesn't sit on a stale
        // "not reachable" before the first 5-second tick.
        Task { [weak self] in await self?.refreshLMStudioReachability() }

        lmStudioReachabilityCheckTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            Task { [weak self] in await self?.refreshLMStudioReachability() }
        }
    }

    /// Sends a HEAD-equivalent GET to LM Studio's /v1/models endpoint
    /// with a 2s timeout. Any 2xx response = reachable. Read the planner
    /// base URL from Info.plist so the check tracks whichever endpoint
    /// the runtime actually uses.
    func refreshLMStudioReachability() async {
        let baseURLString = AppBundleConfiguration.stringValue(forKey: "LocalPlannerBaseURL")
            ?? "http://127.0.0.1:1234/v1"
        let localPlannerBaseURL = PaceLocalEndpointGuard.resolvedLocalOpenAICompatibleBaseURL(
            configuredURLString: baseURLString,
            settingName: "LocalPlannerBaseURL"
        )
        let modelsURL = localPlannerBaseURL.appendingPathComponent("models")

        var request = URLRequest(url: modelsURL)
        request.httpMethod = "GET"
        request.timeoutInterval = 2

        let reachable: Bool
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            reachable = (response as? HTTPURLResponse)
                .map { (200...299).contains($0.statusCode) } ?? false
        } catch {
            reachable = false
        }

        await MainActor.run {
            if self.isLMStudioReachable != reachable {
                print("🧠 LM Studio reachability: \(reachable ? "up" : "down")")
            }
            self.isLMStudioReachable = reachable
        }
    }

    func bindAudioPowerLevel() {
        audioPowerCancellable = buddyDictationManager.$currentAudioPowerLevel
            .receive(on: DispatchQueue.main)
            .sink { [weak self] powerLevel in
                self?.currentAudioPowerLevel = powerLevel
            }
    }

    /// Wires the two-condition gate that controls the barge-in
    /// subscription. Either `voiceState` flipping or
    /// `isAlwaysListeningEnabled` flipping reruns the decision; the
    /// VAD audio-level subscription is attached only when BOTH are
    /// satisfied (state is `.responding` AND wake-word/always-listening
    /// is enabled). On any other state combination the subscription
    /// is torn down immediately and the VAD's accumulated speech window
    /// is reset, so background noise during `.idle` cannot accidentally
    /// fire a stale interrupt the next time the gate opens.
    func bindBargeInGateObservation() {
        bargeInGatePropertyCancellable = $voiceState
            .combineLatest($isAlwaysListeningEnabled)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state, isEnabled in
                guard let self else { return }
                let shouldAttach = state == .responding && isEnabled
                if shouldAttach {
                    self.attachBargeInAudioLevelSubscriptionIfNeeded()
                } else {
                    self.detachBargeInAudioLevelSubscription()
                }
            }
    }

    /// Attaches the VAD audio-level subscription. Idempotent — if a
    /// subscription is already live, we leave it alone (cancelling and
    /// re-attaching would drop in-flight RMS samples and reset the
    /// sustained-speech window). The publisher emits on the audio
    /// thread; we hop to MainActor inside the sink because the VAD
    /// observation, the TTS drain, the PTT manager call, and the
    /// retrieval journal write are all main-actor work.
    func attachBargeInAudioLevelSubscriptionIfNeeded() {
        guard bargeInAudioLevelCancellable == nil else { return }
        bargeInVAD.reset()
        // Notify the VAD that TTS playback is active so the echo
        // rejection window and raised threshold take effect.
        bargeInVAD.setTTSPlaybackActive(true)
        bargeInAudioLevelCancellable = buddyDictationManager.audioLevelPublisher
            .merge(with: wakeWordSpotter.audioLevelPublisher)
            .sink { [weak self] normalizedLevel in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.observeBargeInAudioLevel(normalizedLevel)
                }
            }
    }

    func detachBargeInAudioLevelSubscription() {
        bargeInAudioLevelCancellable?.cancel()
        bargeInAudioLevelCancellable = nil
        bargeInVAD.setTTSPlaybackActive(false)
        bargeInVAD.reset()
    }

    /// Forwards a single RMS sample to the VAD. Fires the barge-in
    /// callback chain when the VAD reports sustained speech. The
    /// double-gate check inside the sink guards against an in-flight
    /// sample arriving on the main-actor hop just after voiceState
    /// flipped out of `.responding` — we re-check the conditions here
    /// because the publisher sample raced the state change.
    func observeBargeInAudioLevel(_ normalizedLevel: Float) {
        guard voiceState == .responding, isAlwaysListeningEnabled else { return }
        let didDetectSustainedSpeech = bargeInVAD.observe(
            normalizedLevel: normalizedLevel,
            at: Date()
        )
        guard didDetectSustainedSpeech else { return }
        // Reset immediately so a continued speech burst doesn't fire
        // the chain twice for the same interrupt.
        bargeInVAD.reset()
        handleBargeInDetected()
    }

    /// Cancels the interrupted reply and starts a bounded hands-free turn
    /// through the same capture pipeline as wake-word input.
    func handleBargeInDetected() {
        guard voiceState == .responding, isAlwaysListeningEnabled, isTranscriptionModelReady,
            !buddyDictationManager.isDictationInProgress,
            !globalPushToTalkShortcutMonitor.isShortcutCurrentlyPressed
        else { return }
        cancelActiveTurnTasks()
        streamingSentenceTTSPipeline.drainQueueAndStopForBargeIn()
        buddyDictationManager.openListeningWindow(
            durationInSeconds: 45,
            trigger: .bargeIn
        )
        currentDictationTrigger = .bargeIn
        globalPushToTalkShortcutMonitor.simulateShortcutPressed()

    }

    /// Wave 2b — wires the wake-word spotter lifecycle to the
    /// `isAlwaysListeningEnabled` toggle and forwards detections into
    /// `handleWakeWordDetected(_:)`. Also bridges PTT engagement so
    /// the spotter releases the mic while the user is push-to-talking
    /// and resumes the instant PTT releases. Idempotent: invoking
    /// `start()` again is a no-op on the spotter side.
    func bindWakeWordSpotterObservation() {
        if let spotter = wakeWordSpotter as? PaceAppleSpeechWakeWordSpotter {
            spotter.$isRecognitionLive.removeDuplicates().assign(to: &$isWakeWordRunning)
        }
        wakeWordToggleCancellable = $isAlwaysListeningEnabled
            .receive(on: DispatchQueue.main)
            .sink { [weak self] isEnabled in
                guard let self else { return }
                if isEnabled {
                    self.wakeWordSpotter.start()
                    if self.companionControlCenter.activeSources.contains(.ambientVoice) {
                        self.wakeWordSpotter.pauseForExternalAudioConsumer()
                    }
                } else {
                    self.wakeWordSpotter.stop()
                }
            }

        wakeWordDetectionCancellable = wakeWordSpotter.wakeWordDetectedPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] detection in
                self?.handleWakeWordDetected(detection)
            }

        // PTT-engagement bridge: pause the spotter when PTT starts
        // recording, resume when it stops. The PTT manager publishes
        // `isRecordingFromKeyboardShortcut` and
        // `isPreparingToRecord` — both become "we own the mic" from
        // the spotter's perspective. Microphone-button recording uses
        // the same path through `isRecordingFromMicrophoneButton`,
        // tracked separately so a panel mic-tap also pauses the
        // spotter cleanly.
        wakeWordPTTBridgeCancellable = buddyDictationManager.$isRecordingFromKeyboardShortcut
            .combineLatest(
                buddyDictationManager.$isPreparingToRecord,
                buddyDictationManager.$isRecordingFromMicrophoneButton
            )
            .receive(on: DispatchQueue.main)
            .sink { [weak self] isRecordingFromShortcut, isPreparing, isRecordingFromButton in
                guard let self else { return }
                let isPTTOwningMic = isRecordingFromShortcut || isPreparing || isRecordingFromButton
                if isPTTOwningMic {
                    self.wakeWordSpotter.pauseForExternalAudioConsumer()
                } else if self.companionControlCenter.activeSources.contains(.ambientVoice) == false {
                    self.wakeWordSpotter.resumeIfPausedForExternalAudioConsumer()
                }
            }
    }

    /// Wave 2b — handles a wake-word detection event from the spotter.
    /// Wake-word opens a bounded post-wake listening window; it does NOT
    /// route the matched phrase into the planner. A synthetic PTT press
    /// starts the normal pipeline (transcribe → intent → planner) for
    /// whatever the user says next, then releases on a speech pause or at the maximum listening duration. We
    /// drop the detection when a turn is already in flight so the
    /// wake-word can't displace an active PTT session or interrupt
    /// the in-flight response (barge-in handles the responding case
    /// separately).
    @discardableResult
    func handleWakeWordDetected(_ detection: PaceWakeWordDetection) -> Bool {
        guard voiceState == .idle else {
            print("🎙️ Wake-word detected but a turn is in flight (\(voiceState)); ignoring")
            return false
        }
        guard globalPushToTalkShortcutMonitor.isShortcutCurrentlyPressed == false else {
            print("🎙️ Wake-word detected while another voice trigger owns the shortcut; ignoring")
            return false
        }
        print("🎙️ Wake-word detected: \(detection.phraseMatched) (confidence \(detection.confidence))")
        let listeningWindowDurationSeconds = 45.0
        buddyDictationManager.openListeningWindow(
            durationInSeconds: listeningWindowDurationSeconds,
            trigger: .wakeWord
        )
        currentDictationTrigger = .wakeWord
        globalPushToTalkShortcutMonitor.simulateShortcutPressed()
        wakeWordListeningWindowReleaseTask?.cancel()
        wakeWordListeningWindowReleaseTask = Task { @MainActor [weak self] in
            try? await Task.sleep(
                nanoseconds: UInt64(listeningWindowDurationSeconds * 1_000_000_000)
            )
            guard Task.isCancelled == false, let self else { return }
            guard currentDictationTrigger == .wakeWord,
                  globalPushToTalkShortcutMonitor.isShortcutCurrentlyPressed else { return }
            globalPushToTalkShortcutMonitor.simulateShortcutReleased()
        }
        // Lightweight audit trail. paceHistory is the existing
        // retrieval source — no new index, no new tracking.
        localRetriever.recordPaceHistory(
            userTranscript: "(system) wake-word triggered",
            assistantResponse: "[wake-word triggered] \(detection.phraseMatched)"
        )
        refreshLocalRetrievalPublishedState()
        return true
    }

    /// Companion mode reaches this entry point only after Core ML has accepted
    /// the bundled wake classifier. The gate has already released its
    /// audio tap, so the normal on-device PTT transcription path can safely own
    /// the microphone for the bounded post-wake window.
    func handleCompanionWakeGateAccepted(_ detection: PaceLocalWakeDetection) async -> Bool {
        let didStartConversation = handleWakeWordDetected(PaceWakeWordDetection(
            phraseMatched: "hey pace",
            confidence: detection.confidence,
            detectedAt: detection.detectedAt
        ))
        if didStartConversation, let releaseTask = wakeWordListeningWindowReleaseTask {
            await releaseTask.value
        }
        return await waitForVoiceIdleBeforeResumingCompanionWakeGate()
    }

    /// Immediate teardown used when companion mode pauses, stops, or sleeps
    /// during a wake-opened conversation.
    func cancelCompanionWakeConversation() {
        wakeWordListeningWindowReleaseTask?.cancel()
        wakeWordListeningWindowReleaseTask = nil
        guard currentDictationTrigger == .wakeWord,
              globalPushToTalkShortcutMonitor.isShortcutCurrentlyPressed else { return }
        globalPushToTalkShortcutMonitor.simulateShortcutReleased()
    }

    private func waitForVoiceIdleBeforeResumingCompanionWakeGate(
        timeout: TimeInterval = 45
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        var idleSince: Date?
        while Date() < deadline {
            guard Task.isCancelled == false else { return false }
            let isFullyIdle = voiceState == .idle
                && currentResponseTask == nil
                && buddyDictationManager.isRecordingFromKeyboardShortcut == false
                && buddyDictationManager.isRecordingFromMicrophoneButton == false
                && buddyDictationManager.isPreparingToRecord == false
                && buddyDictationManager.isFinalizingTranscript == false
            if isFullyIdle {
                let now = Date()
                if let idleSince, now.timeIntervalSince(idleSince) >= 0.75 {
                    return true
                }
                if idleSince == nil { idleSince = now }
            } else {
                idleSince = nil
            }
            do {
                try await Task.sleep(nanoseconds: 100_000_000)
            } catch {
                return false
            }
        }
        return false
    }

    func handleAudioCaptured(_ captured: PaceCapturedAudio) {
        guard captured.frameCount > 0 else { return }
        transcriptArrivedSinceRelease = false
        streamingSentenceTTSPipeline.markIntentCommitted()
        PaceAnalytics.trackPushToTalkReleased()
        if !chatSession.isChatTTSMuted && !streamingSentenceTTSPipeline.isMutedForCurrentTurn {
            playCaptureAcknowledgementCue()
        }
        guard voiceState != .responding else { return }
        PaceLatencyBudget.shared.mark(.audioCaptured)
        currentTurnHUDState = .understanding("Audio captured")
        let recognizedText = liveSpeechDraft.isEmpty ? captured.recognizedText : liveSpeechDraft
        if !recognizedText.isEmpty {
            liveSpeechDraft = recognizedText
        }
        responseOverlayManager.updateStreamingText("Audio captured")
    }

    func finishCaptureTranscriptFeedback() {
        transcriptArrivedSinceRelease = true
        transcriptSafetyTask?.cancel()
        transcriptSafetyTask = nil
        lastPartialTranscriptFromActiveDictation = nil
    }

    func handleCaptureWithoutSpeech(_ message: String) {
        finishCaptureTranscriptFeedback()
        guard voiceState != .responding else { return }
        guard currentTurnHUDState.status != .failed else { return }
        liveSpeechDraft = ""
        currentTurnHUDState = .failed(message)
        revealRequestFeedback()
        PaceAPIAuditLog.shared.record(
            subsystem: "dictation", operation: "capture_failed",
            target: buddyDictationManager.transcriptionProvider.displayName, durationMilliseconds: 0, outcome: "failed")
        responseOverlayManager.setListeningForAudio(false)
        responseOverlayManager.updateStreamingText(message)
        responseOverlayManager.finishStreaming()
        voiceState = .idle
    }

    func bindVoiceStateObservation() {
        buddyDictationManager.onCaptureFailure = { [weak self] message in self?.handleCaptureWithoutSpeech(message) }
        buddyDictationManager.onDisplayDraft = { [weak self] text in
            guard let self, self.voiceState != .responding, !text.isEmpty, self.liveSpeechDraft != text else { return }
            PaceLatencyBudget.shared.mark(.firstDraft)
            self.liveSpeechDraft = text
        }
        buddyDictationManager.onAudioCaptured = { [weak self] captured in self?.handleAudioCaptured(captured) }
        buddyDictationManager.onTranscriptFinalized = { [weak self] in self?.finishCaptureTranscriptFeedback() }
        buddyDictationManager.onNoSpeechRecognized = { [weak self] in
            self?.handleCaptureWithoutSpeech("No speech recognized. Try again.")
        }
        var hasObservedDictationInProgress = false
        voiceStateCancellable = buddyDictationManager.$isRecordingFromKeyboardShortcut
            .combineLatest(
                buddyDictationManager.$isFinalizingTranscript,
                buddyDictationManager.$isPreparingToRecord,
                buddyDictationManager.$isRecordingFromMicrophoneButton
            )
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _, _, _, _ in
                guard let self else { return }
                // Read the current capture state, not an older queued publication.
                let isRecordingFromShortcut = self.buddyDictationManager.isRecordingFromKeyboardShortcut
                let isRecordingFromButton = self.buddyDictationManager.isRecordingFromMicrophoneButton
                let isFinalizing = self.buddyDictationManager.isFinalizingTranscript
                let isPreparing = self.buddyDictationManager.isPreparingToRecord
                let observedDictationInProgress =
                    isRecordingFromShortcut || isRecordingFromButton || isFinalizing || isPreparing
                if observedDictationInProgress {
                    hasObservedDictationInProgress = true
                } else if hasObservedDictationInProgress, !self.buddyDictationManager.isDictationInProgress {
                    hasObservedDictationInProgress = false
                    if self.globalPushToTalkShortcutMonitor.isSimulatedPressActive {
                        self.globalPushToTalkShortcutMonitor.discardSimulatedPress()
                        self.responseOverlayManager.setListeningForAudio(false)
                        self.currentDictationTrigger = .keyboard
                    }
                }
                if !observedDictationInProgress { self.waitForPreviousVoiceTurnIfNeeded() }
                // Don't override .responding — the AI response pipeline
                // manages that state directly until streaming finishes.
                guard self.voiceState != .responding else { return }

                if isFinalizing {
                    self.voiceState = .processing
                } else if isPreparing {
                    self.voiceState = .processing
                } else if isRecordingFromShortcut || isRecordingFromButton {
                    self.voiceState = .listening
                    self.currentTurnHUDState = .listening
                    if !self.hasAnnouncedCurrentCaptureReady {
                        self.hasAnnouncedCurrentCaptureReady = true
                        self.responseOverlayManager.setListeningForAudio(true)
                        self.responseOverlayManager.updateStreamingText(
                            self.liveSpeechDraft.isEmpty ? "Listening…" : self.liveSpeechDraft)
                        if !self.chatSession.isChatTTSMuted && !self.streamingSentenceTTSPipeline.isMutedForCurrentTurn
                        {
                            self.playListeningReadyCue()
                        }
                    }
                } else {
                    self.voiceState = .idle
                    // If the user pressed and released the hotkey without
                    // saying anything, no response task runs — schedule the
                    // transient hide here so the overlay doesn't get stuck.
                    // Only do this when no response is in flight, otherwise
                    // the brief idle gap between recording and processing
                    // would prematurely hide the overlay.
                    if self.currentResponseTask == nil {
                        self.scheduleTransientHideIfNeeded()
                    }
                }
            }
    }

    func bindShortcutTransitions() {
        globalPushToTalkShortcutMonitor.onStopRequested = { [weak self] in
            guard let self, voiceState != .idle || activeConversationUserEvent != nil || queuedChatTurnCount > 0
            else { return }
            let lease = turnLeaseRegistry.currentLease
            Task { @MainActor [weak self] in
                guard let self, turnLeaseRegistry.isCurrent(lease) else { return }
                queuedChatTurnDrainTask?.cancel()
                queuedChatTurnDrainTask = nil
                clearQueuedChatTurns()
                cancelCurrentTurnFromPanel()
            }
        }
        shortcutTransitionCancellable = globalPushToTalkShortcutMonitor
            .shortcutTransitionPublisher
            .map { [weak self] transition in
                (transition, self?.globalPushToTalkShortcutMonitor.pressStartedAt ?? Date())
            }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] event in
                self?.handleShortcutTransition(event.0, pressedAt: event.1)
            }

        // Notch chat shortcut (default `cmd+shift+P`). The publisher
        // fires once per accepted keystroke; we flip the focus flag
        // and post the existing show-panel notification so the panel
        // surfaces without the manager needing a direct reference to
        // `MenuBarPanelManager`.
        chatShortcutCancellable = globalChatShortcutMonitor
            .chatShortcutPressed
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.handleNotchChatShortcutPressed()
            }
    }

    /// Brings the panel to front and asks the chat input to focus.
    /// Routed through both a notification (panel manager listens) and
    /// the `@Published` flag (CompanionPanelView listens) so neither
    /// side has to know about the other.
    func handleNotchChatShortcutPressed() {
        // If a turn is already in flight, opening the chat input is
        // confusing — it can't submit anyway. Drop the shortcut.
        guard voiceState == .idle else {
            print("⌨️ Notch chat shortcut ignored — turn in flight (\(voiceState))")
            return
        }
        NotificationCenter.default.post(name: .paceShowPanel, object: nil)
        isNotchChatInputFocused = true
    }

    /// Called by the panel's TextField after a successful submit so
    /// the input collapses back into the existing turn HUD.
    func dismissNotchChatInputAfterSubmit() {
        isNotchChatInputFocused = false
    }

    func resetCaptureTranscriptFeedback() {
        transcriptSafetyTask?.cancel()
        transcriptSafetyTask = nil
        lastPartialTranscriptFromActiveDictation = nil
        liveSpeechDraft = ""
    }

    func scheduleTranscriptSafetyFallback() {
        // Safety net: if no transcript materialises within 12s (silent
        // audio, WhisperKit hang, mic permission revoked), clean up so
        // the overlay doesn't sit on "listening…" indefinitely and the
        // state machine returns to idle. The flag is flipped to true
        // when the final transcript is submitted.
        guard !transcriptArrivedSinceRelease else { return }
        transcriptSafetyTask?.cancel()
        transcriptSafetyTask = Task { [weak self] in
            // WhisperKit's first finalize after launch
            // takes 5-10s on its own, and the previous timeout dropped
            // the user's words too aggressively. The fallback below
            // also rescues turns that have a partial but no final.
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self else { return }
                guard !self.transcriptArrivedSinceRelease else { return }
                // If WhisperKit gave us a partial but never finalized,
                // use the partial as the transcript — better than
                // dropping the whole turn as "no audio detected".
                if let rescuedPartial = self.lastPartialTranscriptFromActiveDictation,
                    !rescuedPartial.isEmpty
                {
                    print("🗣️ Final transcript timed out — rescuing partial: \(rescuedPartial)")
                    self.transcriptArrivedSinceRelease = true
                    self.lastTranscript = rescuedPartial
                    self.lastPartialTranscriptFromActiveDictation = nil
                    _ = PaceAPIAuditLog.shared.beginTurn()
                    PaceAnalytics.trackUserMessageSent(transcript: rescuedPartial)
                    self.currentTurnHUDState = .understanding("classifying intent")
                    self.responseOverlayManager.updateStreamingText("Heard you")
                    self.sendTranscriptToPlannerWithScreenshot(
                        transcript: rescuedPartial, allowsPermissionPrompt: true,
                        voiceThreadRootID: self.captureThreadRootID)
                    return
                }
                print("⚠️ Transcript didn't arrive within 12s — resetting state")
                PaceAPIAuditLog.shared.record(
                    subsystem: "dictation",
                    operation: "finalize_timeout",
                    target: self.buddyDictationManager.transcriptionProvider.displayName,
                    durationMilliseconds: 12000,
                    outcome: "no_transcript",
                    detail: "no partial captured"
                )
                self.responseOverlayManager.updateStreamingText("No speech recognized. Try again.")
                self.responseOverlayManager.finishStreaming()
                self.voiceState = .idle
                self.currentTurnHUDState = .failed("No speech recognized. Try again.")
                if self.isWalkingAvatarEnabled {
                    self.avatarOverlayManager?.show()
                }
                self.currentDictationTrigger = .keyboard
            }
        }
    }

    func deferKeyboardPress(threadRootID: String?, pressedAt: Date = Date(), maximumWait: Duration = .seconds(8)) {
        clearDeferredKeyboardPress()
        let press = DeferredKeyboardPress(
            pressedAt: pressedAt, threadRootID: threadRootID, deadline: .now + maximumWait)
        deferredKeyboardPress = press
        keyboardCaptureHint = .waiting
        deferredPressDeadlineTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(until: press.deadline, clock: .continuous) } catch { return }
            self?.expireDeferredKeyboardPress(press)
        }
        waitForPreviousVoiceTurnIfNeeded()
    }

    private func expireDeferredKeyboardPress(_ press: DeferredKeyboardPress) {
        guard deferredKeyboardPress?.identifier == press.identifier else { return }
        clearDeferredKeyboardPress()
        keyboardCaptureHint = .expired
        PaceAPIAuditLog.shared.record(
            subsystem: "dictation", operation: "deferred_press", target: "keyboard",
            durationMilliseconds: 0, outcome: "expired")
    }

    func clearDeferredKeyboardPress() {
        deferredKeyboardPress = nil
        deferredPressReadinessTask?.cancel()
        deferredPressReadinessTask = nil
        deferredPressDeadlineTask?.cancel()
        deferredPressDeadlineTask = nil
        keyboardCaptureHint = nil
    }

    func waitForPreviousVoiceTurnIfNeeded() {
        guard !buddyDictationManager.isDictationInProgress, let press = deferredKeyboardPress,
            deferredPressReadinessTask == nil
        else { return }
        deferredPressReadinessTask = Task { @MainActor [weak self] in
            // Routing may install a response task. Await both, including a speculative
            // action that has no conversation event or an error that leaves one accepted.
            let dispatchTask = self?.currentTurnDispatchTask
            await dispatchTask?.value
            guard !Task.isCancelled else { return }
            var responseTask = self?.currentResponseTask
            while let previousResponse = responseTask {
                await previousResponse.value
                guard !Task.isCancelled else { return }
                responseTask = self?.currentResponseTask
                if responseTask == previousResponse { break }
            }
            while self?.ttsClient.isPlaying == true && ContinuousClock.now < press.deadline {
                do { try await Task.sleep(for: .milliseconds(25)) } catch { return }
            }
            guard let self, deferredKeyboardPress?.identifier == press.identifier else { return }
            guard ContinuousClock.now < press.deadline, currentTurnDispatchTask == dispatchTask,
                currentResponseTask == responseTask
            else {
                expireDeferredKeyboardPress(press)
                return
            }
            globalPushToTalkShortcutMonitor.recoverMissedModifierRelease()
            clearDeferredKeyboardPress()
            guard !buddyDictationManager.isDictationInProgress,
                globalPushToTalkShortcutMonitor.isShortcutCurrentlyPressed,
                !globalPushToTalkShortcutMonitor.isSimulatedPressActive, currentDictationTrigger == .keyboard
            else { return }
            handleShortcutTransition(.pressed, pressedAt: press.pressedAt, resuming: press)
        }
    }

    func handleShortcutTransition(
        _ transition: BuddyPushToTalkShortcut.ShortcutTransition, pressedAt: Date = Date(),
        resuming deferredPress: DeferredKeyboardPress? = nil
    ) {
        switch transition {
        case .pressed:
            clearDeferredKeyboardPress()
            shortcutPressOwnsCapture = false
            let chatVisible =
                NSApp.windows.contains { $0 is PaceConversationPanelWindow && $0.isVisible }
            let usesChatLocation = currentDictationTrigger == .microphoneButton || chatVisible
            let voiceThreadRootID: String?
            if let deferredPress {
                voiceThreadRootID = deferredPress.threadRootID
            } else {
                voiceThreadRootID = usesChatLocation ? chatSession.activeThreadRootID : nil
                if !usesChatLocation { chatSession.returnToMainChat() }
            }
            revealRequestFeedback()
            if buddyDictationManager.isDictationInProgress {
                if buddyDictationManager.isFinalizingTranscript, currentDictationTrigger == .keyboard,
                    !globalPushToTalkShortcutMonitor.isSimulatedPressActive
                {
                    deferKeyboardPress(threadRootID: voiceThreadRootID, pressedAt: pressedAt)
                }
                return
            }
            PaceAPIAuditLog.shared.record(
                subsystem: "dictation", operation: "input_pressed",
                target: String(describing: currentDictationTrigger), durationMilliseconds: 0, outcome: "received",
                detail: "pid=\(ProcessInfo.processInfo.processIdentifier)")
            if buddyDictationManager.usesJapanesePracticeTranscription,
                !buddyDictationManager.isJapanesePracticeTranscriptionReady
            {
                ignoresRejectedPracticeShortcutRelease = true
                let readiness = buddyDictationManager.japanesePracticeMicrophoneReadiness
                buddyDictationManager.prepareJapanesePracticeTranscriptionIfNeeded()
                let feedback =
                    readiness.message.isEmpty
                    ? buddyDictationManager.japanesePracticePreparationStatus : readiness.message
                if voiceState == .idle {
                    if case .failed = readiness {
                        currentTurnHUDState = .failed(feedback)
                    } else {
                        currentTurnHUDState = .understanding(feedback)
                    }
                    responseOverlayManager.showOverlayAndBeginStreaming()
                    responseOverlayManager.updateStreamingText(feedback)
                    responseOverlayManager.finishStreaming()
                }
                globalPushToTalkShortcutMonitor.discardSimulatedPress()
                return
            }
            ignoresRejectedPracticeShortcutRelease = false
            // A press that cannot capture must not interrupt an existing reply.
            guard isTranscriptionModelReady else {
                if voiceState == .idle {
                    captureThreadRootID = voiceThreadRootID
                    currentTurnHUDState = .failed("speech model still loading…")
                    responseOverlayManager.setAnchor(.belowRightOfCursor)
                    responseOverlayManager.showOverlayAndBeginStreaming()
                    responseOverlayManager.updateStreamingText("speech model still loading…")
                    responseOverlayManager.finishStreaming()
                }
                globalPushToTalkShortcutMonitor.discardSimulatedPress()
                currentDictationTrigger = .keyboard
                return
            }
            hasAnnouncedCurrentCaptureReady = false
            screenSuggestionCoordinator.invalidate()

            // Cancel any pending transient hide so the overlay stays visible
            transientHideTask?.cancel()
            transientHideTask = nil

            // If the cursor is hidden, bring it back transiently for this interaction
            if !isPaceCursorEnabled && !isOverlayVisible {
                overlayWindowManager.hasShownOverlayBefore = true
                overlayWindowManager.showOverlay(onScreens: NSScreen.screens, companionManager: self)
                isOverlayVisible = true
            }

            // Keep the existing conversation visible while voice input starts.

            // Cancel any in-progress response and TTS from a previous utterance
            // Barge-in already cancelled and drained the reply. A second stop
            // would replace its userBargeIn reason with manualStop.
            if currentDictationTrigger != .bargeIn {
                cancelActiveTurnTasks()
                ttsClient.stopPlayback()
            }
            captureThreadRootID = voiceThreadRootID
            resetCaptureTranscriptFeedback()
            // Clear the streaming-TTS dispatch state so the new turn
            // starts fresh — without this, the diff tracker would think
            // half of the previous reply had already been queued.
            streamingSentenceTTSPipeline.resetForNewTurn()
            streamingSentenceTTSPipeline.setMutedForCurrentTurn(chatSession.isChatTTSMuted)
            clearLastSpokenReplyState()
            clearDetectedElementLocation()

            // Force voice state back to idle BEFORE the dictation observer
            // sees the new recording flags. The observer at L489 has
            // `guard voiceState != .responding else { return }` which
            // means if the prior turn's task hasn't yet cleaned up to .idle,
            // the new press silently won't transition to .listening — that
            // was the "had to repeat it once" bug. Forcing idle here unblocks
            // the observer's normal state transitions for the new turn.
            voiceState = .idle
            currentTurnHUDState = .understanding("Starting microphone…")
            voiceState = .processing

            PaceAnalytics.trackPushToTalkStarted()

            responseOverlayManager.showOverlayAndBeginStreaming()
            responseOverlayManager.setListeningForAudio(false)
            responseOverlayManager.updateStreamingText("Starting microphone…")

            print("🎙️ PTT pressed — starting dictation (trigger=\(currentDictationTrigger))")
            // Stamp PTT press for STT latency measurement.
            pttPressedAt = pressedAt
            // Start a per-turn latency budget tracker.
            PaceLatencyBudget.shared.startTurn(trigger: .pushToTalk, pressedAt: pressedAt)
            prewarmFastAnswerCredentialsIfNeeded()
            if usesGlimmerForEverydayAnswers { PaceGlimmerRuntime.shared.preload() }
            // Fire the screen-context pre-warm in parallel with dictation.
            // VLM + OCR run during the user's natural speech time (~2-5s)
            // and the result is awaited by the agent loop's first step —
            // perceived VLM latency drops to ~0 in the common case.
            if useLocalVLMForScreenContext && !(plannerClient is PaceLocalCLIPlannerClient) {
                screenContextService.prewarmScreenContext(reason: .pushToTalkPress)
            }
            // Warm the Kokoro TTS sidecar in the same PTT-press dead-time
            // window. The single-space prewarm synthesis runs while the user
            // is still speaking, so the first real sentence after the planner
            // responds hits a hot MLX cache instead of paying the cold-load
            // tax — and, finishing before any real utterance is enqueued, it
            // never competes with one for the sidecar. Idempotent: a no-op
            // after the first PTT press of the process.
            if let localServerTTSClient = ttsClient as? LocalServerTTSClient {
                localServerTTSClient.prewarmSidecarForUpcomingTurnIfNeeded()
            }
            // Surface the conversation at the mascot perch (top-right) the
            // moment a turn starts, so the live transcript + reply appear
            // THERE rather than only near the cursor. No-op in legacy mode
            // (onConversationStart unset).
            avatarOverlayManager?.presentConversationPanel()

            // Set the response bubble's anchor based on what triggered
            // this turn. Keyboard → next to the cursor (rides with the
            // Codex arrow); avatar tap → next to the walking character.
            switch currentDictationTrigger {
            case .keyboard, .microphoneButton, .wakeWord, .bargeIn:
                responseOverlayManager.setAnchor(.belowRightOfCursor)
                // The avatar is just visual noise during a keyboard-
                // triggered turn. Hide it; it comes back when we return
                // to idle below.
                if isWalkingAvatarEnabled {
                    avatarOverlayManager?.hide()
                }
            case .avatar:
                let weakAvatarRef = avatarOverlayManager
                responseOverlayManager.setAnchor(.aboveCenterOf(provider: { @MainActor in
                    weakAvatarRef?.currentAvatarAnchorPoint()
                }))
            }
            pendingKeyboardShortcutStartTask?.cancel()
            // Capture self weakly in the outer task so it matches the weak
            // captures in the escaping draft/submit closures below — the task
            // must not extend this manager's lifetime past app teardown.
            shortcutPressOwnsCapture = true
            let captureMode = currentDictationTrigger.captureMode
            let glimmerPreview: PaceGlimmerVoicePreview? =
                usesGlimmerForEverydayAnswers && isSpeculativePlannerRaceEnabled
                    && currentDictationTrigger == .keyboard && voiceThreadRootID == nil
                    && activeConversationLanguageMode != .japanesePractice
                ? PaceGlimmerVoicePreview() : nil
            let allowsSpeculativeAction =
                voiceThreadRootID == nil
                && (BuddyPushToTalkShortcut.currentShortcutOption != .rightOption
                    || currentDictationTrigger != .keyboard)
            pendingKeyboardShortcutStartTask = Task { [weak self] in
                guard let self else { return }
                await self.buddyDictationManager.startDictation(
                    captureMode: captureMode,
                    onEndOfUtterance: { [weak self] in
                        self?.globalPushToTalkShortcutMonitor.simulateShortcutReleased()
                    },
                    currentDraftText: "",
                    updateDraftText: { [weak self] partialTranscript in
                        // Capture identity is checked before this synchronous MainActor delivery.
                        let trimmedPartial = partialTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
                        if let self, let glimmerPreview {
                            if self.usesGlimmerForEverydayAnswers && self.isSpeculativePlannerRaceEnabled
                                && self.buddyDictationManager.isRecordingFromKeyboardShortcut
                                && self.diagramOverlayController.document == nil
                                && self.imageOverlayController.lastSuccessfulArtifact == nil
                                && PaceGlimmerRuntime.shared.isRunning
                            {
                                glimmerPreview.update(trimmedPartial)
                            } else {
                                glimmerPreview.discard()
                            }
                        }
                        guard !trimmedPartial.isEmpty else { return }
                        PaceLatencyBudget.shared.mark(.firstDraft)
                        self?.lastPartialTranscriptFromActiveDictation = trimmedPartial
                        self?.liveSpeechDraft = trimmedPartial
                    },
                    submitDraftText: { [weak self] finalTranscript in
                        guard let self else { return }
                        // Mark that a transcript arrived so the release
                        // safety timer skips its cleanup pass.
                        self.transcriptArrivedSinceRelease = true
                        self.lastTranscript = finalTranscript
                        _ = PaceAPIAuditLog.shared.beginTurn()
                        print("🗣️ Companion received transcript: \(finalTranscript)")
                        // Record STT latency: PTT press → final transcript.
                        if let pressedAt = self.pttPressedAt {
                            let sttMs = Int(Date().timeIntervalSince(pressedAt) * 1000)
                            let wordCount = finalTranscript.split(separator: " ").count
                            PaceTelemetryLog.recordSTTLatency(
                                milliseconds: sttMs,
                                transcriptWordCount: wordCount
                            )
                            self.pttPressedAt = nil
                        }
                        // Mark STT complete in the latency budget.
                        PaceLatencyBudget.shared.mark(.sttComplete)
                        PaceAnalytics.trackUserMessageSent(transcript: finalTranscript)
                        self.currentTurnHUDState = .understanding("Heard you · Working…")
                        self.responseOverlayManager.updateStreamingText("Heard you")
                        self.sendTranscriptToPlannerWithScreenshot(
                            transcript: finalTranscript, allowsPermissionPrompt: true,
                            voiceThreadRootID: voiceThreadRootID,
                            glimmerPreview: glimmerPreview?.confirm(
                                finalTranscript,
                                eligible: self.usesGlimmerForEverydayAnswers && self.isSpeculativePlannerRaceEnabled
                                    && self.activeConversationLanguageMode != .japanesePractice
                                    && self.diagramOverlayController.document == nil
                                    && self.imageOverlayController.lastSuccessfulArtifact == nil))
                    },
                    speculativeFastAction: allowsSpeculativeAction
                        ? { [weak self] stablePartial in
                            Task { @MainActor [weak self] in
                            guard let self else { return }
                            print("⚡️ Speculative fast-action triggered: \(stablePartial)")
                            // Mark STT complete early — the speculative
                            // path bypasses the normal submit flow.
                            PaceLatencyBudget.shared.mark(.sttComplete)
                            // Execute the fast-action immediately.
                            // This runs the same handleFastLocalActionPath
                            // the normal path uses, but before PTT release.
                            self.handleSpeculativeFastAction(transcript: stablePartial)
                        }
                        } : nil
                )
            }
        case .released:
            if deferredKeyboardPress != nil || keyboardCaptureHint != nil {
                clearDeferredKeyboardPress()
                if !shortcutPressOwnsCapture && !buddyDictationManager.isRecordingFromMicrophoneButton { return }
            }
            shortcutPressOwnsCapture = false
            PaceAPIAuditLog.shared.record(
                subsystem: "dictation", operation: "input_released",
                target: String(describing: currentDictationTrigger), durationMilliseconds: 0, outcome: "received",
                detail: "pid=\(ProcessInfo.processInfo.processIdentifier)")
            if ignoresRejectedPracticeShortcutRelease {
                ignoresRejectedPracticeShortcutRelease = false
                return
            }
            if currentDictationTrigger == .wakeWord {
                wakeWordListeningWindowReleaseTask?.cancel()
                wakeWordListeningWindowReleaseTask = nil
            }
            // Cancel the pending start task in case the user released the shortcut
            // before the async startPushToTalk had a chance to begin recording.
            // Without this, a quick press-and-release drops the release event and
            // leaves the waveform overlay stuck on screen indefinitely.
            print("🎙️ PTT released — stopping dictation")
            pendingKeyboardShortcutStartTask?.cancel()
            pendingKeyboardShortcutStartTask = nil
            let captureOutcome = buddyDictationManager.stopCurrentDictation()
            currentDictationTrigger = .keyboard
            responseOverlayManager.setListeningForAudio(false)
            switch captureOutcome {
            case .empty:
                handleCaptureWithoutSpeech("No audio captured. Try again.")
                return
            case .ignored:
                if currentTurnHUDState.status == .listening || currentTurnHUDState.detail == "Starting microphone…" {
                    handleCaptureWithoutSpeech("No audio captured. Try again.")
                }
                return
            case .captured: break
            }
            scheduleTranscriptSafetyFallback()
        case .cancelled:
            clearDeferredKeyboardPress()
            ignoresRejectedPracticeShortcutRelease = false
            guard shortcutPressOwnsCapture else { return }
            cancelConversationCapture()
            resetCaptureTranscriptFeedback()
            responseOverlayManager.finishStreaming()
            voiceState = .idle
            currentTurnHUDState = .idle
            if isWalkingAvatarEnabled { avatarOverlayManager?.show() }
        case .none:
            break
        }
    }
}
