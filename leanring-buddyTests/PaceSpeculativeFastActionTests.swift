//
//  PaceSpeculativeFastActionTests.swift
//  leanring-buddyTests
//
//  Parser matches are provisional until recognition delivers a final transcript.
//

import Foundation
import Testing
@testable import Pace

struct PaceSpeculativeFastActionTests {

    // MARK: - Fast-action parser on partials

    /// "open music" should match as a fast-action command even when
    /// passed as a partial transcript (no trailing punctuation).
    @Test
    func openMusic_matchesOnPartialTranscript() {
        let result = PaceFastActionCommandParser.parse(transcript: "open music")
        #expect(result != nil)
        #expect(result?.spokenText.contains("opening") == true)
    }

    /// "volume up" should match as a fast-action command.
    @Test
    func volumeUp_matchesOnPartialTranscript() {
        let result = PaceFastActionCommandParser.parse(transcript: "volume up")
        #expect(result != nil)
    }

    /// "volume down 3" should match with a magnitude.
    @Test
    func volumeDownWithMagnitude_matches() {
        let result = PaceFastActionCommandParser.parse(transcript: "volume down 3")
        #expect(result != nil)
    }

    /// A single word like "open" should NOT match — it's too ambiguous
    /// and could be the start of a longer command.
    @Test
    func singleWord_doesNotMatch() {
        // "open" alone doesn't match because the parser requires a
        // known application name or URL after "open".
        let result = PaceFastActionCommandParser.parse(transcript: "open")
        #expect(result == nil)
    }

    /// "undo that" should match as a fast-action command.
    @Test
    func undoThat_matches() {
        let result = PaceFastActionCommandParser.parse(transcript: "undo that")
        #expect(result != nil)
        #expect(result?.spokenText.contains("undo") == true)
    }

    /// A non-command phrase should NOT match.
    @Test
    func nonCommand_doesNotMatch() {
        let result = PaceFastActionCommandParser.parse(transcript: "what's the weather like")
        #expect(result == nil)
    }

    @MainActor @Test
    func matchingStablePrefixDoesNotFinalizeAnAction() {
        let manager = PacePushToTalkManager()
        var completions = 0
        manager.onTranscriptFinalized = { completions += 1 }
        manager.handlePartialTranscriptUpdate("open Music")
        manager.handlePartialTranscriptUpdate("open Music and")
        #expect(manager.latestStablePartialTranscript.lowercased().contains("open music"))
        #expect(!manager.hasReceivedFinalTranscript && completions == 0)
        manager.handleFinalTranscriptUpdate("open Music and Mail")
        #expect(manager.latestRecognizedText == "open Music and Mail")
        manager.finishCurrentDictationSessionIfNeeded(shouldSubmitFinalDraft: true)
        #expect(completions == 1)
    }

    // MARK: - LocalAgreement stabilizer

    /// The stabilizer should produce a stable prefix after two
    /// agreeing hypotheses.
    @Test
    func stabilizer_producesStablePrefixOnAgreement() {
        var stabilizer = PaceLocalAgreementStabilizer()
        _ = stabilizer.acceptHypothesis("open music")
        let stable = stabilizer.acceptHypothesis("open music")
        #expect(stable.contains("open music"))
    }

    /// The stabilizer should NOT produce a stable prefix when
    /// hypotheses disagree.
    @Test
    func stabilizer_doesNotProduceStablePrefixOnDisagreement() {
        var stabilizer = PaceLocalAgreementStabilizer()
        _ = stabilizer.acceptHypothesis("open music")
        let stable = stabilizer.acceptHypothesis("close safari")
        #expect(stable.isEmpty || !stable.contains("safari"))
    }

    /// The stabilizer should extend the stable prefix when new
    /// hypotheses agree on more words.
    @Test
    func stabilizer_extendsStablePrefixOnAgreement() {
        var stabilizer = PaceLocalAgreementStabilizer()
        _ = stabilizer.acceptHypothesis("open music")
        let stable1 = stabilizer.acceptHypothesis("open music and play")
        // "open music" should be the stable prefix (3 words agree)
        #expect(stable1.contains("open music"))
    }

    // MARK: - Case insensitivity

    /// The fast-action parser should be case-insensitive.
    @Test
    func parser_isCaseInsensitive() {
        let result = PaceFastActionCommandParser.parse(transcript: "OPEN MUSIC")
        #expect(result != nil)
    }

    /// The parser should handle wake-word prefixes.
    @Test
    func parser_handlesWakeWordPrefix() {
        let result = PaceFastActionCommandParser.parse(transcript: "hey pace open music")
        #expect(result != nil)
    }
}
