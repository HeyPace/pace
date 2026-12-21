import AVFoundation
import Foundation
import Testing

@testable import Pace

// scripts/benchmark-transcription.py supplies synthetic speech. No microphone or command executor.
struct PaceSpeechReplayTests {
    private struct Update: Sendable {
        let time = ContinuousClock.now
        let text: String
        let final: Bool
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["PACE_SPEECH_REPLAY"] != nil), .timeLimit(.minutes(5)))
    func replaySpeech() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["PACE_SPEECH_REPLAY"])
        let directory = URL(fileURLWithPath: path)
        let provider = WhisperKitTranscriptionProvider()
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let manifest = try String(contentsOf: directory.appendingPathComponent("cases"), encoding: .utf8)
        for (index, line) in manifest.split(separator: "\n").enumerated() {
            let fields = line.split(separator: " ")
            try #require(fields.count == 2)
            let delay = try #require(Int(fields[0]))
            try #require((0...2_000).contains(delay))
            let file = directory.appendingPathComponent("\(index).aiff")
            let speech = try PaceAudioFileTranscriber.decodeAudioToMonoFloatSamplesAt16kHz(fileURL: file)
            let samples = Array(repeating: Float.zero, count: delay * 16) + speech
            let phrases = await MainActor.run {
                PaceTranscriptionContextualPhraseBuilder.phrasesForCurrentTurn(
                    frontmostApplicationName: "Safari",
                    additionalTerms: fields[1] == "1" ? ["Bouncing Ball", "Morning Brief"] : [],
                    compactEnglishPrompt: true)
            }
            let (updates, continuation) = AsyncThrowingStream.makeStream(of: Update.self)
            let draft: (String) -> Void = { continuation.yield(Update(text: $0, final: false)) }
            let session = try await provider.startStreamingSession(
                contextualPhrases: phrases, onTranscriptUpdate: draft,
                onFinalTranscriptReady: {
                    continuation.yield(Update(text: $0, final: true))
                    continuation.finish()
                }, onError: { continuation.finish(throwing: $0) })
            defer { session.cancel() }
            let display = try #require(session as? PaceDisplayDraftSession)
            display.setDisplayDraftHandler(draft)
            let start = ContinuousClock.now
            for offset in stride(from: 0, to: samples.count, by: 341) {
                let count = min(341, samples.count - offset)
                let buffer = try #require(
                    AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)))
                buffer.frameLength = AVAudioFrameCount(count)
                let channel = try #require(buffer.floatChannelData?.pointee)
                for position in 0..<count { channel[position] = samples[offset + position] }
                try await Task.sleep(until: start + .seconds(Double(offset + count) / 16_000), clock: .continuous)
                session.appendAudioBuffer(buffer)
            }
            let release = ContinuousClock.now
            session.requestFinalTranscript()
            for try await update in updates {
                let origin = update.final ? release : start + .milliseconds(delay)
                let elapsed = origin.duration(to: update.time).components
                let milliseconds = elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000
                let words = update.text.components(separatedBy: .newlines).joined(separator: " ")
                print("PACE_REPLAY|\(index)|\(update.final ? "final" : "draft")|\(milliseconds)|\(words)")
            }
        }
    }
}
