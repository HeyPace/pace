import AppKit

struct PaceScrollContinuation {
    let direction: PaceScrollDirection
    let windowNumber: Int
    let threadID: String?
    var expires = ContinuousClock.now.advanced(by: .seconds(8))

    func repeatScroll(_ command: String, window: Int?, thread: String?) -> PaceFastActionParseResult? {
        guard ContinuousClock.now < expires, window == windowNumber, thread == threadID,
            ["again", "scroll again", "a little more"].contains(command)
        else { return nil }
        return PaceFastActionCommandParser.parse(
            transcript: "scroll \(direction.rawValue)" + (command == "a little more" ? " a bit" : ""))
    }
}

extension CompanionManager {
    func showQuickCommandHelp(_ transcript: String) -> Bool {
        let command = PaceFastActionCommandParser.quickCommandText(transcript)
        if ["show commands", "show quick commands", "what can you do"].contains(command) {
            handleImmediateLocalModeResponse(
                transcript: transcript,
                spokenText: """
                    Try “open Safari” or “open Hacker News”.
                    In a browser, say “next tab”, “previous tab”, “go back”, “zoom in” or “reset zoom”.
                    Point at the active window and say “scroll down”, then “again” or “a little more”.
                    Say “preview open Safari” to check a command without running it.
                    """,
                spokenSummary: "Try open Safari, next tab, or scroll down. Say preview before a command to check it.")
            return true
        }
        for prefix in ["preview", "dry run", "dry-run"] where command == prefix || command.hasPrefix(prefix + " ") {
            let request = String(command.dropFirst(prefix.count))
            let preview =
                PaceFastActionCommandParser.browserShortcut(request)
                ?? PaceFastActionCommandParser.parse(transcript: request)
            let message =
                preview.map { "Preview only. \($0.executionPlan.approvalSummary)" }
                ?? "Nothing ran. I can preview quick commands like “open Safari”."
            handleImmediateLocalModeResponse(transcript: transcript, spokenText: message)
            return true
        }
        return false
    }

    func handleQuickCommand(_ transcript: String, previousScroll: PaceScrollContinuation?, turnID: String?) -> Bool {
        let command = PaceFastActionCommandParser.quickCommandText(transcript)
        let result: PaceFastActionParseResult
        var window: Int?
        if let previousScroll, previousScroll.threadID == activeConversationUserEvent?.threadRootID,
            ContinuousClock.now < previousScroll.expires, ["again", "scroll again", "a little more"].contains(command)
        {
            window = actionExecutor.frontmostWindowNumberUnderPointer()
            guard
                let repeatScroll = previousScroll.repeatScroll(
                    command, window: window, thread: activeConversationUserEvent?.threadRootID)
            else {
                handleImmediateLocalModeResponse(
                    transcript: transcript, spokenText: "Point at the active window and say scroll up or scroll down.")
                return true
            }
            result = repeatScroll
        } else if PaceFastActionCommandParser.browserShortcut(transcript) != nil {
            guard
                let navigation = PaceFastActionCommandParser.parseBrowserNavigation(
                    transcript: transcript,
                    frontmostApplication: {
                        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
                        return (app.bundleIdentifier, app.processIdentifier)
                    })
            else {
                handleImmediateLocalModeResponse(
                    transcript: transcript, spokenText: "Switch to a supported browser first, then try again.")
                return true
            }
            result = navigation
        } else {
            guard let parsed = PaceFastActionCommandParser.parse(transcript: transcript),
                parsed.executionPlan.flattenedActions.count == 1,
                let action = parsed.executionPlan.flattenedActions.first
            else { return false }
            switch action {
            case .openURL, .openBrowser, .openApplication, .adjustVolume, .adjustBrightness, .controlMusic, .snapWindow:
                break
            case .scroll:
                window = actionExecutor.frontmostWindowNumberUnderPointer()
                guard window != nil else {
                    handleImmediateLocalModeResponse(
                        transcript: transcript, spokenText: "Move the pointer over the active window and try again.")
                    return true
                }
            default: return false
            }
            result = parsed
        }
        handleFastLocalActionPath(
            transcript: transcript, fastActionParseResult: result,
            acceptedTurnIdentifier: turnID, scrollTargetWindowNumber: window)
        return true
    }
}
