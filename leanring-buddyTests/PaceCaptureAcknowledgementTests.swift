import AVFoundation
import Combine
import Foundation
import Testing

@testable import Pace

@MainActor @Suite(.serialized)
struct PaceCaptureAcknowledgementTests {
    private final class RecordingPlanner: BuddyPlannerClient {
        let displayName = "Capture finalization fixture"
        let supportsImageInput = false
        var calls = 0
        func generateResponseStreaming(
            images: [(data: Data, label: String)], systemPrompt: String,
            conversationHistory: [(userPlaceholder: String, assistantResponse: String)], userPrompt: String,
            onTextChunk: @MainActor @Sendable (String) -> Void
        ) async throws -> (text: String, duration: TimeInterval) {
            calls += 1
            let reply = "This provisional command must not be submitted."
            onTextChunk(reply)
            return (reply, 0)
        }
    }

    @Test func heldPressWaitsForRoutingAndResponseEvenAfterFirstNarration() async throws {
        let (root, manager, _, _) = try PacePowerManagerTests().fixture()
        defer {
            manager.cancelActiveTurnTasks()
            try? FileManager.default.removeItem(at: root)
        }
        manager.isTranscriptionModelReady = false
        manager.buddyDictationManager.usesJapanesePracticeTranscription = false
        manager.fastEverydayAnswersEnabled = false
        manager.useLocalVLMForScreenContext = false
        let monitor = manager.globalPushToTalkShortcutMonitor
        monitor.currentModifierFlags = { [.maskAlternate, .init(rawValue: 0x40)] }
        monitor.handleRightOptionEvent(.flagsChanged, keyCode: 61, flags: monitor.currentModifierFlags())
        let deadline = ContinuousClock.now + .seconds(2)
        while !monitor.isShortcutCurrentlyPressed && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        manager.beginConversationRequest("First request")
        let firstEventID = try #require(manager.activeConversationUserEvent?.eventID)
        manager.recordConversationTurn(userTranscript: "First request", assistantResponse: "Checking")
        var firstActionCompleted = false
        manager.currentTurnDispatchTask = Task { @MainActor in
            await Task.yield()
            manager.currentResponseTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(50))
                if !Task.isCancelled { firstActionCompleted = true }
            }
        }
        manager.deferKeyboardPress(threadRootID: "original-thread")
        #expect(manager.keyboardCaptureHint == .waiting)
        manager.waitForPreviousVoiceTurnIfNeeded()
        let readinessTask = try #require(manager.deferredPressReadinessTask)
        await readinessTask.value
        #expect(firstActionCompleted)
        #expect(manager.conversationRecorder.event(withIdentifier: firstEventID)?.deliveryState == .completed)
        #expect(manager.captureThreadRootID == "original-thread")
        #expect(manager.deferredKeyboardPress == nil)
        #expect(manager.keyboardCaptureHint == nil)
        monitor.handleRightOptionEvent(.flagsChanged, keyCode: 61, flags: [])
    }

    @Test func overduePressRequestsANewHoldWithoutInterruptingSlowAction() async throws {
        let (root, manager, _, _) = try PacePowerManagerTests().fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        manager.currentResponseTask = Task { try? await Task.sleep(for: .milliseconds(100)) }
        manager.deferKeyboardPress(threadRootID: "expired-thread", maximumWait: .milliseconds(5))
        await manager.deferredPressDeadlineTask?.value
        #expect(manager.deferredKeyboardPress == nil)
        #expect(manager.keyboardCaptureHint?.detail.contains("When Pace finishes its reply, hold again") == true)
        #expect(manager.currentResponseTask?.isCancelled == false)
        await manager.currentResponseTask?.value
        #expect(manager.captureThreadRootID == nil)
        manager.handleShortcutTransition(.released)
        #expect(manager.keyboardCaptureHint == nil)
    }

    @Test func missedKeyUpPreventsDeferredCapture() async throws {
        let (root, manager, _, _) = try PacePowerManagerTests().fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let monitor = manager.globalPushToTalkShortcutMonitor
        monitor.handleRightOptionEvent(.flagsChanged, keyCode: 61, flags: [.maskAlternate, .init(rawValue: 0x40)])
        let deadline = ContinuousClock.now + .seconds(2)
        while !monitor.isShortcutCurrentlyPressed && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(monitor.isShortcutCurrentlyPressed)
        monitor.currentModifierFlags = { [] }
        manager.deferKeyboardPress(threadRootID: "missed-release")
        await manager.deferredPressReadinessTask?.value
        #expect(!monitor.isShortcutCurrentlyPressed)
        #expect(manager.captureThreadRootID == nil)
        #expect(manager.pendingKeyboardShortcutStartTask == nil)
    }

    @Test func releaseCancellationAndStopDiscardDeferredKeyboardPress() async throws {
        let (root, manager, _, _) = try PacePowerManagerTests().fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        for transition in [BuddyPushToTalkShortcut.ShortcutTransition.released, .cancelled] {
            manager.deferKeyboardPress(threadRootID: "original-thread")
            let readinessTask = manager.deferredPressReadinessTask
            manager.handleShortcutTransition(transition)
            await readinessTask?.value
            #expect(manager.deferredKeyboardPress == nil)
            #expect(manager.keyboardCaptureHint == nil)
            #expect(manager.pendingKeyboardShortcutStartTask == nil)
        }
        manager.deferKeyboardPress(threadRootID: nil)
        manager.cancelConversationCapture()
        #expect(manager.deferredKeyboardPress == nil)
    }

    private func buffer(frameCount: AVAudioFrameCount = 128) throws -> AVAudioPCMBuffer {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 128))
        buffer.frameLength = frameCount
        if let samples = buffer.floatChannelData?[0] {
            for index in 0..<Int(frameCount) { samples[index] = 0 }
        }
        return buffer
    }

    @Test func processedPCMAcknowledgesOnlyOnceAfterTapRemovalAndKeepsRecognizedWords() async throws {
        let gate = PaceCaptureAcknowledgementGate()
        let identifier = UUID()
        gate.begin(identifier)
        await Task.detached {
            let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 128)!
            buffer.frameLength = 128
            if let samples = buffer.floatChannelData?[0] {
                for index in 0..<128 { samples[index] = 0 }
            }
            gate.receivedProcessedBuffer(buffer, captureIdentifier: identifier)
        }.value
        var callbacks: [String] = []
        var receipt: PaceCapturedAudio?
        let outcome = gate.stop(
            identifier, recognizedText: " こんにちは。 ",
            removeTap: {
                callbacks.append("tap removed")
            },
            acknowledge: {
                callbacks.append("captured")
                receipt = $0
            })
        #expect(callbacks == ["tap removed", "captured"])
        #expect(receipt == PaceCapturedAudio(captureIdentifier: identifier, frameCount: 128, recognizedText: "こんにちは。"))
        #expect(outcome == receipt.map { .captured($0) })
        let duplicate = gate.stop(
            identifier, recognizedText: "",
            removeTap: {
                callbacks.append("duplicate tap removal")
            }, acknowledge: { _ in callbacks.append("duplicate receipt") })
        #expect(duplicate == .ignored && callbacks.count == 2)
    }

    @Test func rejectedEmptyAndCancelledCaptureNeverClaimReceipt() throws {
        let gate = PaceCaptureAcknowledgementGate()
        let identifier = UUID()
        var tapRemovals = 0
        var receipts = 0
        func stop() -> PaceCaptureStopOutcome {
            gate.stop(
                identifier, recognizedText: "", removeTap: { tapRemovals += 1 },
                acknowledge: { _ in receipts += 1 })
        }
        // Readiness/permission rejection never starts a capture identity or receives PCM.
        #expect(stop() == .ignored && tapRemovals == 0 && receipts == 0)
        gate.begin(identifier)
        gate.receivedProcessedBuffer(try buffer(frameCount: 0), captureIdentifier: identifier)
        #expect(stop() == .empty && tapRemovals == 1 && receipts == 0)
        gate.begin(identifier)
        gate.receivedProcessedBuffer(try buffer(), captureIdentifier: identifier)
        gate.cancel(identifier)
        #expect(stop() == .ignored && tapRemovals == 1 && receipts == 0)
    }

    @Test func oldFinalPartialBufferAndReleaseCannotMutateNextCapture() throws {
        let gate = PaceCaptureAcknowledgementGate()
        let oldIdentifier = UUID()
        let newIdentifier = UUID()
        var draft = ""
        var submitted: [String] = []
        gate.begin(oldIdentifier)
        gate.receivedProcessedBuffer(try buffer(), captureIdentifier: oldIdentifier)
        _ = gate.stop(oldIdentifier, recognizedText: "old words", removeTap: {}, acknowledge: { _ in })
        gate.begin(newIdentifier)
        gate.deliverRecognitionResult(for: newIdentifier) { draft = "new provisional words" }
        gate.deliverRecognitionResult(for: oldIdentifier) {
            draft = "stale partial"
            submitted.append("stale final")
        }
        gate.receivedProcessedBuffer(try buffer(), captureIdentifier: oldIdentifier)
        var staleCallbacks = 0
        #expect(
            gate.stop(
                oldIdentifier, recognizedText: "old", removeTap: { staleCallbacks += 1 },
                acknowledge: { _ in staleCallbacks += 1 }) == .ignored)
        #expect(draft == "new provisional words" && submitted.isEmpty && staleCallbacks == 0)
        // Old PCM does not make a new, otherwise empty capture successful.
        #expect(
            gate.stop(newIdentifier, recognizedText: draft, removeTap: {}, acknowledge: { _ in staleCallbacks += 1 })
                == .empty)
        #expect(staleCallbacks == 0)
        gate.cancel(newIdentifier)
        gate.deliverRecognitionResult(for: newIdentifier) { submitted.append("cancelled final") }
        #expect(submitted.isEmpty)
    }

    @Test func currentFinalCanArriveAfterReceiptWithoutCreatingAnotherAcknowledgement() throws {
        let gate = PaceCaptureAcknowledgementGate()
        let identifier = UUID()
        gate.begin(identifier)
        gate.receivedProcessedBuffer(try buffer(), captureIdentifier: identifier)
        var receipts = 0
        var finalWords = ""
        _ = gate.stop(identifier, recognizedText: "provisional", removeTap: {}, acknowledge: { _ in receipts += 1 })
        gate.deliverRecognitionResult(for: identifier) { finalWords = "final recognized words" }
        #expect(receipts == 1 && finalWords == "final recognized words")
    }

    @Test func authoritativeEmptyFinalReplacesProvisionalCommandBeforeFinalization() {
        let manager = PacePushToTalkManager()
        for finalResult in ["", " \n "] {
            manager.handlePartialTranscriptUpdate("Delete the selected file")
            #expect(manager.latestRecognizedText == "Delete the selected file")
            manager.handleFinalTranscriptUpdate(finalResult)
            #expect(manager.hasReceivedFinalTranscript)
            #expect(manager.latestRecognizedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(manager.latestRecognizedText == finalResult)
        }
        manager.handleFinalTranscriptUpdate("Keep the selected file")
        #expect(manager.latestRecognizedText == "Keep the selected file")
    }

    @Test func previewIsDisplayOnlyAndLastDraftSurvivesRelease() throws {
        let (root, manager, persister, _) = try PacePowerManagerTests().fixture()
        defer {
            manager.voiceStateCancellable?.cancel()
            manager.cancelActiveTurnTasks()
            try? FileManager.default.removeItem(at: root)
        }
        manager.bindVoiceStateObservation()
        manager.voiceStateCancellable?.cancel()
        manager.playCaptureAcknowledgementCue = {}
        manager.voiceState = .listening
        manager.buddyDictationManager.onDisplayDraft?("Open Notes and wait")
        #expect(manager.liveSpeechDraft == "Open Notes and wait")
        #expect(manager.lastPartialTranscriptFromActiveDictation == nil)
        #expect(manager.buddyDictationManager.latestRecognizedText.isEmpty)
        #expect(manager.buddyDictationManager.latestStablePartialTranscript.isEmpty)
        #expect(persister.events.isEmpty)
        manager.handleAudioCaptured(.init(captureIdentifier: UUID(), frameCount: 1, recognizedText: "Open Notes"))
        #expect(manager.liveSpeechDraft == "Open Notes and wait")
        manager.handleCaptureWithoutSpeech("No speech recognized")
        #expect(manager.liveSpeechDraft.isEmpty)
        #expect(persister.events.isEmpty)
    }

    @Test func bothModesShowReceiptPreserveDraftAndHistoryAndRespectBothMutes() throws {
        let (root, manager, persister, speech) = try PacePowerManagerTests().fixture()
        defer {
            manager.voiceStateCancellable?.cancel()
            manager.cancelActiveTurnTasks()
            try? FileManager.default.removeItem(at: root)
        }
        manager.bindVoiceStateObservation()
        manager.voiceStateCancellable?.cancel()
        var cueCount = 0
        manager.playCaptureAcknowledgementCue = { cueCount += 1 }
        manager.chatSession.draftMessageText = "Keep this typed draft"
        let originalMessages = manager.chatSession.messages
        let originalEventCount = persister.events.count
        for mode in [PaceConversationLanguageMode.standard, .japanesePractice] {
            manager.conversationLanguageMode = mode
            manager.voiceState = .listening
            manager.liveSpeechDraft = "Recognized provisional words"
            manager.buddyDictationManager.onAudioCaptured?(
                .init(
                    captureIdentifier: UUID(), frameCount: 128,
                    recognizedText: "Recognized provisional words"))
            #expect(manager.currentTurnHUDState.detail == "Audio captured")
            #expect(manager.liveSpeechDraft == "Recognized provisional words")
        }
        #expect(cueCount == 2)
        manager.chatSession.isChatTTSMuted = true
        manager.buddyDictationManager.onAudioCaptured?(
            .init(captureIdentifier: UUID(), frameCount: 128, recognizedText: ""))
        manager.chatSession.isChatTTSMuted = false
        manager.streamingSentenceTTSPipeline.setMutedForCurrentTurn(true)
        manager.buddyDictationManager.onAudioCaptured?(
            .init(captureIdentifier: UUID(), frameCount: 128, recognizedText: ""))
        #expect(cueCount == 2 && speech.spokenTexts.isEmpty)
        #expect(manager.chatSession.messages == originalMessages && persister.events.count == originalEventCount)
        #expect(manager.chatSession.draftMessageText == "Keep this typed draft")
        manager.buddyDictationManager.onNoSpeechRecognized?()
        #expect(manager.currentTurnHUDState.detail == "No speech recognized. Try again.")
        #expect(manager.voiceState == .idle && cueCount == 2)
        #expect(manager.liveSpeechDraft.isEmpty && manager.lastPartialTranscriptFromActiveDictation == nil)
    }

    @Test func releaseWithoutRecordingIsTruthfulAndDoesNotDisturbRespondingTurn() throws {
        let (root, manager, persister, _) = try PacePowerManagerTests().fixture()
        defer {
            manager.cancelActiveTurnTasks()
            try? FileManager.default.removeItem(at: root)
        }
        var cueCount = 0
        manager.playCaptureAcknowledgementCue = { cueCount += 1 }
        manager.currentTurnHUDState = .listening
        manager.voiceState = .listening
        manager.handleShortcutTransition(.released)
        #expect(manager.currentTurnHUDState.detail == "No audio captured. Try again.")
        #expect(manager.voiceState == .idle && manager.transcriptSafetyTask == nil)
        let activeHUD = PaceTurnHUDState.acting("Current answer")
        manager.currentTurnHUDState = activeHUD
        manager.voiceState = .responding
        manager.handleShortcutTransition(.released)
        #expect(manager.currentTurnHUDState == activeHUD && manager.voiceState == .responding)
        #expect(cueCount == 0 && persister.events.isEmpty)
    }

    @Test func missingFinalRejectsEvenRepeatedCommandPreviews() {
        let manager = PacePushToTalkManager()
        var failures = 0
        var finalized = 0
        manager.onCaptureFailure = { _ in failures += 1 }
        manager.onTranscriptFinalized = { finalized += 1 }
        for _ in 0..<3 { manager.handlePartialTranscriptUpdate("open Music") }
        manager.finishCurrentDictationSessionIfNeeded(shouldSubmitFinalDraft: true)
        #expect(failures == 1 && finalized == 0)
        #expect(manager.latestRecognizedText.isEmpty)
        manager.handleFinalTranscriptUpdate("open Notes")
        manager.finishCurrentDictationSessionIfNeeded(shouldSubmitFinalDraft: true)
        #expect(failures == 1 && finalized == 1)
    }

    @Test func cancelledCaptureClosesOnlyItsOwnTimingRecord() throws {
        let (root, manager, _, _) = try PacePowerManagerTests().fixture()
        let budget = PaceLatencyBudget.shared
        defer {
            budget.cancelTurn()
            manager.cancelActiveTurnTasks()
            try? FileManager.default.removeItem(at: root)
        }
        manager.captureTiming = budget.startTurn(trigger: .pushToTalk)
        manager.shortcutPressOwnsCapture = true
        manager.handleShortcutTransition(.cancelled)
        #expect(budget.currentTurn == nil && manager.captureTiming == nil)
        manager.captureTiming = budget.startTurn(trigger: .pushToTalk)
        manager.handleCaptureWithoutSpeech("Try again")
        #expect(budget.currentTurn == nil && manager.captureTiming == nil)
        manager.captureTiming = budget.startTurn(trigger: .pushToTalk)
        let newer = budget.startTurn(trigger: .deeplink)
        manager.cancelConversationCapture()
        #expect(budget.currentTurn === newer && manager.captureTiming == nil)
    }

    @Test func watchdogDiscardsProvisionalActionWithoutPlanning() async throws {
        let (root, manager, persister, _) = try PacePowerManagerTests().fixture()
        defer {
            manager.cancelActiveTurnTasks()
            try? FileManager.default.removeItem(at: root)
        }
        let planner = RecordingPlanner()
        manager.plannerClient = planner
        manager.textOnlyPlannerClient = planner
        manager.voiceState = .listening
        manager.liveSpeechDraft = "open Music"
        manager.lastPartialTranscriptFromActiveDictation = "open Music"
        manager.transcriptArrivedSinceRelease = false
        manager.scheduleTranscriptSafetyFallback()
        let timer = try #require(manager.transcriptSafetyTask)
        manager.handleTranscriptSafetyTimeout()
        await timer.value
        #expect(timer.isCancelled && manager.transcriptArrivedSinceRelease)
        #expect(manager.voiceState == .idle && manager.currentTurnHUDState.status == .failed)
        #expect(manager.liveSpeechDraft.isEmpty && manager.lastPartialTranscriptFromActiveDictation == nil)
        #expect(manager.currentTurnDispatchTask == nil && planner.calls == 0 && persister.events.isEmpty)
    }

    @Test func emptyFinalsDisarmFallbackWhilePreservingActiveReply() async throws {
        let (root, manager, persister, _) = try PacePowerManagerTests().fixture()
        defer {
            manager.voiceStateCancellable?.cancel()
            manager.transcriptSafetyTask?.cancel()
            manager.cancelActiveTurnTasks()
            try? FileManager.default.removeItem(at: root)
        }
        let planner = RecordingPlanner()
        manager.plannerClient = planner
        manager.textOnlyPlannerClient = planner
        manager.activePlannerTier = .local
        manager.isOverlayVisible = true
        manager.intentClassifier = PaceRuleBasedIntentClassifierAdapter(classifier: PaceIntentClassifier())
        manager.actionExecutor = PaceActionExecutor(actionsAreEnabledOverride: false)
        manager.fastEverydayAnswersEnabled = false
        manager.useLocalVLMForScreenContext = false
        manager.captureScreensForPlanner = { throw NSError(domain: "UnexpectedCaptureFinalization", code: 1) }
        manager.playCaptureAcknowledgementCue = {}
        manager.bindVoiceStateObservation()
        manager.voiceStateCancellable?.cancel()
        let activeHUD = PaceTurnHUDState.acting("Current speculative answer")
        var submitted = 0
        for finalTranscript in ["", "   "] {
            manager.voiceState = .responding
            manager.currentTurnHUDState = activeHUD
            manager.liveSpeechDraft = "Keep the current reply display"
            manager.handleAudioCaptured(.init(captureIdentifier: UUID(), frameCount: 128, recognizedText: "open Music"))
            manager.lastPartialTranscriptFromActiveDictation = "open Music"
            manager.scheduleTranscriptSafetyFallback()
            let safetyTask = try #require(manager.transcriptSafetyTask)
            manager.buddyDictationManager.deliverFinalDictationTranscript(
                finalDraftText: finalTranscript,
                finalTranscriptText: finalTranscript.trimmingCharacters(in: .whitespaces),
                shouldSubmitFinalDraft: true, submitDraftText: { _ in submitted += 1 })
            #expect(manager.transcriptArrivedSinceRelease && manager.transcriptSafetyTask == nil)
            #expect(manager.lastPartialTranscriptFromActiveDictation == nil && safetyTask.isCancelled)
            await safetyTask.value
            #expect(manager.voiceState == .responding && manager.currentTurnHUDState == activeHUD)
            #expect(manager.liveSpeechDraft == "Keep the current reply display")
        }
        // The no-speech callback must also disarm terminal bookkeeping independently of the UI guard.
        manager.transcriptArrivedSinceRelease = false
        manager.lastPartialTranscriptFromActiveDictation = "old provisional command"
        manager.scheduleTranscriptSafetyFallback()
        let safetyTask = try #require(manager.transcriptSafetyTask)
        manager.buddyDictationManager.onNoSpeechRecognized?()
        await safetyTask.value
        #expect(manager.transcriptArrivedSinceRelease && manager.transcriptSafetyTask == nil)
        #expect(manager.lastPartialTranscriptFromActiveDictation == nil && safetyTask.isCancelled)
        #expect(manager.voiceState == .responding && manager.currentTurnHUDState == activeHUD)
        #expect(submitted == 0 && planner.calls == 0 && persister.events.isEmpty)
    }

    @Test func ordinaryUnreadyModelRetainsItsRejectionCauseAfterReleaseWithoutCaptureCue() throws {
        let (root, manager, _, _) = try PacePowerManagerTests().fixture()
        defer {
            manager.cancelActiveTurnTasks()
            try? FileManager.default.removeItem(at: root)
        }
        manager.isTranscriptionModelReady = false
        manager.buddyDictationManager.usesJapanesePracticeTranscription = false
        manager.fastEverydayAnswersEnabled = false
        manager.useLocalVLMForScreenContext = false
        manager.activePlannerTier = .local
        var cueCount = 0
        manager.playCaptureAcknowledgementCue = { cueCount += 1 }
        manager.handleShortcutTransition(.pressed)
        let rejectedHUD = manager.currentTurnHUDState
        #expect(rejectedHUD.status != .listening && rejectedHUD.detail == "speech model still loading…")
        manager.handleShortcutTransition(.released)
        #expect(manager.currentTurnHUDState == rejectedHUD && manager.voiceState == .idle)
        #expect(cueCount == 0 && manager.transcriptSafetyTask == nil)
        #expect(manager.pendingKeyboardShortcutStartTask == nil && !manager.buddyDictationManager.isDictationInProgress)
    }

    @Test func explicitStopAndCloseCancelPendingCaptureAndAllowNextSimulatedPress() async throws {
        let (root, manager, persister, _) = try PacePowerManagerTests().fixture()
        defer {
            manager.transcriptSafetyTask?.cancel()
            manager.cancelActiveTurnTasks()
            try? FileManager.default.removeItem(at: root)
        }
        let planner = RecordingPlanner()
        manager.plannerClient = planner
        manager.textOnlyPlannerClient = planner
        manager.activePlannerTier = .local
        manager.isOverlayVisible = true
        manager.fastEverydayAnswersEnabled = false
        manager.useLocalVLMForScreenContext = false
        manager.actionExecutor = PaceActionExecutor(actionsAreEnabledOverride: false)
        manager.conversationRecorder.record(
            ConversationEvent(role: .pace, origin: .assistant, text: "Already completed reply."))
        let originalMessages = manager.chatSession.messages
        let originalEventCount = persister.events.count
        manager.chatSession.draftMessageText = "Keep this typed draft"
        let shortcutMonitor = manager.globalPushToTalkShortcutMonitor
        var pressCount = 0
        let transitionObserver = shortcutMonitor.shortcutTransitionPublisher.sink { transition in
            if case .pressed = transition { pressCount += 1 }
        }
        defer {
            transitionObserver.cancel()
            shortcutMonitor.discardSimulatedPress()
        }
        for trigger in [CompanionManager.DictationTrigger.avatar, .microphoneButton, .wakeWord, .bargeIn] {
            for closesSurface in [false, true] {
                manager.currentDictationTrigger = trigger
                let precedingPressCount = pressCount
                shortcutMonitor.simulateShortcutPressed()
                #expect(shortcutMonitor.isSimulatedPressActive && pressCount == precedingPressCount + 1)
                manager.voiceState = .processing
                manager.liveSpeechDraft = "uncommitted voice words"
                manager.lastPartialTranscriptFromActiveDictation = "open Music"
                manager.transcriptArrivedSinceRelease = false
                manager.scheduleTranscriptSafetyFallback()
                let safetyTask = try #require(manager.transcriptSafetyTask)
                let pendingStartTask = Task<Void, Never> { try? await Task.sleep(for: .seconds(60)) }
                manager.pendingKeyboardShortcutStartTask = pendingStartTask
                let wakeReleaseTask = Task<Void, Never> { try? await Task.sleep(for: .seconds(60)) }
                manager.wakeWordListeningWindowReleaseTask = wakeReleaseTask
                if closesSurface {
                    manager.handleExplanationDismissal(.userInitiated)
                } else {
                    manager.cancelCurrentTurnFromPanel()
                }
                await safetyTask.value
                await pendingStartTask.value
                await wakeReleaseTask.value
                #expect(wakeReleaseTask.isCancelled && manager.wakeWordListeningWindowReleaseTask == nil)
                #expect(!shortcutMonitor.isSimulatedPressActive && !shortcutMonitor.isShortcutCurrentlyPressed)
                #expect(safetyTask.isCancelled && pendingStartTask.isCancelled)
                #expect(manager.transcriptSafetyTask == nil && manager.pendingKeyboardShortcutStartTask == nil)
                #expect(
                    manager.transcriptArrivedSinceRelease && manager.lastPartialTranscriptFromActiveDictation == nil)
                #expect(manager.liveSpeechDraft.isEmpty && manager.voiceState == .idle)
                #expect(manager.currentDictationTrigger.captureMode == .pushToTalk)
                switch manager.currentDictationTrigger {
                case .keyboard: break
                default: Issue.record("Explicit capture teardown must restore the keyboard trigger.")
                }
                #expect(
                    manager.chatSession.messages == originalMessages && persister.events.count == originalEventCount)
                #expect(manager.chatSession.draftMessageText == "Keep this typed draft" && planner.calls == 0)
                manager.beginListeningFromDeepLink()
                #expect(shortcutMonitor.isSimulatedPressActive && shortcutMonitor.isShortcutCurrentlyPressed)
                #expect(pressCount == precedingPressCount + 2)
                shortcutMonitor.discardSimulatedPress()
            }
        }
    }

    @Test func oldVisualClosePreservesNewerPendingCaptureAndCurrentVisualCloseStopsOwnedReply() async throws {
        let (root, manager, persister, speech) = try PacePowerManagerTests().fixture()
        defer {
            manager.cancelCurrentTurnFromPanel()
            try? FileManager.default.removeItem(at: root)
        }
        for isDiagram in [true, false] {
            _ = manager.turnLeaseRegistry.beginTurn()
            if isDiagram {
                manager.diagramOverlayController.onDidPresent?()
            } else {
                manager.imageOverlayController.onWillGenerate?()
            }
            let newLease = manager.turnLeaseRegistry.beginTurn()
            manager.voiceState = .listening
            manager.currentTurnHUDState = .listening
            manager.liveSpeechDraft = "new capture words"
            manager.lastPartialTranscriptFromActiveDictation = "new capture words"
            manager.transcriptArrivedSinceRelease = false
            manager.scheduleTranscriptSafetyFallback()
            let safetyTask = try #require(manager.transcriptSafetyTask)
            let pendingStartTask = Task<Void, Never> { try? await Task.sleep(for: .seconds(60)) }
            manager.pendingKeyboardShortcutStartTask = pendingStartTask
            let stopCount = speech.stopCount
            if isDiagram {
                manager.diagramOverlayController.dismiss(intent: .userInitiated)
            } else {
                manager.imageOverlayController.dismiss(intent: .userInitiated)
            }
            #expect(!pendingStartTask.isCancelled && !safetyTask.isCancelled)
            #expect(manager.turnLeaseRegistry.isCurrent(newLease) && manager.voiceState == .listening)
            #expect(manager.currentTurnHUDState == .listening && manager.liveSpeechDraft == "new capture words")
            #expect(manager.lastPartialTranscriptFromActiveDictation == "new capture words")
            #expect(!manager.transcriptArrivedSinceRelease && speech.stopCount == stopCount)
            manager.cancelCurrentTurnFromPanel()
            await pendingStartTask.value
            await safetyTask.value

            _ = manager.turnLeaseRegistry.beginTurn()
            if isDiagram {
                manager.diagramOverlayController.onDidPresent?()
            } else {
                manager.imageOverlayController.onWillGenerate?()
            }
            let ownedReplyTask = Task<Void, Never> { try? await Task.sleep(for: .seconds(60)) }
            manager.currentResponseTask = ownedReplyTask
            manager.voiceState = .responding
            let precedingStopCount = speech.stopCount
            if isDiagram {
                manager.diagramOverlayController.dismiss(intent: .userInitiated)
            } else {
                manager.imageOverlayController.dismiss(intent: .userInitiated)
            }
            await ownedReplyTask.value
            #expect(ownedReplyTask.isCancelled && manager.voiceState == .idle)
            #expect(speech.stopCount > precedingStopCount && persister.events.isEmpty)
        }
    }

    @Test func diagramFollowupCloseOwnsImmediateAndDrainedRequestsButPreservesUnrelatedQueue() async throws {
        let (root, manager, persister, _) = try PacePowerManagerTests().fixture()
        defer {
            manager.cancelCurrentTurnFromPanel()
            manager.clearQueuedChatTurns()
            try? FileManager.default.removeItem(at: root)
        }
        let planner = RecordingPlanner()
        manager.plannerClient = planner
        manager.textOnlyPlannerClient = planner
        manager.intentClassifier = PaceRuleBasedIntentClassifierAdapter(classifier: PaceIntentClassifier())
        manager.activePlannerTier = .local
        manager.isOverlayVisible = true
        manager.fastEverydayAnswersEnabled = false
        manager.useLocalVLMForScreenContext = false
        manager.actionExecutor = PaceActionExecutor(actionsAreEnabledOverride: false)
        for startsQueued in [false, true] {
            _ = manager.turnLeaseRegistry.beginTurn()
            manager.diagramOverlayController.onDidPresent?()
            manager.voiceState = startsQueued ? .responding : .idle
            manager.diagramOverlayController.onAskAboutPart?("Explain this selected part")
            if startsQueued {
                #expect(manager.chatTurnQueue.count == 1)
                manager.voiceState = .idle
                manager.drainNextQueuedChatTurnIfPossible()
            }
            let ownedEventIdentifier = try #require(manager.activeConversationUserEvent?.eventID)
            let dispatchTask = try #require(manager.currentTurnDispatchTask)
            manager.submitChatTranscriptFromDeepLink("An unrelated queued question")
            let unrelatedIdentifier = try #require(
                manager.chatTurnQueue.pendingTurns.first?.optimisticMessageIdentifier)
            manager.diagramOverlayController.dismiss(intent: .userInitiated)
            await dispatchTask.value
            #expect(dispatchTask.isCancelled && manager.voiceState == .idle)
            #expect(persister.events[ownedEventIdentifier]?.deliveryState == .cancelled)
            #expect(
                manager.chatTurnQueue.pendingTurns.compactMap(\.optimisticMessageIdentifier) == [unrelatedIdentifier])
            #expect(persister.events[unrelatedIdentifier]?.deliveryState != .cancelled)
            manager.clearQueuedChatTurns()
        }
        #expect(planner.calls == 0)
    }

    @Test func closingDiagramRemovesOnlyItsQueuedFollowupWithoutCancellingUnrelatedResponse() async throws {
        let (root, manager, persister, _) = try PacePowerManagerTests().fixture()
        defer {
            manager.cancelCurrentTurnFromPanel()
            manager.clearQueuedChatTurns()
            try? FileManager.default.removeItem(at: root)
        }
        _ = manager.turnLeaseRegistry.beginTurn()
        manager.diagramOverlayController.onDidPresent?()
        manager.beginConversationRequest("Unrelated current answer")
        let unrelatedLease = manager.turnLeaseRegistry.beginTurn()
        let unrelatedResponse = Task<Void, Never> { try? await Task.sleep(for: .seconds(60)) }
        manager.currentResponseTask = unrelatedResponse
        manager.voiceState = .responding
        manager.diagramOverlayController.onAskAboutPart?("Explain this selected part")
        let diagramIdentifier = try #require(manager.chatTurnQueue.pendingTurns.first?.optimisticMessageIdentifier)
        manager.submitChatTranscriptFromDeepLink("Keep this unrelated queued question")
        let unrelatedQueuedIdentifier = try #require(
            manager.chatTurnQueue.pendingTurns.last?.optimisticMessageIdentifier)
        manager.diagramOverlayController.dismiss(intent: .userInitiated)
        #expect(!unrelatedResponse.isCancelled && manager.voiceState == .responding)
        #expect(manager.turnLeaseRegistry.isCurrent(unrelatedLease))
        #expect(
            manager.chatTurnQueue.pendingTurns.compactMap(\.optimisticMessageIdentifier) == [unrelatedQueuedIdentifier])
        #expect(persister.events[diagramIdentifier]?.deliveryState == .cancelled)
        #expect(persister.events[unrelatedQueuedIdentifier]?.deliveryState != .cancelled)
        manager.cancelCurrentTurnFromPanel()
        await unrelatedResponse.value
    }

    @Test func cancellingOldFinalizationTimerCannotOverwriteNextCaptureFeedback() async throws {
        let (root, manager, persister, _) = try PacePowerManagerTests().fixture()
        defer {
            manager.transcriptSafetyTask?.cancel()
            manager.cancelActiveTurnTasks()
            try? FileManager.default.removeItem(at: root)
        }
        manager.transcriptArrivedSinceRelease = false
        manager.scheduleTranscriptSafetyFallback()
        let oldSafetyTask = try #require(manager.transcriptSafetyTask)
        manager.resetCaptureTranscriptFeedback()
        manager.voiceState = .listening
        manager.currentTurnHUDState = .listening
        manager.liveSpeechDraft = "new provisional words"
        await oldSafetyTask.value
        #expect(oldSafetyTask.isCancelled && manager.transcriptSafetyTask == nil)
        #expect(manager.currentTurnHUDState == .listening && manager.voiceState == .listening)
        #expect(manager.liveSpeechDraft == "new provisional words" && persister.events.isEmpty)
    }
}
