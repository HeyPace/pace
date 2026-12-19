import SwiftUI
import XCTest

@testable import Pace

@MainActor
final class PaceGlimmerTests: XCTestCase {
    func testUsesOnlyLocalModelAndLoopback() {
        let arguments = PaceGlimmerRuntime.arguments(port: 55221, alias: "test")
        XCTAssertTrue(arguments.contains("--offline"))
        XCTAssertTrue(arguments.contains("--no-webui"))
        XCTAssertTrue(arguments.contains("127.0.0.1"))
        XCTAssertTrue(arguments.contains(PaceGlimmerRuntime.modelURL.path))
        XCTAssertFalse(arguments.contains("--api-key"))
        XCTAssertFalse(PacePlannerMemoryVariant.glimmer30B.runsWithoutLocalPlannerRAM)
    }

    func testLiveGlimmerWhenRequested() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["PACE_TEST_GLIMMER"] == "1")
        defer { PaceGlimmerRuntime.shared.stop() }
        for actions in [false, false, true] {
            let planner = PaceGlimmerPlanner(actions: actions)
            let start = Date()
            var streamed = ""
            let result = try await planner.generateResponseStreaming(
                images: [],
                systemPrompt: actions
                    ? CompanionSystemPrompt.build(includeAgentMode: true, includeInteractiveDiagrams: true)
                    : CompanionSystemPrompt.buildTextOnly(includeInteractiveDiagrams: false),
                conversationHistory: [], userPrompt: actions ? "Open Music" : "What is the capital of France?",
                onTextChunk: { streamed = $0 })
            print("Glimmer smoke", actions, Date().timeIntervalSince(start), result.text.prefix(180))
            XCTAssertEqual(streamed, result.text)
            if actions {
                let parsed = PaceActionTagParser.parseActions(from: result.text)
                XCTAssertEqual(parsed.actions.count, 1)
                guard case .openApplication("Music") = parsed.actions.first else {
                    return XCTFail("Expected one executable Music action")
                }
            } else {
                XCTAssertTrue(result.text.lowercased().contains("paris"))
            }
        }
    }

    func testQuickControlsAtCompactWidths() throws {
        let manager = CompanionManager()
        for width in [320, 480, 640] {
            manager.isAlwaysListeningEnabled = width != 320
            manager.isWakeWordRunning = width == 480
            manager.activePlannerTier = width == 480 ? .museGlimmer : .cliDirect
            let view = HStack(spacing: 9) {
                Text("Main chat").font(.system(size: 12))
                Spacer()
                PacePowerSearchButton {}
                PaceChatQuickControls(companionManager: manager)
                PaceChatOptionsMenu(companionManager: manager)
            }.padding(.horizontal, 12).frame(width: CGFloat(width), height: 40)
                .background(Color.black).environment(\.colorScheme, .dark)
            let hosting = NSHostingView(rootView: view)
            hosting.setFrameSize(hosting.fittingSize)
            hosting.layoutSubtreeIfNeeded()
            XCTAssertEqual(hosting.bounds.width, CGFloat(width))
            let bitmap = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            if ProcessInfo.processInfo.environment["PACE_RENDER_SEAM_PREVIEWS"] == "1" {
                let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                try data.write(to: URL(filePath: "/tmp/pace-controls-\(width).png"))
            }
        }
    }
}
