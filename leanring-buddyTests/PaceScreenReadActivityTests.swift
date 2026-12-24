import AppKit
import Foundation
import Testing

@testable import Pace

@MainActor
struct PaceScreenReadActivityTests {
    @Test func exactButtonsRequireASingleFinalCommand() {
        #expect(PaceAXLabelPressResolver.requestedButton("Click on Export CSV.") == "Export CSV")
        #expect(PaceAXLabelPressResolver.requestedButton("click Downloads") == "Downloads")
        for text in [
            "click", "don't click Send", "click A then B", "click Save or Delete", "click Send?",
            "click One, click Two", "click Send\nclick Delete",
        ] {
            #expect(PaceAXLabelPressResolver.requestedButton(text) == nil)
        }
        #expect(PaceFastActionCommandParser.parse(transcript: "click Downloads", isFinalTranscript: false) == nil)
    }

    @Test(.enabled(if: PaceScreenWatchSessionSnapshot.current().allowsScreenWatch, "Requires an unlocked Mac"))
    func exactButtonRejectsDuplicateDisabledAndRenamedTargets() throws {
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 400, height: 200),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.title = UUID().uuidString
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        let first = NSButton(title: "Export", target: nil, action: nil)
        let second = NSButton(title: "Export All", target: nil, action: nil)
        first.frame = NSRect(x: 0, y: 20, width: 120, height: 20)
        second.frame = NSRect(x: 0, y: 60, width: 120, height: 20)
        window.contentView?.addSubview(first)
        window.contentView?.addSubview(second)
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        var windows: CFTypeRef?
        let app = AXUIElementCreateApplication(getpid())
        let status = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windows)
        #expect(status == .success)
        let root = try #require(
            (windows as? [AXUIElement])?.first { element in
                var title: CFTypeRef?
                AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &title)
                return title as? String == window.title
            })
        func resolves() -> Bool {
            if case .matched = PaceAXLabelPressResolver.findButton("export", in: root) { return true }
            return false
        }
        #expect(resolves())
        second.title = "EXPORT"
        #expect(!resolves())
        second.title = "Export All"
        first.isEnabled = false
        #expect(!resolves())
        first.isEnabled = true
        first.title = "Save"
        #expect(!resolves())
    }

    @Test func lockedSessionRejectsButtonRouting() {
        guard !PaceScreenWatchSessionSnapshot.current().allowsScreenWatch else { return }
        guard case .unsafe = PaceAXLabelPressResolver.exactButton("Export") else {
            Issue.record("A locked session must not route clicks to the planner")
            return
        }
    }

    @Test func modelPreparationIsOptInAndDoesNotCacheTheSample() async throws {
        actor Calls {
            var frames: [Data] = []
            func record(_ data: Data) { frames.append(data) }
        }
        let calls = Calls()
        let client = PaceVisionOCRClient { data, _, _ in
            await calls.record(data)
            return []
        }
        #expect(client.warmModelIfEnabled(false) == nil)
        let task = try #require(client.warmModelIfEnabled(true))
        #expect(client.warmModelIfEnabled(true) == nil)
        await task.value
        let sample = try #require(await calls.frames.first)
        _ = try await client.recognizeText(in: sample, screenshotWidthInPixels: 480, screenshotHeightInPixels: 120)
        #expect(await calls.frames.count == 2)
    }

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
