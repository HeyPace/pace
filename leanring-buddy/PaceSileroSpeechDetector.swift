import Foundation
import SileroVAD

nonisolated enum PaceSileroSpeechDetector {
    // Only one caller can own the cached model. Overlapping captures get a
    // separate instance so finalization never waits on a partial decode.
    private static let lock = NSLock()
    private nonisolated(unsafe) static var idleDetector: SileroVAD?

    // Short PTT utterances need speech confirmation, not amplitude heuristics.
    // Keep original audio intact; the classifier only rejects all-silence input.
    static func containsSpeech(
        in samples: [Float], minimumProbability: Float = 0.35, minimumConsecutiveFrames: Int = 2
    ) throws -> Bool {
        let onset = try speechStart(
            in: samples, minimumProbability: minimumProbability, minimumConsecutiveFrames: minimumConsecutiveFrames)
        return onset != nil
    }

    static func speechStart(
        in samples: [Float], minimumProbability: Float = 0.35, minimumConsecutiveFrames: Int = 2
    ) throws -> Int? {
        guard !samples.isEmpty else { return nil }
        let cached = lock.withLock {
            defer { idleDetector = nil }
            return idleDetector
        }
        let detector = try cached ?? SileroVAD()
        let detected = try detectSpeech(
            in: samples, detector: detector, minimumProbability: minimumProbability,
            minimumConsecutiveFrames: minimumConsecutiveFrames)
        detector.reset()
        lock.withLock {
            if idleDetector == nil { idleDetector = detector }
        }
        return detected
    }

    private static func detectSpeech(
        in samples: [Float], detector: SileroVAD, minimumProbability: Float, minimumConsecutiveFrames: Int
    ) throws -> Int? {
        var speechFrames = 0
        var offset = 0
        while offset < samples.count {
            let end = min(offset + SileroVAD.chunkSize, samples.count)
            var chunk = Array(samples[offset..<end])
            chunk.append(contentsOf: repeatElement(0, count: SileroVAD.chunkSize - chunk.count))
            let probability = try detector.process(chunk)
            speechFrames = probability >= minimumProbability ? speechFrames + 1 : 0
            if speechFrames >= minimumConsecutiveFrames {
                return offset - (speechFrames - 1) * SileroVAD.chunkSize
            }
            offset = end
        }
        return nil
    }
}
