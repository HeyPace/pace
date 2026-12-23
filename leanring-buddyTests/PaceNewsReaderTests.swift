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
    private static let discussion = """
        <html><head></head><body><table>
        <tr id="42"><td><span class="titleline">Mac &amp; Linux updates</span></td></tr>
        <tr><td indent="0"></td><td><div class="commtext c00">I’ve tried it.</div></td></tr>
        <tr><td indent="1"></td><td><div class="commtext c00">Nested reply</div></td></tr>
        <tr><td indent="0"></td><td><div class="commtext c00">Another perspective.</div></td></tr>
        <tr><td indent="0"></td><td><div class="commtext c00">Third comment.</div></td></tr>
        </table></body></html>
        """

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
        let discussion = Self.discussion
        manager.newsReader.fetch = { url in
            switch url.absoluteString {
            case "https://news.ycombinator.com/": return Data(frontPage.utf8)
            case "https://news.ycombinator.com/item?id=42": return Data(discussion.utf8)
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
        #expect(!reply.contains("Nested reply") && !reply.contains("Third comment"))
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
        await #expect(throws: URLError.self) { try await reader.read(.comments(55)) }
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
