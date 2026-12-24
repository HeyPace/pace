import Foundation
import Testing

@testable import Pace

@MainActor @Suite(.serialized)
struct PaceNewsReaderTests {
    private static let frontPage = """
        <html><head></head><body><table>
        <tr id="20"><td><span class="rank">1.</span><span class="titleline"><a>Other</a></span></td></tr>
        <tr id="42"><td><span class="rank">2.</span><span class="titleline"><a href="https://example.org/">
        Mac &amp; Linux updates</a></span></td></tr>
        </table></body></html>
        """
    @Test func interruptedExternalTextStaysOutOfPlannerHistory() throws {
        let (root, manager, _, _) = try PacePowerManagerTests().fixture()
        defer {
            manager.cancelActiveTurnTasks()
            try? FileManager.default.removeItem(at: root)
        }
        manager.beginConversationRequest("read the comments")
        manager.activeReplyOrigin = .newsReading
        manager.activeConversationVisibleAssistantText = "Words from a stranger"
        manager.interruptConversationRequest()
        let reading = try #require(manager.chatSession.userFacingMessages.last { $0.origin == .newsReading })
        #expect(manager.chatSession.plannerHistory(forThreadRootID: reading.id, excludingTurnID: nil).isEmpty)
        #expect(manager.activeReplyOrigin == .assistant)
    }

    @Test func exactSpokenSequenceUsesOneDestinationPerTurnAndReadsOnlyTheRequestedText() async throws {
        let helper = PacePowerManagerTests()
        let (root, manager, _, speech) = try helper.fixture()
        defer {
            manager.cancelActiveTurnTasks()
            try? FileManager.default.removeItem(at: root)
        }
        let planner = PacePowerManagerTests.Author()
        manager.plannerClient = planner
        manager.textOnlyPlannerClient = planner
        manager.captureScreensForPlanner = {
            Issue.record("Unexpected screen capture")
            return []
        }
        var destinations: [String] = []
        manager.actionExecutor.websiteDispatchOverride = { url in
            destinations.append(url.absoluteString)
            return true
        }
        let frontPage = Self.frontPage
        manager.newsReader.fetch = { url in
            switch url.absoluteString {
            case "https://news.ycombinator.com/": return Data(frontPage.utf8)
            case "https://hacker-news.firebaseio.com/v0/item/42.json":
                return Data(#"{"type":"story","id":42,"kids":[7,8,9]}"#.utf8)
            case "https://hacker-news.firebaseio.com/v0/item/7.json":
                try await Task.sleep(for: .milliseconds(10))
                return Data(#"{"type":"comment","parent":42,"id":7,"text":"I’ve <i>tried</i> it."}"#.utf8)
            case "https://hacker-news.firebaseio.com/v0/item/8.json":
                return Data(#"{"type":"comment","parent":42,"id":8,"text":"Another perspective."}"#.utf8)
            default: throw URLError(.badURL)
            }
        }
        func run(_ text: String) async {
            helper.begin(text, manager: manager)
            await manager.sendTranscriptToPlannerWithScreenshotAsync(
                transcript: text, turnLease: manager.turnLeaseRegistry.currentLease)
            await manager.currentResponseTask?.value
        }
        await run("Open Hacker News and Read Me The Second News")
        #expect(manager.previousNewsStory?.id == 42)
        #expect(speech.spokenTexts == ["Mac & Linux updates"])
        await run("Click on it and read me the comments also")
        #expect(destinations == ["https://news.ycombinator.com/", "https://news.ycombinator.com/item?id=42"])
        let reply = speech.spokenTexts.dropFirst().joined(separator: " ")
        #expect(reply.contains("I’ve tried it.") && reply.contains("Another perspective."))
        let first = try #require(reply.range(of: "I’ve tried it."))
        let second = try #require(reply.range(of: "Another perspective."))
        #expect(first.lowerBound < second.lowerBound)
        let reading = try #require(manager.chatSession.userFacingMessages.last { $0.origin == .newsReading })
        let history = manager.chatSession.plannerHistory(forThreadRootID: reading.id, excludingTurnID: nil)
        #expect(history.isEmpty)
        #expect(planner.calls == 0)
        manager.previousNewsStory?.expiry = .now
        await run("Click on it and read me the comments also")
        #expect(destinations.count == 2 && planner.calls == 0)
        #expect(manager.previousNewsStory == nil)
        manager.actionExecutor.websiteDispatchOverride = { _ in false }
        await run("Open HN and read me the 2nd headline.")
        #expect(manager.previousNewsStory == nil)
        #expect(manager.currentTurnHUDState.status == .failed)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["PACE_TEST_PUBLIC_NEWS"] == "1"))
    func liveHeadlineAndDiscussionWithoutDesktopInput() async throws {
        let helper = PacePowerManagerTests()
        let (root, manager, _, speech) = try helper.fixture()
        defer {
            manager.cancelActiveTurnTasks()
            try? FileManager.default.removeItem(at: root)
        }
        var destinations: [URL] = []
        manager.actionExecutor.websiteDispatchOverride = { url in
            destinations.append(url)
            return true
        }
        let planner = PacePowerManagerTests.Author()
        manager.plannerClient = planner
        manager.textOnlyPlannerClient = planner
        manager.captureScreensForPlanner = {
            Issue.record("Unexpected screen capture")
            return []
        }
        func run(_ text: String) async {
            let start = Date()
            helper.begin(text, manager: manager)
            await manager.sendTranscriptToPlannerWithScreenshotAsync(
                transcript: text, turnLease: manager.turnLeaseRegistry.currentLease)
            await manager.currentResponseTask?.value
            print("Public news routing milliseconds", Int(-start.timeIntervalSinceNow * 1000))
        }
        await run("Open Hacker News and Read Me The Second News")
        let story = try #require(manager.previousNewsStory)
        #expect(!speech.spokenTexts.isEmpty)
        let previousCount = speech.spokenTexts.count
        await run("Click on it and read me the comments also")
        #expect(destinations.count == 2)
        #expect(destinations.last?.absoluteString == PaceNewsReader.Request.comments(story.id).destination)
        #expect(speech.spokenTexts.dropFirst(previousCount).joined().contains("Comment 1"))
        #expect(planner.calls == 0)
    }

    @Test func rejectsMissingRanksUnrelatedPagesAndStaleReferences() async throws {
        let source = Self.frontPage
        let reader = PaceNewsReader { _ in Data(source.utf8) }
        await #expect(throws: URLError.self) { try await reader.read(.story(3)) }
        let wrongParent = PaceNewsReader { url in
            if url.lastPathComponent == "55.json" { return Data(#"{"type":"story","id":55,"kids":[5]}"#.utf8) }
            return Data(#"{"type":"comment","parent":99,"id":5,"text":"Wrong discussion"}"#.utf8)
        }
        await #expect(throws: URLError.self) { try await wrongParent.read(.comments(55)) }
        let previous = PaceNewsReader.Reference(id: 42, thread: "topic")
        let expired = PaceNewsReader.Reference(id: 42, thread: "topic", expiry: .now)
        let command = "read the comments"
        #expect(PaceNewsReader.parse(command, previous: previous, thread: "topic") == .comments(42))
        #expect(PaceNewsReader.parse(command, previous: expired, thread: "topic") == nil)
        #expect(PaceNewsReader.parse(command, previous: previous, thread: nil) == nil)
        #expect(PaceNewsReader.parse("open hn and read me the 2nd headline", previous: nil, thread: nil) == .story(2))
        for text in [
            "don't open hn and read me the first headline", "open hacker news and read me the second news and vote",
            "open hn and read me the 31st item", "read the comments and reply", "open hacker news",
        ] {
            #expect(PaceNewsReader.parse(text, previous: previous, thread: "topic") == nil)
        }
    }
}
