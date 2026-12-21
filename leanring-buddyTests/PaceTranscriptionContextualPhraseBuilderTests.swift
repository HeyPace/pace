//
//  PaceTranscriptionContextualPhraseBuilderTests.swift
//  leanring-buddyTests
//

import Testing

@testable import Pace

@MainActor
struct PaceTranscriptionContextualPhraseBuilderTests {
    @Test func includesFrontmostApplicationAndToolNames() async throws {
        let phrases = PaceTranscriptionContextualPhraseBuilder.phrasesForCurrentTurn(
            frontmostApplicationName: "Cursor",
            additionalTerms: []
        )

        #expect(phrases.contains("Cursor"))
        #expect(phrases.contains("open_app"))
        #expect(phrases.contains("open app"))
        #expect(phrases.contains("set_value"))
        #expect(phrases.contains("set value"))
    }

    @Test func removesDuplicatePhrasesCaseInsensitively() async throws {
        let phrases = PaceTranscriptionContextualPhraseBuilder.uniquePhrases([
            "Raycast",
            " raycast ",
            "RAYCAST",
            "Pace"
        ])

        #expect(phrases == ["Raycast", "Pace"])
    }

    @Test func compactEnglishPromptKeepsSavedNamesAndActiveAppWithoutToolAliases() {
        let names = (1...24).map { "My Workflow \($0)" }
        let phrases = PaceTranscriptionContextualPhraseBuilder.phrasesForCurrentTurn(
            frontmostApplicationName: "Cursor", additionalTerms: names, compactEnglishPrompt: true)
        #expect(Array(phrases.prefix(names.count + 1)) == ["Pace"] + names)
        #expect(phrases.contains("Cursor") && phrases.contains("Hacker News"))
        #expect(phrases.contains("GitHub pull requests"))
        #expect(!phrases.contains("open_app"))
    }

    @Test func capsPhraseCount() async throws {
        let additionalTerms = (0..<200).map { "term-\($0)" }
        let phrases = PaceTranscriptionContextualPhraseBuilder.phrasesForCurrentTurn(
            frontmostApplicationName: "Cursor",
            additionalTerms: additionalTerms
        )

        #expect(phrases.count == PaceTranscriptionContextualPhraseBuilder.maximumPhraseCount)
    }
    @Test func savedNamesSurviveTheBoundedVocabularyBeforeGenericToolTerms() {
        let phrases = PaceTranscriptionContextualPhraseBuilder.phrasesForCurrentTurn(
            frontmostApplicationName: "Cursor", additionalTerms: ["Bouncing Ball", "Bounce Coach"])
        #expect(phrases.contains("Bouncing Ball"))
        #expect(phrases.contains("Bounce Coach"))
        #expect(Array(phrases.prefix(5)) == ["Pace", "Bouncing Ball", "Bounce Coach", "Hacker News", "GitHub"])
        #expect((phrases.firstIndex(of: "Bouncing Ball") ?? Int.max) < (phrases.firstIndex(of: "open_app") ?? Int.max))
        #expect(phrases.count <= PaceTranscriptionContextualPhraseBuilder.maximumPhraseCount)
    }

}
