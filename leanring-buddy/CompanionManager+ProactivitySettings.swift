//
//  CompanionManager+ProactivitySettings.swift
//  leanring-buddy
//
//  Extracted from CompanionManager.swift (god-class decomposition Phase A5):
//  always-listening toggle, proactive nudge generator toggles, and proactivity profile setter.
//

import Foundation
import Speech

@MainActor
extension CompanionManager {

    // MARK: - Proactivity profile

    // Wake detection uses Apple Speech even when dictation uses WhisperKit.
    static func needsWakeSpeechPermission(
        status: SFSpeechRecognizerAuthorizationStatus = SFSpeechRecognizer.authorizationStatus()
    ) -> Bool {
        status != .authorized
    }

    @discardableResult
    func setAlwaysListeningEnabled(_ enabled: Bool) -> Bool {
        if enabled && !hasMicrophonePermission {
            requestMicrophoneAccess()
            return false
        }
        if enabled && Self.needsWakeSpeechPermission() {
            requestSpeechRecognitionPermission()
            return false
        }
        isAlwaysListeningEnabled = enabled
        PaceUserPreferencesStore.setBool(enabled, for: .isAlwaysListeningEnabled)
        return true
    }
    func setFocusFatigueNudgesEnabled(_ enabled: Bool) {
        areFocusFatigueNudgesEnabled = enabled
        PaceUserPreferencesStore.setBool(enabled, for: .areFocusFatigueNudgesEnabled)
        proactivityPipeline.setGeneratorEnabled(
            identifier: proactivityPipeline.focusFatigueNudgeGeneratorIdentifier,
            enabled: enabled
        )
    }
    func setCalendarNudgesEnabled(_ enabled: Bool) {
        areCalendarNudgesEnabled = enabled
        PaceUserPreferencesStore.setBool(enabled, for: .areCalendarNudgesEnabled)
        proactivityPipeline.setGeneratorEnabled(
            identifier: proactivityPipeline.calendarPreMeetingNudgeGeneratorIdentifier,
            enabled: enabled
        )
        if !enabled {
            proactivityPipeline.removeQueuedProactiveUtterances(from: .calendarEvent)
        }
    }
    func setWatchObservationNudgesEnabled(_ enabled: Bool) {
        areWatchObservationNudgesEnabled = enabled
    }
    func setProactivityProfile(_ profile: PaceProactivityProfile) {
        proactivityProfile = profile
    }
}
