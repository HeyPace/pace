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
            // Keep unknown dry runs inert. Let ordinary document previews use normal routing.
            if prefix == "preview", preview == nil,
                request.trimmingCharacters(in: .whitespaces).wholeMatch(
                    of: #/(?:the|my|this|that|a) (?:pdf|document|file|image|photo)(?: on (?:my|the) desktop)?/#
                ) != nil
            {
                return false
            }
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
        } else if let digit = PaceFastActionCommandParser.calculatorDigit(transcript),
            let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier == "com.apple.calculator"
        {
            result = PaceFastActionParseResult(
                spokenText: "pressing \(digit).",
                executionPlan: .serial(actions: [.pressKey(name: digit, modifiers: [])]),
                calculatorProcessIdentifier: app.processIdentifier)
        } else if PaceFastActionCommandParser.browserShortcut(transcript) != nil {
            guard
                let navigation = PaceFastActionCommandParser.parseBrowserNavigation(
                    transcript: transcript,
                    frontmostApplication: {
                        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
                        return (app.bundleIdentifier, app.processIdentifier)
                    })
            else {
                if [
                    "new tab", "open a new tab", "open new tab", "press cmd+t", "press command+t", "press command t",
                    "zoom in", "zoom out", "reset zoom",
                ].contains(command) {
                    return false
                }
                handleImmediateLocalModeResponse(
                    transcript: transcript, spokenText: "Switch to a supported browser first, then try again.")
                return true
            }
            result = navigation
        } else {
            guard let parsed = PaceFastActionCommandParser.parse(transcript: transcript),
                let action = parsed.executionPlan.flattenedActions.first
            else { return false }
            let actions = parsed.executionPlan.flattenedActions
            guard
                actions.count == 1
                    || (actions.count == 2
                        && actions.allSatisfy({
                            if case .openApplication = $0 { return true }
                            return false
                        }))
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
