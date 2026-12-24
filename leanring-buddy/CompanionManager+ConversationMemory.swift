//
//  CompanionManager+ConversationMemory.swift
//  leanring-buddy
//
//  Extracted from CompanionManager.swift (god-class decomposition):
//  conversation turn recording, thread memory persistence, episodic fact extraction.
//

import AppKit
import Combine
import Foundation

@MainActor
extension CompanionManager {

    // MARK: - Conversation & thread memory

    func persistThreadMemorySnapshot() {
        guard isThreadMemoryEnabled else {
            threadMemoryStore.clear()
            return
        }
        threadMemoryStore.save(threadMemory.snapshot(now: Date()))
    }

    /// Rehydrate the prior conversation at launch. Called once from
    /// `start()`. Skips restore (and wipes the file) when the feature
    /// is disabled.
    func restorePersistedThreadMemoryIfEnabled() {
        guard isThreadMemoryEnabled else {
            threadMemoryStore.clear()
            return
        }
        guard let persistedSnapshot = threadMemoryStore.load() else { return }
        threadMemory.restore(from: persistedSnapshot)
        print("🧠 Thread memory restored: \(persistedSnapshot.verbatimWindow.count) verbatim turn(s), summary=\(persistedSnapshot.summary != nil)")
    }
    @discardableResult
    func acceptConversationRequest(
        _ transcript: String, origin: ConversationEvent.Origin,
        eventIdentifier: String = UUID().uuidString, threadRootID: String? = nil
    ) -> ConversationEvent {
        conversationRecorder.acceptRequest(
            transcript, origin: origin, eventIdentifier: eventIdentifier, threadRootID: threadRootID)
    }

    func beginConversationRequest(
        _ transcript: String, screenSuggestionContext: PaceScreenSuggestionRequestContext? = nil,
        voiceThreadRootID: String? = nil
    ) {
        if replayPreservesOriginalConversationHistory { interruptConversationRequest() }
        replayPreservesOriginalConversationHistory = false
        hasRecordedCurrentTurnSpeechUserContext = false
        activeConversationLanguageMode = conversationLanguageMode
        activeBilingualReply = nil
        streamingSentenceTTSPipeline.setConversationLanguageModeForCurrentTurn(activeConversationLanguageMode)
        let typedEventIdentifier = pendingTypedConversationEventIdentifier
        pendingTypedConversationEventIdentifier = nil
        activeConversationScreenSuggestionContext = screenSuggestionContextForCurrentPrivacyGate(
            screenSuggestionContext
                ?? (typedEventIdentifier == nil && voiceThreadRootID == nil
                    ? screenSuggestionCoordinator.followUpSuggestion(for: transcript).map(
                        PaceScreenSuggestionRequestContext.followUp) : nil))
        if typedEventIdentifier == nil, activeConversationScreenSuggestionContext != nil {
            chatSession.acknowledgeScreenSuggestions()
        }
        // The accepted message replaces the provisional voice row immediately.
        liveSpeechDraft = ""
        activeConversationUserEvent = acceptConversationRequest(
            transcript,
            origin: typedEventIdentifier == nil ? .voice : .typed,
            eventIdentifier: typedEventIdentifier ?? UUID().uuidString, threadRootID: voiceThreadRootID)
        activeReplyOrigin = .assistant
        activeConversationPlannerTranscript = transcript
        activeConversationAssistantEventIdentifier = UUID().uuidString
        activeConversationVisibleAssistantText = ""
        lastConversationAssistantEventIdentifier = nil
    }

    func presentVoiceConversationPreviewIfCurrentTurn(_ turnLease: PaceTurnLease) {
        guard isActiveTurn(turnLease), let userEvent = activeConversationUserEvent,
            userEvent.origin == .voice,
            lastPresentedVoiceConversationEventIdentifier != userEvent.eventID
        else { return }
        lastPresentedVoiceConversationEventIdentifier = userEvent.eventID
        conversationPanelPresentationRequests.send(.preview)
    }

    func interruptConversationRequest() {
        let preservesOriginalHistory = replayPreservesOriginalConversationHistory
        replayPreservesOriginalConversationHistory = false
        guard let userEvent = activeConversationUserEvent else { return }
        if !preservesOriginalHistory {
            commitInterruptedAssistantPrefix()
            if conversationRecorder.event(withIdentifier: userEvent.eventID)?.deliveryState == .accepted {
                conversationRecorder.updateDeliveryState(.cancelled, eventIdentifier: userEvent.eventID)
            }
        }
        activeConversationVisibleAssistantText = ""
        activeReplyOrigin = .assistant
        activeConversationUserEvent = nil
        activeConversationPlannerTranscript = nil
        activeConversationScreenSuggestionContext = nil
        activeConversationAssistantEventIdentifier = nil
        lastConversationAssistantEventIdentifier = nil
        liveSpeechDraft = ""
    }

    func commitInterruptedAssistantPrefix() {
        guard let userEvent = activeConversationUserEvent else { return }
        let visiblePrefix =
            (activeConversationVisibleAssistantText.isEmpty
            ? streamingSentenceTTSPipeline.inFlightStreamedText : activeConversationVisibleAssistantText)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !visiblePrefix.isEmpty {
            let eventIdentifier = activeConversationAssistantEventIdentifier ?? UUID().uuidString
            conversationRecorder.record(
                ConversationEvent(
                    eventID: eventIdentifier,
                    turnID: userEvent.turnID, role: .pace, origin: activeReplyOrigin, text: visiblePrefix,
                    deliveryState: .interrupted))
        } else if let lastConversationAssistantEventIdentifier,
            ttsClient.isPlaying || voiceState == .responding
        {
            // The complete text remains visible even when playback stopped early.
            conversationRecorder.updateDeliveryState(
                .interrupted,
                eventIdentifier: lastConversationAssistantEventIdentifier)
        }
        activeConversationVisibleAssistantText = ""
        activeConversationAssistantEventIdentifier = UUID().uuidString
    }

    func updateAssistantStreamingText(_ text: String) {
        guard activeConversationLanguageMode != .japanesePractice else { return }
        activeConversationVisibleAssistantText =
            text == "…"
            ? ""
            : StreamingSentenceTTSPipeline.computeSpeakableSafePrefix(from: text, requiresCompleteSentence: false)
        responseOverlayManager.updateStreamingText(text)
    }

    @discardableResult
    func recordAssistantNarration(
        _ text: String, origin: ConversationEvent.Origin = .assistant,
        eventIdentifier: String = UUID().uuidString,
        turnIdentifier: String? = nil, recordedAt: Date = Date(),
        plannerContext: String = "", recordsDerivedMemory: Bool = true,
        speechRequest: PaceSpeechRequest? = nil,
        generatedImagePreviewID: UUID? = nil
    ) -> String {
        let event = ConversationEvent(
            eventID: eventIdentifier, turnID: turnIdentifier,
            role: .pace, origin: origin, text: text, createdAt: recordedAt, speechRequest: speechRequest,
            generatedImagePreviewID: generatedImagePreviewID)
        let isNewEvent = conversationRecorder.event(withIdentifier: eventIdentifier) == nil
        let recorded = conversationRecorder.record(event)
        if recorded.threadRootID == nil, recordsDerivedMemory, recordsDerivedConversationMemory,
            isNewEvent && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            let displacedTurnPair = threadMemory.record(
                userTurn: plannerContext, assistantTurn: text,
                turnId: eventIdentifier, now: recordedAt)
            persistThreadMemorySnapshot()
            if let displacedTurnPair {
                scheduleDetachedThreadSummarizationCall(displacedTurnPair: displacedTurnPair, recordedAt: recordedAt)
            }
        }
        refreshLocalRetrievalPublishedState()
        return eventIdentifier
    }

    func recordConversationTurn(
        userTranscript: String,
        assistantResponse: String,
        userEventIdentifier: String? = nil,
        recordsAssistantEvent: Bool = true,
        recordsAssistantDerivedMemory: Bool = true,
        assistantOrigin: ConversationEvent.Origin = .assistant,
        powerCatalog: PaceChatPowerCatalog? = nil
    ) {
        let isRemoteResponse = activePacePadTurnIdentifier != nil
        let visibleAssistantResponse = conversationDisplayText(for: assistantResponse)
        let spokenRequest = conversationSpeechRequest(for: assistantResponse)
        let ownsActiveStream = userEventIdentifier == nil || userEventIdentifier == activeConversationUserEvent?.eventID
        if ownsActiveStream, let activePacePadTurnIdentifier {
            _ = pacePadOutputDelegate?.deliverAssistantResponse(
                turnIdentifier: activePacePadTurnIdentifier,
                spokenText: assistantResponse,
                usesOffDevicePlanner: activePacePadTurnUsesOffDevicePlanner
            )
            self.activePacePadTurnIdentifier = nil
            activePacePadTurnUsesOffDevicePlanner = false
        }
        if ownsActiveStream {
            activeReplyOrigin = .assistant
            liveSpeechDraft = ""
            streamingSentenceTTSPipeline.finalizeInFlightStreamedTextForTurn()
            activeConversationVisibleAssistantText = ""
        }
        let recordedAt = Date()
        let trimmedUserTranscript = userTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        let isGenuineUserTranscript =
            !trimmedUserTranscript.isEmpty
            && !trimmedUserTranscript.hasPrefix("(system)")
            && !trimmedUserTranscript.hasPrefix("(agent step ")
        let userEvent: ConversationEvent?
        if let userEventIdentifier,
            let acceptedEvent = conversationRecorder.event(withIdentifier: userEventIdentifier)
        {
            userEvent = acceptedEvent
        } else if isGenuineUserTranscript {
            if let activeConversationUserEvent,
                activeConversationUserEvent.text == trimmedUserTranscript
                    || activeConversationPlannerTranscript == userTranscript
            {
                userEvent = activeConversationUserEvent
            } else {
                userEvent = acceptConversationRequest(userTranscript, origin: .voice)
            }
        } else {
            userEvent = nil
        }
        let userTranscriptForMemory = userEvent?.text ?? userTranscript
        let stableTurnId = userEvent?.eventID ?? activeConversationUserEvent?.eventID ?? UUID().uuidString
        let speechAlreadyRecordedUserContext = ownsActiveStream && hasRecordedCurrentTurnSpeechUserContext
        let userTranscriptForDerivedMemory = speechAlreadyRecordedUserContext ? "" : userTranscriptForMemory
        let shouldExtractUserFacts =
            userEvent.map {
                extractedConversationUserEventIdentifiers.insert($0.eventID).inserted
            } ?? false
        if let userEvent {
            conversationRecorder.updateDeliveryState(.completed, eventIdentifier: userEvent.eventID)
        }
        let assistantEventIdentifier =
            (ownsActiveStream ? activeConversationAssistantEventIdentifier : nil) ?? UUID().uuidString
        if recordsAssistantEvent {
            conversationRecorder.record(
                ConversationEvent(
                    eventID: assistantEventIdentifier,
                    turnID: stableTurnId, role: .pace, origin: assistantOrigin, text: visibleAssistantResponse,
                    createdAt: recordedAt, speechRequest: spokenRequest, powerCatalog: powerCatalog))
        }
        if ownsActiveStream {
            if recordsAssistantEvent { lastConversationAssistantEventIdentifier = assistantEventIdentifier }
            activeConversationAssistantEventIdentifier = UUID().uuidString
        }
        if ownsActiveStream, recordsAssistantEvent, !isRemoteResponse,
            let activeConversationUserEvent, activeConversationUserEvent.eventID == userEvent?.eventID,
            !visibleAssistantResponse.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            revealRequestFeedback()
        }

        guard recordsDerivedConversationMemory else { return }
        let displacedTurnPair: PaceThreadTurnPair?
        if recordsAssistantDerivedMemory, conversationRecorder.event(withIdentifier: stableTurnId)?.threadRootID == nil
        {
            displacedTurnPair = threadMemory.record(
                userTurn: shouldExtractUserFacts ? userTranscriptForDerivedMemory : "",
                assistantTurn: assistantResponse, turnId: assistantEventIdentifier, now: recordedAt)
            refreshLocalRetrievalPublishedState()
            persistThreadMemorySnapshot()
        } else {
            displacedTurnPair = nil
        }
        let assistantResponseForFactExtraction = recordsAssistantDerivedMemory ? assistantResponse : ""
        guard shouldExtractUserFacts else {
            if let displacedTurnPair {
                scheduleDetachedThreadSummarizationCall(displacedTurnPair: displacedTurnPair, recordedAt: recordedAt)
            }
            return
        }
        let frontmostAppName = NSWorkspace.shared.frontmostApplication?.localizedName
        // 1. Fast pattern extractor — inline, sub-millisecond.
        let patternExtractedFacts = episodicPatternExtractor.extractFacts(
            from: userTranscriptForMemory,
            assistantText: assistantResponseForFactExtraction,
            frontmostApplicationName: frontmostAppName,
            sourceTurnId: stableTurnId
        )
        recordExtractedEpisodicFacts(patternExtractedFacts, turnId: stableTurnId)
        refreshLocalRetrievalPublishedState()

        // 2. LLM-backed extractor — DETACHED. Never awaited by the
        //    user-facing pipeline. Apple FM is in-process, ~0 RAM
        //    delta. LM Studio fallback is loopback-only. Either
        //    failure is silent — episodic memory is best-effort.
        scheduleDetachedEpisodicLLMExtractionCall(
            userTranscript: userTranscriptForMemory,
            assistantSpokenText: assistantResponseForFactExtraction,
            frontmostAppName: frontmostAppName,
            turnId: stableTurnId,
            intentRoute: lastIntentRouteForEpisodicExtraction
        )

        // Dual-write the turn into the unified memory index (ships dark).
        if recordsAssistantDerivedMemory, conversationRecorder.event(withIdentifier: stableTurnId)?.threadRootID == nil
        {
            recordUnifiedMemoryTurn(
                userTranscript: userTranscriptForDerivedMemory,
                assistantResponse: assistantResponse,
                turnId: speechAlreadyRecordedUserContext && recordsAssistantEvent
                    ? assistantEventIdentifier : stableTurnId,
                recordedAt: recordedAt
            )
        }

        guard let displacedTurnPair else { return }
        scheduleDetachedThreadSummarizationCall(
            displacedTurnPair: displacedTurnPair,
            recordedAt: recordedAt
        )
    }

    /// Mirrors the existing detached episodic-fact-extractor pattern:
    /// summarization is fire-and-forget on a utility-priority detached
    /// task. The user-facing planner turn NEVER awaits this. The
    /// version snapshot captured BEFORE the FM call lets
    /// `PaceThreadMemory.applySummaryUpdate` drop out-of-order arrivals
    /// when the user fires multiple turns faster than the summarizer
    /// completes.
    func scheduleDetachedThreadSummarizationCall(
        displacedTurnPair: PaceThreadTurnPair,
        recordedAt: Date
    ) {
        let priorSummaryForCall = threadMemory.currentSummaryText()
        let reservedSummaryVersion = threadMemory.reserveNextSummaryVersion()
        let summarizerInput = PaceThreadSummarizerInput(
            priorSummary: priorSummaryForCall,
            displacedTurnPair: displacedTurnPair,
            sessionStartedAt: recordedAt,
            frontmostApplicationName: NSWorkspace.shared.frontmostApplication?.localizedName
        )
        let summarizerForThisCall = threadSummarizerClient
        Task.detached(priority: .utility) { [weak self] in
            do {
                let updatedSummaryText = try await summarizerForThisCall.updatedSummary(
                    for: summarizerInput
                )
                await MainActor.run { [weak self] in
                    self?.threadMemory.applySummaryUpdate(
                        summary: updatedSummaryText,
                        summaryVersion: reservedSummaryVersion,
                        updatedAt: Date()
                    )
                    self?.persistThreadMemorySnapshot()
                }
            } catch {
                // Summarizer failure leaves the prior summary in
                // place. No retry storm — the next turn will trigger
                // a fresh call with the next displaced pair.
                print("⚠️ Thread summarizer call failed: \(error)")
            }
        }
    }

    /// Passes a batch of newly-extracted facts through the
    /// `PaceEpisodicFactStore` (dedup + tombstone gates + 200-fact
    /// LRU cap) and writes the surviving documents into the local
    /// retrieval index. Confidence threshold ≥0.7 is applied here so
    /// callers don't have to.
    func recordExtractedEpisodicFacts(
        _ rawFacts: [PaceEpisodicFact],
        turnId: String
    ) {
        let highConfidenceFacts = rawFacts.filter { $0.confidence >= 0.7 }
        guard !highConfidenceFacts.isEmpty else { return }
        let appliedOutcomes = episodicFactStore.applyBatch(highConfidenceFacts)
        let survivingFacts = appliedOutcomes.compactMap { (fact, outcome) -> PaceEpisodicFact? in
            switch outcome {
            case .inserted, .replaced, .appended:
                return fact
            case .skippedBecauseOfTombstone:
                return nil
            }
        }
        // For replacements, drop the previous fact's retrieval doc
        // so the store never carries two `(subject, predicate)`
        // rows when the dedup policy said "replace".
        var replacedPreviousFactIds: [String] = []
        for (_, outcome) in appliedOutcomes {
            if case .replaced(let previousFactId) = outcome {
                localRetriever.removeEpisodicFactDocument(withId: previousFactId)
                replacedPreviousFactIds.append(previousFactId)
            }
        }
        if !survivingFacts.isEmpty {
            localRetriever.recordEpisodicFacts(survivingFacts)
        }
        // Dual-write the same facts into the unified memory index (ships dark).
        upsertUnifiedMemoryFacts(
            survivingFacts,
            replacedPreviousFactIds: replacedPreviousFactIds
        )
    }

    /// Fires the LLM-backed episodic extractor on a DETACHED utility
    /// task. The user-facing TTS/planner pipeline NEVER awaits this.
    /// Apple FM is in-process and adds ~0 RAM delta; LM Studio is
    /// loopback-only via `PaceLocalEndpointGuard`. Per the PRD only
    /// `.pureKnowledge | .screenDescription | .chitchat` turns are
    /// extracted from — `.screenAction` and `.phoneLargeModel` turns
    /// are commands, not durable facts.
    func scheduleDetachedEpisodicLLMExtractionCall(
        userTranscript: String,
        assistantSpokenText: String,
        frontmostAppName: String?,
        turnId: String,
        intentRoute: PaceIntent
    ) {
        let intentIsEligibleForExtraction: Bool
        switch intentRoute {
        case .pureKnowledge, .screenDescription, .chitchat, .unknown, .research:
            // `.unknown` runs the full pipeline anyway; we let it
            // through so an unclassified turn doesn't silently drop
            // an extractable fact. Research turns are knowledge-style
            // so their summarized output is fact-extractable too.
            intentIsEligibleForExtraction = true
        case .screenAction, .phoneLargeModel, .lowConfidenceEscalation:
            intentIsEligibleForExtraction = false
        }
        guard intentIsEligibleForExtraction else { return }
        let extractorForThisCall = episodicLLMFactExtractor
        Task.detached(priority: .utility) { [weak self] in
            let extractedFacts = await extractorForThisCall.extract(
                userTranscript: userTranscript,
                assistantSpokenText: assistantSpokenText,
                frontmostAppName: frontmostAppName,
                turnId: turnId
            )
            guard !extractedFacts.isEmpty else { return }
            await MainActor.run { [weak self] in
                self?.recordExtractedEpisodicFacts(extractedFacts, turnId: turnId)
                self?.refreshLocalRetrievalPublishedState()
            }
        }
    }

    /// User-facing API for Settings → Memory → Delete fact. Adds a
    /// 30-day tombstone (via `PaceEpisodicFactStore`) AND removes
    /// the retrieval document so the LOCAL CONTEXT block stops
    /// showing the fact immediately.
    func deleteEpisodicFact(withIdentifier factId: String) {
        guard let _ = episodicFactStore.deleteFact(withIdentifier: factId) else { return }
        localRetriever.removeEpisodicFactDocument(withId: factId)
        // Cascade into the unified index so semantic recall also stops
        // surfacing the deleted fact (same id as the episodic identifier).
        tombstoneUnifiedMemoryEntry(id: factId)
        refreshLocalRetrievalPublishedState()
    }

    /// User-facing API for Settings → Memory → Reset all. Tombstones
    /// every currently-stored fact for 30 days and clears the
    /// retrieval bucket.
    func resetAllEpisodicMemory() {
        episodicFactStore.resetAll()
        localRetriever.clearDocuments(forSource: .episodicMemory)
        // Cascade into the unified index so semantic recall and the
        // episodic roster stay in lockstep after a reset.
        tombstoneAllUnifiedMemoryFacts()
        refreshLocalRetrievalPublishedState()
    }

    /// Drops state if the idle threshold elapsed AND journals one
    /// line into `paceHistory` so "what did we talk about earlier?"
    /// can recall via the existing keyword retriever. The summary
    /// text itself is NEVER journaled — only the session id and the
    /// lifecycle cause.
    func evaluateThreadIdleAndResetIfNeeded(now: Date) {
        guard
            let sessionEndCause = threadMemory.sessionDidIdle(
                now: now, lastUserInteractionAt: diagramOverlayController.lastUserInteractionAt
            )
        else {
            return
        }
        let endingSessionId = threadMemory.currentSessionId
        diagramOverlayController.dismiss()
        imageOverlayController.dismiss()
        threadMemory.resetSession(cause: sessionEndCause, now: now)
        // Mirror the now-empty live state to disk so a relaunch after an
        // idle-while-running reset starts fresh rather than resurrecting
        // the conversation the idle gate just decided to drop.
        persistThreadMemorySnapshot()
        let causeDisplayName: String
        switch sessionEndCause {
        case .idleTimeout:
            causeDisplayName = "idleTimeout"
        case .userReset:
            causeDisplayName = "userReset"
        }
        localRetriever.recordPaceHistory(
            userTranscript: "session ended (cause: \(causeDisplayName))",
            assistantResponse: "session \(endingSessionId) ended",
            now: now
        )
        refreshLocalRetrievalPublishedState()
    }

    /// Public surface for the Settings "Reset thread now" button.
    func resetThreadMemoryNow() {
        let now = Date()
        let endingSessionId = threadMemory.currentSessionId
        diagramOverlayController.dismiss()
        imageOverlayController.dismiss()
        threadMemory.resetSession(cause: .userReset, now: now)
        PaceUserPreferencesStore.setDate(now, for: .replyThreadContextResetDate, defaults: watchModeDefaults)
        // Reset only the persisted thread snapshot. Conversation history, saved
        // images and Codex-managed artifacts have separate retention boundaries.
        threadMemoryStore.clear()
        localRetriever.recordPaceHistory(
            userTranscript: "session ended (cause: userReset)",
            assistantResponse: "session \(endingSessionId) ended",
            now: now
        )
        refreshLocalRetrievalPublishedState()
    }

    /// Settings debug surface: returns the raw summary text + version
    /// counter so the user can audit what the planner is being told.
    func currentThreadMemorySummarySnapshot() -> (summaryText: String?, summaryVersion: Int) {
        return (
            summaryText: threadMemory.currentSummaryText(),
            summaryVersion: threadMemory.currentSummaryVersionValue()
        )
    }
}
