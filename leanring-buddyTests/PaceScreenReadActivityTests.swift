import Foundation
import Testing

@testable import Pace

@MainActor
struct PaceScreenReadActivityTests {
    @Test func recognizesOnlyFreshMatchingFramesAndRespectsClear() async throws {
        actor Counter {
            var calls = 0
            func next() -> [RecognizedTextBox] {
                calls += 1
                return [RecognizedTextBox(text: String(calls), pixelBoundingBox: [0, 0, 1, 1])]
            }
        }
        let counter = Counter()
        let client = PaceVisionOCRClient { _, _, _ in await counter.next() }
        func read(_ byte: UInt8, width: Int = 2, height: Int = 2) async throws -> String? {
            try await client.recognizeText(
                in: Data([byte]), screenshotWidthInPixels: width, screenshotHeightInPixels: height
            ).first?.text
        }
        #expect(try await read(1) == "1")
        #expect(try await read(1) == "1")
        #expect(try await read(2) == "2")
        #expect(try await read(2, width: 3) == "3")
        #expect(try await read(2, width: 3, height: 4) == "4")
        client.clearRecognizedText()
        #expect(try await read(2, width: 3, height: 4) == "5")
    }

    @Test func overlappingReadsRemainVisibleUntilTheLastReadEnds() {
        let activity = PaceScreenReadActivity()
        #expect(!activity.isReading)
        let firstReadIdentifier = activity.beginReading()
        let secondReadIdentifier = activity.beginReading()
        activity.endReading(firstReadIdentifier)
        #expect(activity.isReading)
        activity.endReading(firstReadIdentifier)
        #expect(activity.isReading)
        activity.endReading(secondReadIdentifier)
        #expect(!activity.isReading)
    }

    @Test func failedReadClearsItsIndicatorWithoutAVisualDelay() async {
        enum FixtureError: Error { case unavailable }
        let activity = PaceScreenReadActivity()
        do {
            try await activity.whileReading {
                #expect(activity.isReading)
                throw FixtureError.unavailable
            }
            Issue.record("Expected the read failure")
        } catch {
            #expect(!activity.isReading)
        }
    }

    @Test func cancelledReadReleasesOnlyItsOwnActivity() async {
        let activity = PaceScreenReadActivity()
        let otherReadIdentifier = activity.beginReading()
        let readingTask = Task {
            try await activity.whileReading {
                try Task.checkCancellation()
            }
        }
        readingTask.cancel()
        do {
            try await readingTask.value
            Issue.record("Expected cancellation")
        } catch {
            #expect(error is CancellationError)
        }
        #expect(activity.isReading)
        activity.endReading(otherReadIdentifier)
        #expect(!activity.isReading)
    }
}
