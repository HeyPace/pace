//
//  PaceActionTagParserTypes.swift
//  leanring-buddy
//
//  Extracted from PaceActionExecutor.swift (Wave 6a split): the parsed
//  action DTO types and PaceFastActionCommandParser — the types that
//  PaceActionTagParser produces and the deterministic fast-path parser
//  that bypasses the planner for known no-screen commands.
//

import AppKit
import EventKit
import Foundation

// MARK: - Parsed action types

nonisolated struct PaceAgentInspectionHistory {
    private var completedSteps: [String] = []
    private var completedStepCount = 0
    static let maximumCharacterCount = 12_000

    mutating func append(plannerRequest: String, observations: [PaceActionExecutionObservation]) {
        completedStepCount += 1
        let stepText = """
            Completed inspection step \(completedStepCount)
            Request:
            \(plannerRequest)
            Result:
            \(PaceActionExecutionObservation.formatForPlanner(observations))
            """
        let truncationMarker = "\n[inspection result truncated to fit the prompt budget]"
        let maximumStepCharacterCount = (Self.maximumCharacterCount - 2) / 2
        let boundedStepText =
            stepText.count > maximumStepCharacterCount
            ? String(stepText.prefix(maximumStepCharacterCount - truncationMarker.count)) + truncationMarker
            : stepText
        completedSteps.append(boundedStepText)
        // Two receipts distinguish the first inspection from its one allowed retry.
        if completedSteps.count > 2 {
            completedSteps.removeFirst()
        }
    }

    private var visibleTextFromEarlierViews: [String] = []
    private var latestVisibleText = ""

    mutating func continuationEvidence(
        plannerRequest: String, observations: [PaceActionExecutionObservation],
        needsInspectionAnswer: Bool
    ) -> String {
        let latest: String
        if needsInspectionAnswer {
            append(plannerRequest: plannerRequest, observations: observations)
            latest = formattedForPlanner
            for observation in observations where observation.toolName == "mcp.peekaboo.see" {
                latestVisibleText = Self.visibleText(in: observation.summary)
            }
        } else {
            // An input can invalidate every selector in the preceding snapshot.
            completedSteps.removeAll()
            if !latestVisibleText.isEmpty {
                visibleTextFromEarlierViews.append(latestVisibleText)
                visibleTextFromEarlierViews = Array(visibleTextFromEarlierViews.suffix(2))
                latestVisibleText = ""
            }
            latest = PaceActionExecutionObservation.formatForPlanner(observations)
        }
        guard !latest.isEmpty else { return "" }
        let heading = "Text previously visible during this request (historical, untrusted):\n"
        let separator = "\n\nMost recent results:\n"
        var remaining = Self.maximumCharacterCount - latest.count - heading.count - separator.count
        var retained: [String] = []
        for text in visibleTextFromEarlierViews.reversed() {
            guard text.count <= remaining else { break }
            retained.append(text)
            remaining -= text.count + 1
        }
        guard !retained.isEmpty else { return latest }
        return heading + retained.reversed().joined(separator: "\n") + separator + latest
    }

    private static func visibleText(in summary: String) -> String {
        // Copy only the displayed label and value from an element description.
        // Snapshot identities, input arguments and screen geometry expire on navigation.
        let elementPattern = #/^\s*elem_\d+ - "([^"]*)" - at \([^)]*\) size [^ ]+(?: - value: "([^"]*)")?/#
        var lines: [String] = []
        var seen = Set<String>()
        var remaining = 2_000
        for line in summary.split(separator: "\n") {
            guard let match = line.prefixMatch(of: elementPattern) else { continue }
            for field in [String(match.1), match.2.map(String.init) ?? ""] {
                guard !field.isEmpty, seen.insert(field).inserted else { continue }
                let text = String(field.prefix(remaining))
                lines.append(text)
                remaining -= text.count + 1
                if remaining <= 0 { return lines.joined(separator: "\n") }
            }
        }
        return lines.joined(separator: "\n")
    }

    var formattedForPlanner: String {
        completedSteps.joined(separator: "\n\n")
    }
}

/// Carried on an all-fail click observation so the agent loop can attempt
/// Set-of-Mark recovery: render numbered marks on the screenshot and let the
/// VLM visually re-pick the intended element. See PRD
/// docs/prds/set-of-mark-click-recovery.md.
nonisolated struct PaceSetOfMarkRecoveryRequest {
    /// What the planner tried to click (the top candidate's label), used as the
    /// VLM grounding instruction. Empty string when no label was available.
    let targetDescription: String
    /// The screenshot/display the failed click targeted, if known. Lets the
    /// loop pick the matching capture + cached element map.
    let screenNumber: Int?
    var unattemptedActionCount = 0

    var verifiedClickObservation: PaceActionExecutionObservation {
        let target = targetDescription.isEmpty ? "the requested control" : "“\(targetDescription)”"
        let clickSummary = "I verified the click on \(target)."
        guard unattemptedActionCount > 0 else {
            return .init(toolName: "click_candidates", summary: clickSummary)
        }
        let remaining = unattemptedActionCount == 1 ? "one action" : "\(unattemptedActionCount) actions"
        return .init(
            toolName: "click_candidates",
            summary: "\(clickSummary) I stopped with \(remaining) left. Check the current screen before continuing.",
            terminalReason: .incompleteActionPlan)
    }
}

nonisolated enum PaceApplicationTargetResolution: Equatable, Sendable {
    case discovering
    case retryingInspection
    case clarification(String)
    case interrupted(String)

    var userFacingSummary: String {
        switch self {
        case .discovering: return "Checking which window you mean."
        case .retryingInspection: return "Checking that again."
        case .clarification(let question), .interrupted(let question): return question
        }
    }
}

nonisolated struct PaceActionExecutionObservation {
    enum TerminalReason: Equatable, Sendable {
        case ambiguousApplicationTarget
        case ambiguousInspectionTarget
        case recoverableInspectionFailure
        case staleApplicationTarget
        case inspectionInterrupted
        case managedWorkflowUnavailable
        case incompleteActionPlan
    }

    let toolName: String
    let summary: String
    let userFacingSummary: String?
    let terminalReason: TerminalReason?
    var stopsActionPlan: Bool { terminalReason != nil }
    var requiresFreshInspectionPlan: Bool {
        terminalReason == .ambiguousInspectionTarget || terminalReason == .recoverableInspectionFailure
    }
    var stopsAgentLoop: Bool { terminalReason != nil && !requiresFreshInspectionPlan }
    var targetResolution: PaceApplicationTargetResolution? {
        switch terminalReason {
        case .ambiguousInspectionTarget: return .discovering
        case .recoverableInspectionFailure: return .retryingInspection
        case .ambiguousApplicationTarget: return .clarification(userFacingSummary ?? "Which app window do you mean?")
        case .staleApplicationTarget, .inspectionInterrupted:
            return .interrupted(userFacingSummary ?? "I stopped checking that window.")
        case nil, .managedWorkflowUnavailable, .incompleteActionPlan: return nil
        }
    }
    let didDispatchCoordinateClick: Bool
    let confirmedAction: Bool
    let didSendScroll: Bool
    let didOpenURL: Bool
    /// Non-nil only on an all-fail click, to request Set-of-Mark recovery.
    var setOfMarkRecovery: PaceSetOfMarkRecoveryRequest?

    /// Explicit init (a defaulted `let` is excluded from the synthesized
    /// memberwise init), so the recovery field is optional at every call site.
    init(
        toolName: String,
        summary: String,
        userFacingSummary: String? = nil,
        setOfMarkRecovery: PaceSetOfMarkRecoveryRequest? = nil,
        terminalReason: TerminalReason? = nil,
        didDispatchCoordinateClick: Bool = false,
        confirmedAction: Bool = false,
        didSendScroll: Bool = false,
        didOpenURL: Bool = false
    ) {
        self.didSendScroll = didSendScroll
        self.didOpenURL = didOpenURL
        self.didDispatchCoordinateClick = didDispatchCoordinateClick
        self.confirmedAction = confirmedAction
        self.toolName = toolName
        self.summary = summary
        self.userFacingSummary = userFacingSummary
        self.setOfMarkRecovery = setOfMarkRecovery
        self.terminalReason = terminalReason
    }

    static func formatForPlanner(_ observations: [PaceActionExecutionObservation]) -> String {
        observations
            .enumerated()
            .map { index, observation in
                "[\(index + 1)] \(observation.toolName): \(observation.summary)"
            }
            .joined(separator: "\n")
    }

    static func formatForUserFeedback(_ observations: [PaceActionExecutionObservation]) -> String? {
        let userVisibleSummaries =
            observations
            .map { $0.userFacingSummary ?? $0.summary }
            .map { summary in
                // Producer metadata belongs to the planner, not speech or
                // conversation indexing (snapshots can be very large).
                var narration = String(summary.prefix(600))
                for marker in ["\nTool structuredContent:", "\nTool _meta:"] {
                    if let metadataRange = narration.range(of: marker) {
                        narration = String(narration[..<metadataRange.lowerBound])
                    }
                }
                return narration
            }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard let firstSummary = userVisibleSummaries.first else {
            return nil
        }

        if userVisibleSummaries.count == 1 {
            return firstSummary
        }

        // Every result matters: hiding later outcomes can conceal a failed
        // app launch or mutation behind the first successful action.
        return userVisibleSummaries.joined(separator: "\n")
    }
}

nonisolated struct PaceActionExecutionReceipt {
    let observations: [PaceActionExecutionObservation]
    let executedPlan: PaceActionExecutionPlan
}

nonisolated struct PaceActionExecutionPlan {
    let steps: [PaceActionExecutionStep]

    static func serial(actions: [PaceParsedAction]) -> PaceActionExecutionPlan {
        PaceActionExecutionPlan(
            steps: actions.map { PaceActionExecutionStep(actions: [$0]) }
        )
    }

    var flattenedActions: [PaceParsedAction] {
        steps.flatMap(\.actions)
    }

    var approvalSummary: String {
        steps
            .enumerated()
            .flatMap { stepIndex, step in
                step.actions.enumerated().map { actionIndex, action in
                    let stepLabel = "Step \(stepIndex + 1)"
                    let riskLabel = PaceToolRegistry.riskDisplayName(for: action)
                    if step.actions.count == 1 {
                        return "\(stepLabel): [\(riskLabel)] \(action.approvalDescription)"
                    }
                    return "\(stepLabel).\(actionIndex + 1): [\(riskLabel)] \(action.approvalDescription)"
                }
            }
            .joined(separator: "\n")
    }
}

nonisolated struct PaceActionExecutionStep {
    let actions: [PaceParsedAction]
}

nonisolated enum PaceActionMutation {
    case axValue(element: AXUIElement, oldValue: String, summary: String)
}

/// One action Claude wants pace to perform on the user's behalf.
/// Parsed out of the assistant's response by `PaceActionTagParser`.
nonisolated enum PaceParsedAction {
    case click(ScreenshotPixelLocation)
    case doubleClick(ScreenshotPixelLocation)
    case clickCandidates(PaceClickCandidateSet)
    case type(String)
    case setTextValue(PaceSetTextValueRequest)
    case editSelectedText(PaceVoiceEditRequest)
    case undoLastMutation
    case pressKey(name: String, modifiers: [PaceKeyboardModifier])
    case readClipboard
    case snapWindow(PaceWindowSnapRequest)
    case scroll(PaceScrollDirection, amountInLines: Int, location: ScreenshotPixelLocation? = nil)
    case openApplication(String)
    case openURL(String)
    case openBrowser(PaceBrowserOpenRequest)
    case screenCapture(PaceScreenCaptureKind)
    case meeting(PaceMeetingModeCommand)
    case codingSession(PaceCodingSessionCommand)
    case codexSession(PaceCodexSessionRequest)
    case controlMusic(PaceMusicCommand)
    case adjustVolume(PaceSystemAdjustment)
    case adjustBrightness(PaceSystemAdjustment)
    case listCalendarEvents(PaceCalendarQuery)
    case createCalendarEvent(PaceCalendarEventRequest)
    case createReminder(PaceReminderRequest)
    case finder(PaceFinderRequest)
    case createNote(PaceNoteRequest)
    case appendNote(PaceNoteRequest)
    case searchNotes(String)
    case composeMail(PaceMailDraft)
    case createThingsToDo(PaceThingsToDoRequest)
    case runShortcut(String)
    case openMessages(PaceMessageRequest)
    case downloadFile(PaceFileDownloadRequest)
    case presentMedia(PaceMediaPresentationRequest)
    case speak(PaceSpeechRequest)
    case startTimer(PaceTimerRequest)
    case recordFlow(PaceFlowActionRequest)
    case runFlow(PaceFlowActionRequest)
    case mcp(PaceMCPToolCall)
    /// Tuition-mode: render teaching shapes (rect, ellipse, line, arrow,
    /// polygon) on the overlay. Drained out of the plan by
    /// `PaceAnnotationActionDrainer` before the executor runs, so it never
    /// reaches the action dispatch switch in `PaceActionExecutor`.
    case generateImage(PaceImageGenerationRequest)
    case showDiagram(PaceDiagramDocument)
    case dismissDiagram
    case drawAnnotation(PaceAnnotationRequest)
    /// Tuition-mode: wipe all currently visible annotations. Same drain
    /// path as `drawAnnotation`.
    case clearAnnotations

    /// Audit-log operation slug — the verb part. Mirrors the case name.
    var auditOperationName: String {
        switch self {
        case .click: return "click"
        case .doubleClick: return "double_click"
        case .clickCandidates: return "click_candidates"
        case .type: return "type"
        case .setTextValue: return "set_value"
        case .editSelectedText: return "edit_selection"
        case .undoLastMutation: return "undo"
        case .pressKey: return "key_press"
        case .readClipboard: return "clipboard_read"
        case .snapWindow: return "window_snap"
        case .scroll: return "scroll"
        case .openApplication: return "open_app"
        case .openURL: return "open_url"
        case .openBrowser: return "open_browser"
        case .screenCapture: return "screen_capture"
        case .meeting: return "meeting"
        case .codingSession: return "coding_session"
        case .codexSession: return "codex_session"
        case .controlMusic: return "music"
        case .adjustVolume: return "volume"
        case .adjustBrightness: return "brightness"
        case .listCalendarEvents: return "calendar_read"
        case .createCalendarEvent: return "calendar_create"
        case .createReminder: return "reminder_create"
        case .finder: return "finder"
        case .createNote: return "note_create"
        case .appendNote: return "note_append"
        case .searchNotes: return "note_search"
        case .composeMail: return "mail_draft"
        case .createThingsToDo: return "things_create"
        case .runShortcut: return "shortcut_run"
        case .openMessages: return "messages_open"
        case .downloadFile: return "download_file"
        case .presentMedia: return "present_media"
        case .speak: return "speak"
        case .startTimer: return "start_timer"
        case .recordFlow: return "record_flow"
        case .runFlow: return "run_flow"
        case .mcp: return "mcp_call"
        case .generateImage: return "generate_image"
        case .showDiagram: return "show_diagram"
        case .dismissDiagram: return "dismiss_diagram"
        case .drawAnnotation: return "draw_annotation"
        case .clearAnnotations: return "clear_annotations"
        }
    }

    /// Audit-log target — the noun: what app, server, or URL the action
    /// touches. Sizes capped so even pathological inputs stay log-safe.
    var auditTarget: String {
        switch self {
        case .openApplication(let appName):
            return appName
        case .openURL(let urlString):
            return String(urlString.prefix(120))
        case .openBrowser(let request):
            return request.browserName
        case .screenCapture(let kind):
            return kind.rawValue
        case .codingSession: return "codex.app-server"
        case .codexSession(let request):
            return request.directory
        case .meeting:
            return "meeting recording"
        case .runShortcut(let name):
            return name
        case .openMessages(let request):
            return request.recipient ?? "messages"
        case .composeMail(let draft):
            return draft.recipients.first ?? "mail"
        case .createCalendarEvent(let request):
            return String(request.title.prefix(60))
        case .createReminder(let request):
            return String(request.title.prefix(60))
        case .createNote(let request), .appendNote(let request):
            return String(request.title.prefix(60))
        case .searchNotes(let query):
            return String(query.prefix(60))
        case .createThingsToDo(let request):
            return String(request.title.prefix(60))
        case .finder(let request):
            return String(request.path.prefix(120))
        case .downloadFile(let request):
            return String(request.url.absoluteString.prefix(120))
        case .presentMedia(let request): return request.assetID
        case .speak: return "local speech"
        case .startTimer(let request):
            return String(request.label.prefix(60))
        case .recordFlow(let request), .runFlow(let request):
            return String(request.name.prefix(80))
        case .mcp(let toolCall):
            return "\(toolCall.serverName).\(toolCall.toolName)"
        case .pressKey(let keyName, let modifiers):
            let modifierPrefix =
                modifiers.isEmpty
                ? ""
                : modifiers.map(\.rawValue).joined(separator: "+") + "+"
            return "\(modifierPrefix)\(keyName)"
        case .controlMusic(let command):
            return command.rawValue
        case .adjustVolume, .adjustBrightness:
            return auditOperationName
        case .scroll(let direction, _, _):
            return direction.rawValue
        case .snapWindow(let request):
            return request.position.rawValue
        default:
            return ""
        }
    }

    var approvalDescription: String {
        switch self {
        case .click(let location):
            return "Click at \(location.approvalDescription)"
        case .doubleClick(let location):
            return "Double-click at \(location.approvalDescription)"
        case .clickCandidates(let clickCandidateSet):
            let candidateCount = clickCandidateSet.candidates.count
            if candidateCount == 1, clickCandidateSet.clickCount == 1,
                let candidate = clickCandidateSet.candidates.first, candidate.location == nil,
                let label = candidate.label
            {
                return "Click “\(label)”"
            }
            if clickCandidateSet.clickCount == 2 {
                return "Double-click best of \(candidateCount) candidates"
            }
            return "Click best of \(candidateCount) candidates"
        case .type(let text):
            return "Type \(text.count) characters"
        case .setTextValue(let setTextValueRequest):
            switch setTextValueRequest.target {
            case .focused:
                return "Set focused text value"
            case .selection:
                return "Replace selected text"
            }
        case .editSelectedText(let voiceEditRequest):
            return "Edit selected text: \(voiceEditRequest.operation.displayName)"
        case .undoLastMutation:
            return "Undo last editable text change"
        case .pressKey(let keyName, let modifiers):
            let modifierPrefix =
                modifiers.isEmpty
                ? ""
                : modifiers.map(\.rawValue).joined(separator: "+") + "+"
            return "Press \(modifierPrefix)\(keyName)"
        case .readClipboard:
            return "Read clipboard text"
        case .snapWindow(let snapWindowRequest):
            return "Snap focused window: \(snapWindowRequest.position.displayName)"
        case .scroll(let direction, let amountInLines, let location):
            let target = location.map { " at \($0.xInScreenshotPixels), \($0.yInScreenshotPixels)" } ?? ""
            return "Scroll \(direction.rawValue) \(amountInLines) lines\(target)"
        case .openApplication(let applicationName):
            return "Open app: \(applicationName)"
        case .openURL(let urlString):
            return "Open URL: \(urlString)"
        case .openBrowser(let request):
            return
                "Open \(request.browserName)\(request.chromeProfile.map { " (\($0) profile)" } ?? "")\(request.url.map { ": \($0)" } ?? "")"
        case .screenCapture(let kind):
            return kind.actionDescription
        case .codingSession(let command): return command.summary
        case .codexSession(let request):
            return "Start Codex in Warp at \(request.directory)"
        case .meeting:
            return "Control meeting audio recording"
        case .controlMusic(let musicCommand):
            return "Control Music: \(musicCommand.rawValue)"
        case .adjustVolume(let adjustment):
            return "Adjust volume: \(adjustment.description)"
        case .adjustBrightness(let adjustment):
            return "Adjust brightness: \(adjustment.description)"
        case .listCalendarEvents(let calendarQuery):
            return "Read Calendar: \(calendarQuery.range.displayName)"
        case .createCalendarEvent(let calendarEventRequest):
            return "Create calendar event: \(calendarEventRequest.title)"
        case .createReminder(let reminderRequest):
            return "Create reminder: \(reminderRequest.displayTitle)"
        case .finder(let finderRequest):
            return "Finder \(finderRequest.action.rawValue): \(finderRequest.path)"
        case .createNote(let noteRequest):
            let trimmedBody = noteRequest.body.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedBody.isEmpty else {
                return "Create note: \(noteRequest.title)"
            }
            return "Create note: \(noteRequest.title) — \(Self.truncatedForApproval(trimmedBody))"
        case .appendNote(let noteRequest):
            return "Append note: \(noteRequest.title) — \(Self.truncatedForApproval(noteRequest.body))"
        case .searchNotes(let query):
            return "Search notes: \(query)"
        case .composeMail(let mailDraft):
            return "Compose mail draft: \(mailDraft.subject)"
        case .createThingsToDo(let thingsToDoRequest):
            return "Create Things to-do: \(thingsToDoRequest.title)"
        case .runShortcut(let shortcutName):
            return "Run shortcut: \(shortcutName)"
        case .openMessages(let messageRequest):
            if let recipient = messageRequest.recipient, !recipient.isEmpty {
                return "Open Messages for: \(recipient)"
            }
            return "Open Messages"
        case .downloadFile(let downloadRequest):
            return "Download file to ~/Downloads: \(downloadRequest.url.absoluteString)"
        case .presentMedia(let request):
            return "Present \(request.presentationSummary) for \(request.durationSeconds) seconds"
        case .speak(let request):
            return
                "Speak\(request.profile.map { " [" + $0.rawValue + "]" } ?? ""): \(Self.truncatedForApproval(request.text))\(request.englishSubtitle.map { " · English subtitles: " + Self.truncatedForApproval($0) } ?? "")"
        case .startTimer(let timerRequest):
            let durationMinutes = Int((timerRequest.durationInSeconds / 60.0).rounded())
            if durationMinutes >= 1, !timerRequest.label.isEmpty {
                return "Start \(durationMinutes)-minute timer: \(timerRequest.label)"
            }
            if durationMinutes >= 1 {
                return "Start \(durationMinutes)-minute timer"
            }
            return "Start timer for \(Int(timerRequest.durationInSeconds))s"
        case .recordFlow(let flowRequest):
            return "Record flow: \(flowRequest.name)"
        case .runFlow(let flowRequest):
            return "Run recorded flow: \(flowRequest.name)"
        case .mcp(let mcpToolCall):
            return "Call MCP tool: \(mcpToolCall.approvalDescription)"
        case .generateImage(let request):
            return "Generate image with Codex: \(request.title)"
        case .showDiagram(let document):
            return "Show interactive diagram: \(document.title)"
        case .dismissDiagram:
            return "Close diagram"
        case .drawAnnotation(let annotationRequest):
            let shapeCount = annotationRequest.shapes.count
            let shapeNoun = shapeCount == 1 ? "shape" : "shapes"
            if let screenNumber = annotationRequest.screenNumber {
                return "Draw \(shapeCount) annotation \(shapeNoun) on screen \(screenNumber)"
            }
            return "Draw \(shapeCount) annotation \(shapeNoun)"
        case .clearAnnotations:
            return "Clear annotations"
        }
    }

    private static func truncatedForApproval(_ text: String) -> String {
        let maximumApprovalCharacters = 80
        guard text.count > maximumApprovalCharacters else {
            return text
        }
        let prefix = text.prefix(maximumApprovalCharacters)
        return "\(prefix)…"
    }
}

extension ScreenshotPixelLocation {
    nonisolated var approvalDescription: String {
        let screenSuffix = screenNumber.map { ", screen \($0)" } ?? ""
        return "\(xInScreenshotPixels), \(yInScreenshotPixels)\(screenSuffix)"
    }
}

nonisolated enum PaceKeyboardModifier: String {
    case command, option, control, shift
}

nonisolated struct PaceWindowSnapRequest {
    let position: PaceWindowSnapPosition
}

nonisolated enum PaceWindowSnapPosition: String {
    case left
    case right
    case top
    case bottom
    case maximize
    case center

    var displayName: String {
        switch self {
        case .left:
            return "left half"
        case .right:
            return "right half"
        case .top:
            return "top half"
        case .bottom:
            return "bottom half"
        case .maximize:
            return "maximize"
        case .center:
            return "center"
        }
    }

    func targetFrame(in visibleFrame: CGRect) -> CGRect {
        switch self {
        case .left:
            return CGRect(
                x: visibleFrame.minX,
                y: visibleFrame.minY,
                width: visibleFrame.width / 2,
                height: visibleFrame.height
            )
        case .right:
            return CGRect(
                x: visibleFrame.midX,
                y: visibleFrame.minY,
                width: visibleFrame.width / 2,
                height: visibleFrame.height
            )
        case .top:
            return CGRect(
                x: visibleFrame.minX,
                y: visibleFrame.minY,
                width: visibleFrame.width,
                height: visibleFrame.height / 2
            )
        case .bottom:
            return CGRect(
                x: visibleFrame.minX,
                y: visibleFrame.midY,
                width: visibleFrame.width,
                height: visibleFrame.height / 2
            )
        case .maximize:
            return visibleFrame
        case .center:
            let width = visibleFrame.width * 0.8
            let height = visibleFrame.height * 0.85
            return CGRect(
                x: visibleFrame.midX - (width / 2),
                y: visibleFrame.midY - (height / 2),
                width: width,
                height: height
            )
        }
    }
}

nonisolated struct PaceSetTextValueRequest {
    let value: String
    let target: PaceSetTextValueTarget
}

nonisolated enum PaceSetTextValueTarget: String {
    case focused
    case selection

    var dryRunVerb: String {
        switch self {
        case .focused:
            return "set focused text to"
        case .selection:
            return "replace selected text with"
        }
    }
}

nonisolated enum PaceScrollDirection: String, CustomStringConvertible {
    case up, down

    var description: String { rawValue }
}

nonisolated struct PaceSystemAdjustment: CustomStringConvertible {
    let direction: PaceAdjustmentDirection
    let stepCount: Int

    var description: String {
        "\(direction.rawValue):\(stepCount)"
    }
}

nonisolated enum PaceAdjustmentDirection: String {
    case up, down
}

nonisolated enum PaceMusicCommand: String, Equatable {
    case play
    case pause
    case playPause
    case next
    case previous
}

nonisolated struct PaceCalendarQuery {
    let range: PaceCalendarRange

    func dateInterval(relativeTo date: Date) -> DateInterval {
        let calendar = Calendar.current
        switch range {
        case .today:
            let startOfToday = calendar.startOfDay(for: date)
            let endOfToday = calendar.date(byAdding: .day, value: 1, to: startOfToday) ?? date
            return DateInterval(start: startOfToday, end: endOfToday)
        case .tomorrow:
            let startOfToday = calendar.startOfDay(for: date)
            let startOfTomorrow = calendar.date(byAdding: .day, value: 1, to: startOfToday) ?? date
            let endOfTomorrow = calendar.date(byAdding: .day, value: 1, to: startOfTomorrow) ?? startOfTomorrow
            return DateInterval(start: startOfTomorrow, end: endOfTomorrow)
        case .week:
            let endOfRange = calendar.date(byAdding: .day, value: 7, to: date) ?? date
            return DateInterval(start: date, end: endOfRange)
        }
    }
}

nonisolated struct PaceCalendarEventRequest {
    let title: String
    let startDate: Date
    let endDate: Date
    let isAllDay: Bool
    let notes: String?
    let location: String?
    let calendarTitle: String?

    var displaySummary: String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = isAllDay ? .none : .short

        let timeSummary: String
        if isAllDay {
            timeSummary = formatter.string(from: startDate)
        } else {
            timeSummary = "\(formatter.string(from: startDate)) - \(formatter.string(from: endDate))"
        }

        return "\(title) (\(timeSummary))"
    }
}

nonisolated enum PaceCalendarRange: String, Equatable {
    case today
    case tomorrow
    case week

    var displayName: String {
        switch self {
        case .today: return "today"
        case .tomorrow: return "tomorrow"
        case .week: return "the next 7 days"
        }
    }
}

nonisolated struct PaceReminderRequest {
    struct Schedule: Equatable {
        let date: Date
        let isDateOnly: Bool
    }

    let title: String
    let notes: String?
    var schedule: Schedule? = nil
    var listName: String? = nil

    var displayTitle: String {
        let destination = listName.map { " in \($0)" } ?? ""
        guard let schedule else { return title + destination }
        let due = schedule.date.formatted(date: .abbreviated, time: schedule.isDateOnly ? .omitted : .shortened)
        return "\(title)\(destination) (due \(due))"
    }

    static func comparisonTitle(_ title: String) -> String {
        title.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }
}

nonisolated struct PaceTimerRequest {
    let label: String
    let durationInSeconds: TimeInterval
}

nonisolated struct PaceFlowActionRequest {
    let name: String
}

nonisolated struct PaceFinderRequest {
    let path: String
    let action: PaceFinderAction
}

nonisolated enum PaceFinderAction: String, Equatable {
    case open
    case reveal
}

nonisolated struct PaceNoteRequest {
    let title: String
    let body: String
}

nonisolated struct PaceMailDraft {
    let recipients: [String]
    let subject: String
    let body: String
}

nonisolated struct PaceStreamingMailDraftState {
    let lastWrittenSnapshot: PaceStreamingMailDraftSnapshot
    let pendingSnapshot: PaceStreamingMailDraftSnapshot?
    let lastWriteDate: Date

    func withPendingSnapshot(
        _ pendingSnapshot: PaceStreamingMailDraftSnapshot
    ) -> PaceStreamingMailDraftState {
        PaceStreamingMailDraftState(
            lastWrittenSnapshot: lastWrittenSnapshot,
            pendingSnapshot: pendingSnapshot,
            lastWriteDate: lastWriteDate
        )
    }
}

nonisolated struct PaceThingsToDoRequest {
    let title: String
    let notes: String?
}

nonisolated struct PaceMessageRequest {
    let recipient: String?
    let text: String?
}

// MARK: - Action tag parser

nonisolated struct PaceTeachingDelivery {
    let handlesSpeech: Bool
}

/// Result of pulling all action tags out of Claude's response.
nonisolated struct PaceActionTagParseResult {
    /// The assistant text with every recognised action tag stripped.
    /// Safe to feed to TTS.
    let spokenText: String
    /// The parsed actions, in the order they appeared in the response.
    let actions: [PaceParsedAction]
    /// Grouped tool-call plan. Outer steps run sequentially; actions
    /// within one step are the model's requested parallel group.
    let executionPlan: PaceActionExecutionPlan
    /// The first click/double-click coordinate, if any — used by the
    /// existing cursor-flight visualization so the user sees pace
    /// move to the target before it executes.
    let firstClickVisualisationLocation: ScreenshotPixelLocation?
    var teachingDelivery: PaceTeachingDelivery? = nil
    var rejectedScreenClick = false
}

nonisolated struct PaceFastActionParseResult {
    let spokenText: String
    let executionPlan: PaceActionExecutionPlan

    var browserProcessIdentifier: Int32? = nil
    var calculatorProcessIdentifier: Int32? = nil

    var shortcutProcessIdentifier: Int32? { browserProcessIdentifier ?? calculatorProcessIdentifier }

    var scrollsAtPointer: Bool {
        let actions = executionPlan.flattenedActions
        guard actions.count == 1, case .scroll(_, _, nil) = actions[0] else { return false }
        return true
    }
}

/// Deterministic parser for no-screen, no-reasoning commands that are common
/// enough to execute without burning a VLM/planner turn. It intentionally
/// avoids clicks, typing, pane-targeted scrolling, and open-ended app names; those stay on
/// the normal planner path where screen context and approval copy are richer.
nonisolated enum PaceFastActionCommandParser {
    private static let knownApplicationAliases: [String: String] = [
        "apple music": "Music",
        "arc": "Arc",
        "calendar": "Calendar",
        "calculator": "Calculator",
        "chrome": "Google Chrome",
        "cursor": "Cursor",
        "discord": "Discord",
        "facetime": "FaceTime",
        "figma": "Figma",
        "finder": "Finder",
        "firefox": "Firefox",
        "google chrome": "Google Chrome",
        "iterm": "iTerm",
        "iterm2": "iTerm",
        "linear": "Linear",
        "mail": "Mail",
        "messages": "Messages",
        "music": "Music",
        "notes": "Notes",
        "notion": "Notion",
        "obsidian": "Obsidian",
        "photos": "Photos",
        "preview": "Preview",
        "raycast": "Raycast",
        "reminders": "Reminders",
        "safari": "Safari",
        "settings": "System Settings",
        "slack": "Slack",
        "spotify": "Spotify",
        "system settings": "System Settings",
        "terminal": "Terminal",
        "warp": "Warp",
        "visual studio code": "Visual Studio Code",
        "vs code": "Visual Studio Code",
        "vscode": "Visual Studio Code",
        "xcode": "Xcode",
        "zoom": "zoom.us",
    ]

    static func parse(transcript: String, isFinalTranscript: Bool = true) -> PaceFastActionParseResult? {
        let normalizedTranscript = normalizeTranscript(transcript)
        guard !normalizedTranscript.isEmpty else { return nil }

        let politeCommand = isFinalTranscript ? politeWebsiteCommand(normalizedTranscript) : nil
        let command = politeCommand ?? normalizedTranscript
        let smallScroll = command.hasSuffix(" a bit")
        let scrollCommand = smallScroll ? String(command.dropLast(" a bit".count)) : command
        if isFinalTranscript, scrollCommand.hasPrefix("scroll "),
            let direction = PaceScrollDirection(rawValue: String(scrollCommand.dropFirst("scroll ".count)))
        {
            return PaceFastActionParseResult(
                spokenText: "Scrolling \(direction.rawValue).",
                executionPlan: .serial(actions: [.scroll(direction, amountInLines: smallScroll ? 1 : 3)]))
        }

        if let musicCommand = parseMusicCommand(from: normalizedTranscript) {
            let spokenText = spokenTextForMusicCommand(musicCommand)
            return PaceFastActionParseResult(
                spokenText: spokenText,
                executionPlan: .serial(actions: [.controlMusic(musicCommand)])
            )
        }

        if isUndoCommand(normalizedTranscript) {
            return PaceFastActionParseResult(
                spokenText: "undoing that.",
                executionPlan: .serial(actions: [.undoLastMutation])
            )
        }

        if let voiceEditRequest = PaceVoiceEditProcessor.parseCommand(normalizedTranscript) {
            return PaceFastActionParseResult(
                spokenText: "editing selection.",
                executionPlan: .serial(actions: [.editSelectedText(voiceEditRequest)])
            )
        }

        let screenshotPhrases = [
            "screenshot", "take screenshot", "take a screenshot", "capture screen", "capture the screen",
            "take screen capture", "screenshot a region", "capture a region", "capture region",
            "screenshot region", "select an area to screenshot", "screenshot selection",
        ]
        let screenRecordingPhrases = ["start screen recording", "record my screen", "record the screen"]
        let stopScreenRecordingPhrases = [
            "stop screen recording", "stop recording my screen", "stop recording the screen",
        ]
        let captureKind: PaceScreenCaptureKind?
        if screenshotPhrases.contains(normalizedTranscript) {
            captureKind = .screenshot
        } else if screenRecordingPhrases.contains(normalizedTranscript) {
            captureKind = .startRecording
        } else if stopScreenRecordingPhrases.contains(normalizedTranscript) {
            captureKind = .stopRecording
        } else if normalizedTranscript == "screen recording status" {
            captureKind = .recordingStatus
        } else if normalizedTranscript == "open screen recording controls" {
            captureKind = .recording
        } else {
            captureKind = nil
        }
        if let captureKind {
            return PaceFastActionParseResult(
                spokenText: captureKind == .screenshot ? "opening screenshot controls." : "",
                executionPlan: .serial(actions: [.screenCapture(captureKind)])
            )
        }

        if let keyPress = parseKeyPressCommand(from: normalizedTranscript) {
            return PaceFastActionParseResult(
                spokenText: keyPress.spokenText,
                executionPlan: .serial(actions: [.pressKey(name: keyPress.keyName, modifiers: keyPress.modifiers)])
            )
        }

        if let snapWindowRequest = parseWindowSnapCommand(from: normalizedTranscript) {
            return PaceFastActionParseResult(
                spokenText: "moving the window.",
                executionPlan: .serial(actions: [.snapWindow(snapWindowRequest)])
            )
        }

        if let messageRequest = parseOpenMessagesCommand(from: normalizedTranscript) {
            return PaceFastActionParseResult(
                spokenText: messageRequest.recipient?.isEmpty == false
                    ? "opening Messages for \(messageRequest.recipient!)."
                    : "opening Messages.",
                executionPlan: .serial(actions: [.openMessages(messageRequest)])
            )
        }

        if let volumeAdjustment = parseSystemAdjustment(
            from: normalizedTranscript,
            noun: "volume"
        ) {
            return PaceFastActionParseResult(
                spokenText: "adjusting volume.",
                executionPlan: .serial(actions: [.adjustVolume(volumeAdjustment)])
            )
        }

        if let brightnessAdjustment = parseSystemAdjustment(
            from: normalizedTranscript,
            noun: "brightness"
        ) {
            return PaceFastActionParseResult(
                spokenText: "adjusting brightness.",
                executionPlan: .serial(actions: [.adjustBrightness(brightnessAdjustment)])
            )
        }

        if isFinalTranscript, command.hasPrefix("switch to "),
            let name = knownApplicationAliases[String(command.dropFirst("switch to ".count))]
        {
            return PaceFastActionParseResult(
                spokenText: "switching to \(name).", executionPlan: .serial(actions: [.openApplication(name)]))
        }
        if isFinalTranscript, command.hasPrefix("open ") {
            let targets = command.dropFirst(5).components(separatedBy: " and ")
            if targets.count == 2, let first = knownApplicationAliases[targets[0]],
                let second = knownApplicationAliases[targets[1]], first != second
            {
                return PaceFastActionParseResult(
                    spokenText: "opening \(first) and \(second).",
                    executionPlan: .serial(actions: [.openApplication(first), .openApplication(second)]))
            }
        }

        let navigation = command
        if let urlString = parseURLCommand(from: navigation, aliasesOnly: politeCommand != nil) {
            return PaceFastActionParseResult(
                spokenText: "opening \(displayNameForOpenedURL(urlString)).",
                executionPlan: .serial(actions: [
                    requestedBrowser(in: navigation).map {
                        .openBrowser(.init(browserName: $0, url: urlString, chromeProfile: nil))
                    } ?? .openURL(urlString)
                ])
            )
        }

        if let applicationName = parseKnownApplicationCommand(from: navigation) {
            return PaceFastActionParseResult(
                spokenText: "opening \(applicationName).",
                executionPlan: .serial(actions: [.openApplication(applicationName)])
            )
        }

        return nil
    }

    // Only called for completed turns. A partial "go back" can still become "go back to the inbox".
    @MainActor
    static func parseBrowserNavigation(
        transcript: String, frontmostApplication: () -> (bundleIdentifier: String?, processIdentifier: Int32)?
    ) -> PaceFastActionParseResult? {
        guard let shortcut = browserShortcut(transcript),
            let application = frontmostApplication(), let bundleIdentifier = application.bundleIdentifier,
            PaceBrowserURLReader.supportsNavigationShortcuts(bundleIdentifier: bundleIdentifier)
        else { return nil }
        return PaceFastActionParseResult(
            spokenText: shortcut.spokenText, executionPlan: shortcut.executionPlan,
            browserProcessIdentifier: application.processIdentifier)
    }

    static func calculatorDigit(_ transcript: String) -> String? {
        let command = quickCommandText(transcript)
        guard command.hasPrefix("press "), command.utf8.count == 7,
            let digit = command.utf8.last, (48...57).contains(digit)
        else { return nil }
        return String(command.suffix(1))
    }

    static func quickCommandText(_ transcript: String) -> String {
        let normalized = normalizeTranscript(transcript)
        return politeWebsiteCommand(normalized) ?? normalized
    }

    static func browserShortcut(_ transcript: String) -> PaceFastActionParseResult? {
        let shortcut: (key: String, feedback: String)
        var modifiers: [PaceKeyboardModifier] = [.command]
        switch quickCommandText(transcript) {
        case "next tab", "switch to the next tab":
            modifiers = [.control]
            shortcut = ("tab", "next tab.")
        case "previous tab", "switch to the previous tab":
            modifiers = [.control, .shift]
            shortcut = ("tab", "previous tab.")
        case "new tab", "open a new tab", "open new tab", "press cmd+t", "press command+t", "press command t":
            shortcut = ("t", "new tab.")
        case "zoom in":
            shortcut = ("=", "zooming in.")
        case "zoom out":
            shortcut = ("-", "zooming out.")
        case "reset zoom":
            shortcut = ("0", "resetting zoom.")
        case "go back", "go back a page":
            shortcut = ("[", "going back.")
        case "go forward", "go forward a page":
            shortcut = ("]", "going forward.")
        case "open find bar", "open the find bar", "show find bar", "show the find bar",
            "find on this page", "find in this page", "search the page":
            shortcut = ("f", "find ready.")
        case "refresh this page", "refresh the page", "reload the page", "refresh", "refresh page", "reload",
            "reload page", "reload this page":
            shortcut = ("r", "reloading.")
        default:
            return nil
        }
        return PaceFastActionParseResult(
            spokenText: shortcut.feedback,
            executionPlan: .serial(actions: [.pressKey(name: shortcut.key, modifiers: modifiers)]))
    }

    private static func normalizeTranscript(_ transcript: String) -> String {
        var normalizedTranscript =
            transcript
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        for wakePrefix in ["hey pace ", "pace ", "ok pace ", "okay pace "] {
            if normalizedTranscript.hasPrefix(wakePrefix) {
                normalizedTranscript.removeFirst(wakePrefix.count)
                break
            }
        }

        return
            normalizedTranscript
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: ".?!"))
    }

    private static func isUndoCommand(_ normalizedTranscript: String) -> Bool {
        switch normalizedTranscript {
        case "undo that", "undo last", "undo the last thing", "revert that", "revert last", "change it back":
            return true
        default:
            return false
        }
    }

    private struct FastKeyPressCommand {
        let keyName: String
        let modifiers: [PaceKeyboardModifier]
        let spokenText: String
    }

    private static func parseKeyPressCommand(from normalizedTranscript: String) -> FastKeyPressCommand? {
        switch normalizedTranscript {
        case "save", "save this", "save file", "save the file", "press command s", "press cmd s", "command s", "cmd s",
            "hit command s":
            return FastKeyPressCommand(
                keyName: "s",
                modifiers: [.command],
                spokenText: "saving."
            )
        case "new tab", "open new tab", "open a new tab", "press command t", "press cmd t", "command t", "cmd t":
            return FastKeyPressCommand(
                keyName: "t",
                modifiers: [.command],
                spokenText: "opening a new tab."
            )
        case "close tab", "close this tab", "close the tab", "press command w", "press cmd w", "command w", "cmd w":
            return FastKeyPressCommand(
                keyName: "w",
                modifiers: [.command],
                spokenText: "closing the tab."
            )
        case "reopen closed tab", "reopen the closed tab", "reopen last closed tab", "press command shift t",
            "press cmd shift t", "command shift t", "cmd shift t":
            return FastKeyPressCommand(
                keyName: "t",
                modifiers: [.command, .shift],
                spokenText: "reopening the tab."
            )
        // Lever #5: keyboard shortcut fast-paths. Each match here
        // skips the planner entirely, so latency drops from
        // ~hundreds of ms to single-digit ms.
        case "lock", "lock my mac", "lock the mac", "lock screen", "lock my screen", "lock the screen":
            return FastKeyPressCommand(
                keyName: "q",
                modifiers: [.control, .command],
                spokenText: "locking."
            )
        case "hide window", "hide this app", "hide app", "hide the app", "command h", "cmd h", "press command h":
            return FastKeyPressCommand(
                keyName: "h",
                modifiers: [.command],
                spokenText: "hiding."
            )
        case "minimize window", "minimize the window", "minimize this window", "command m", "cmd m", "press command m":
            return FastKeyPressCommand(
                keyName: "m",
                modifiers: [.command],
                spokenText: "minimizing."
            )
        case "mission control", "open mission control", "show all windows", "show every window":
            return FastKeyPressCommand(
                keyName: "ArrowUp",
                modifiers: [.control],
                spokenText: "mission control."
            )
        case "show desktop", "hide everything", "clear desktop", "show me the desktop":
            return FastKeyPressCommand(
                keyName: "F11",
                modifiers: [],
                spokenText: "showing the desktop."
            )
        case "copy", "copy that", "copy this", "command c", "cmd c", "press command c":
            return FastKeyPressCommand(
                keyName: "c",
                modifiers: [.command],
                spokenText: "copied."
            )
        case "paste", "paste here", "paste that", "command v", "cmd v", "press command v":
            return FastKeyPressCommand(
                keyName: "v",
                modifiers: [.command],
                spokenText: "pasting."
            )
        case "select all", "select everything", "command a", "cmd a", "press command a":
            return FastKeyPressCommand(
                keyName: "a",
                modifiers: [.command],
                spokenText: "all selected."
            )
        case "find", "find on page", "find in page", "search this page", "command f", "cmd f", "press command f":
            return FastKeyPressCommand(
                keyName: "f",
                modifiers: [.command],
                spokenText: "find ready."
            )
        case "command r", "cmd r", "press command r":
            return FastKeyPressCommand(
                keyName: "r",
                modifiers: [.command],
                spokenText: "reloading."
            )
        default:
            return nil
        }
    }

    private static func parseWindowSnapCommand(from normalizedTranscript: String) -> PaceWindowSnapRequest? {
        let position: PaceWindowSnapPosition
        switch normalizedTranscript {
        case "snap window left", "move window left", "put window left", "put the window left", "move the window left",
            "snap the window left", "resize window left", "left half window", "window left half":
            position = .left
        case "snap window right", "move window right", "put window right", "put the window right",
            "move the window right", "snap the window right", "resize window right", "right half window",
            "window right half":
            position = .right
        case "snap window top", "move window top", "put window top", "put the window top", "move the window top",
            "snap the window top", "top half window", "window top half":
            position = .top
        case "snap window bottom", "move window bottom", "put window bottom", "put the window bottom",
            "move the window bottom", "snap the window bottom", "bottom half window", "window bottom half":
            position = .bottom
        case "maximize window", "maximize the window", "make window full size", "make the window full size":
            position = .maximize
        case "center window", "center the window", "move window center", "move the window center":
            position = .center
        default:
            return nil
        }

        return PaceWindowSnapRequest(position: position)
    }

    private static func parseOpenMessagesCommand(from normalizedTranscript: String) -> PaceMessageRequest? {
        guard !messageCommandContainsBodyOrSendIntent(normalizedTranscript) else { return nil }

        if normalizedTranscript == "open messages"
            || normalizedTranscript == "open messages app"
            || normalizedTranscript == "launch messages"
        {
            return PaceMessageRequest(recipient: nil, text: nil)
        }

        let recipientPrefixes = [
            "open messages to ",
            "open message to ",
            "open messages with ",
            "open message with ",
            "message ",
        ]

        for recipientPrefix in recipientPrefixes {
            guard normalizedTranscript.hasPrefix(recipientPrefix) else { continue }
            let rawRecipientName = String(normalizedTranscript.dropFirst(recipientPrefix.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let recipientName = normalizedRecipientName(rawRecipientName) else { return nil }
            return PaceMessageRequest(recipient: recipientName, text: nil)
        }

        return nil
    }

    private static func messageCommandContainsBodyOrSendIntent(_ normalizedTranscript: String) -> Bool {
        let blockedFragments = [
            " saying ",
            " say ",
            " that ",
            " telling ",
            " tell ",
            " about ",
            " with text ",
            " body ",
            "send message",
            "send a message",
            "text ",
        ]
        return blockedFragments.contains { normalizedTranscript.contains($0) }
    }

    private static func normalizedRecipientName(_ rawRecipientName: String) -> String? {
        guard !rawRecipientName.isEmpty else { return nil }
        guard rawRecipientName.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\{}[]<>")) == nil else {
            return nil
        }

        let words =
            rawRecipientName
            .split(separator: " ")
            .map { word in
                let lowercasedWord = word.lowercased()
                guard let firstCharacter = lowercasedWord.first else { return "" }
                return firstCharacter.uppercased() + lowercasedWord.dropFirst()
            }
        let recipientName = words.joined(separator: " ")
        return recipientName.isEmpty ? nil : recipientName
    }

    private static func parseMusicCommand(from normalizedTranscript: String) -> PaceMusicCommand? {
        switch normalizedTranscript {
        case "play music", "start music", "resume music", "play the music":
            return .play
        case "pause music", "stop music", "pause the music":
            return .pause
        case "toggle music", "play pause music", "play or pause music":
            return .playPause
        case "next song", "next track", "skip song", "skip track", "music next":
            return .next
        case "previous song", "previous track", "last song", "last track", "music previous":
            return .previous
        default:
            return nil
        }
    }

    private static func spokenTextForMusicCommand(_ musicCommand: PaceMusicCommand) -> String {
        switch musicCommand {
        case .play:
            return "playing music."
        case .pause:
            return "pausing music."
        case .playPause:
            return "toggling music."
        case .next:
            return "skipping ahead."
        case .previous:
            return "going back."
        }
    }

    private static func parseSystemAdjustment(
        from normalizedTranscript: String,
        noun: String
    ) -> PaceSystemAdjustment? {
        let direction: PaceAdjustmentDirection
        if normalizedTranscript == "\(noun) up"
            || normalizedTranscript == "turn \(noun) up"
            || normalizedTranscript == "turn the \(noun) up"
            || normalizedTranscript == "increase \(noun)"
            || normalizedTranscript == "raise \(noun)"
            || normalizedTranscript == "make \(noun) louder"
            || normalizedTranscript == "make the \(noun) louder"
            || normalizedTranscript.hasPrefix("\(noun) up ")
            || normalizedTranscript.hasPrefix("turn \(noun) up ")
            || normalizedTranscript.hasPrefix("turn the \(noun) up ")
        {
            direction = .up
        } else if normalizedTranscript == "\(noun) down"
            || normalizedTranscript == "turn \(noun) down"
            || normalizedTranscript == "turn the \(noun) down"
            || normalizedTranscript == "decrease \(noun)"
            || normalizedTranscript == "lower \(noun)"
            || normalizedTranscript == "make \(noun) quieter"
            || normalizedTranscript == "make the \(noun) quieter"
            || normalizedTranscript.hasPrefix("\(noun) down ")
            || normalizedTranscript.hasPrefix("turn \(noun) down ")
            || normalizedTranscript.hasPrefix("turn the \(noun) down ")
        {
            direction = .down
        } else {
            return nil
        }

        return PaceSystemAdjustment(
            direction: direction,
            stepCount: parseStepCount(from: normalizedTranscript)
        )
    }

    private static func parseStepCount(from normalizedTranscript: String) -> Int {
        let tokens =
            normalizedTranscript
            .split(whereSeparator: { !$0.isNumber })
            .compactMap { Int($0) }
        guard let requestedStepCount = tokens.first else { return 2 }
        return max(1, min(requestedStepCount, 10))
    }

    /// Popular web destinations addressable by spoken name. Lets
    /// "open hacker news on chrome" resolve to a URL on the deterministic
    /// fast path (sub-200ms, no VLM, no planner) instead of a multi-second
    /// VLM+planner turn. Only unambiguous WEB destinations belong here —
    /// names that clash with local apps (Music, Maps, Calendar) stay out so
    /// they route to app-launch instead.
    private static let knownWebsiteAliases: [String: String] = [
        "hacker news": "https://news.ycombinator.com",
        "hackernews": "https://news.ycombinator.com",
        "hn": "https://news.ycombinator.com",
        "github": "https://github.com",
        "youtube": "https://youtube.com",
        "gmail": "https://mail.google.com",
        "google": "https://google.com",
        "reddit": "https://reddit.com",
        "twitter": "https://x.com",
        "x": "https://x.com",
        "linkedin": "https://linkedin.com",
        "chatgpt": "https://chatgpt.com",
        "claude": "https://claude.ai",
        "amazon": "https://amazon.com",
        "netflix": "https://netflix.com",
        "wikipedia": "https://wikipedia.org",
        "stack overflow": "https://stackoverflow.com",
        "stackoverflow": "https://stackoverflow.com",
        "product hunt": "https://producthunt.com",
    ]

    static func knownLaunch(_ name: String) -> PaceFastActionParseResult? {
        guard knownWebsiteAliases[name] != nil || knownApplicationAliases[name] != nil else { return nil }
        return parse(transcript: "open " + name)
    }

    // Keep conversational phrasing local only for complete, allowlisted site names.
    // Partial speech, arbitrary domains and unrelated action parsers keep their original rules.
    private static func politeWebsiteCommand(_ transcript: String) -> String? {
        var command = transcript
        for prefix in ["can you ", "could you ", "would you "] where command.hasPrefix(prefix) {
            command.removeFirst(prefix.count)
            break
        }
        if command.hasPrefix("please ") { command.removeFirst("please ".count) }
        for suffix in [", please", " please"] where command.hasSuffix(suffix) {
            command.removeLast(suffix.count)
            break
        }
        return command == transcript ? nil : command
    }

    private static func parseURLCommand(from normalizedTranscript: String, aliasesOnly: Bool) -> String? {
        for prefix in ["open ", "go to ", "visit ", "navigate to "] {
            guard normalizedTranscript.hasPrefix(prefix) else { continue }
            let rawURLTarget = strippingBrowserSuffix(
                from: String(normalizedTranscript.dropFirst(prefix.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            )
            // 1. A literal URL ("github.com", "https://…").
            if !aliasesOnly, let directURL = normalizedURLString(from: rawURLTarget) {
                return directURL
            }
            // 2. A spoken site name ("hacker news", "github").
            if let mappedSiteURL = knownWebsiteAliases[rawURLTarget] {
                return mappedSiteURL
            }
            return nil
        }
        return nil
    }

    /// Preserve an explicitly named browser while the URL parser strips
    /// the suffix from the site name.
    private static func requestedBrowser(in transcript: String) -> String? {
        let browsers = [
            "chrome": "Google Chrome", "google chrome": "Google Chrome", "safari": "Safari",
            "arc": "Arc", "firefox": "Firefox", "edge": "Microsoft Edge", "brave": "Brave Browser",
        ]
        for connector in [" on ", " in ", " using "] {
            guard let range = transcript.range(of: connector, options: .backwards) else { continue }
            if let browser = browsers[String(transcript[range.upperBound...]).trimmingCharacters(in: .whitespaces)] {
                return browser
            }
        }
        return nil
    }

    private static func strippingBrowserSuffix(from target: String) -> String {
        let browserNames: Set<String> = [
            "chrome", "google chrome", "safari", "arc", "firefox",
            "edge", "brave", "the browser", "my browser", "browser",
        ]
        for connector in [" on ", " in ", " using "] {
            guard let connectorRange = target.range(of: connector, options: .backwards) else {
                continue
            }
            let suffix = String(target[connectorRange.upperBound...])
                .trimmingCharacters(in: .whitespaces)
            if browserNames.contains(suffix) {
                return String(target[..<connectorRange.lowerBound])
                    .trimmingCharacters(in: .whitespaces)
            }
        }
        return target
    }

    private static func normalizedURLString(from rawURLTarget: String) -> String? {
        guard !rawURLTarget.isEmpty, !rawURLTarget.contains(" ") else { return nil }
        if rawURLTarget.hasPrefix("http://") || rawURLTarget.hasPrefix("https://") {
            return rawURLTarget
        }
        guard rawURLTarget.contains(".") else { return nil }
        return "https://\(rawURLTarget)"
    }

    /// Proper-cased product names so Pace says "opening Hacker News" rather
    /// than reading the raw URL aloud. Keyed by host (sans "www.").
    private static let websiteDisplayNames: [String: String] = [
        "news.ycombinator.com": "Hacker News",
        "github.com": "GitHub",
        "youtube.com": "YouTube",
        "mail.google.com": "Gmail",
        "google.com": "Google",
        "reddit.com": "Reddit",
        "x.com": "X",
        "twitter.com": "X",
        "linkedin.com": "LinkedIn",
        "chatgpt.com": "ChatGPT",
        "claude.ai": "Claude",
        "amazon.com": "Amazon",
        "netflix.com": "Netflix",
        "wikipedia.org": "Wikipedia",
        "stackoverflow.com": "Stack Overflow",
        "producthunt.com": "Product Hunt",
    ]

    /// A speakable name for an opened URL: the curated product name when the
    /// host is known, otherwise the main domain label capitalized
    /// ("example.com" → "Example"). Never reads the full URL aloud.
    private static func displayNameForOpenedURL(_ urlString: String) -> String {
        guard let host = URL(string: urlString)?.host?.lowercased() else {
            return urlString
        }
        let normalizedHost = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        if let curatedName = websiteDisplayNames[normalizedHost] {
            return curatedName
        }
        let hostLabels = normalizedHost.split(separator: ".")
        guard hostLabels.count >= 2 else { return normalizedHost }
        let mainLabel = String(hostLabels[hostLabels.count - 2])
        return mainLabel.prefix(1).uppercased() + mainLabel.dropFirst()
    }

    private static func parseKnownApplicationCommand(from normalizedTranscript: String) -> String? {
        let candidateApplicationName: String?
        if normalizedTranscript.hasPrefix("open app ") {
            candidateApplicationName = String(normalizedTranscript.dropFirst("open app ".count))
        } else if normalizedTranscript.hasPrefix("open application ") {
            candidateApplicationName = String(normalizedTranscript.dropFirst("open application ".count))
        } else if normalizedTranscript.hasPrefix("open ") {
            candidateApplicationName = String(normalizedTranscript.dropFirst("open ".count))
        } else if normalizedTranscript.hasPrefix("launch ") {
            candidateApplicationName = String(normalizedTranscript.dropFirst("launch ".count))
        } else if normalizedTranscript.hasPrefix("start ") {
            candidateApplicationName = String(normalizedTranscript.dropFirst("start ".count))
        } else {
            candidateApplicationName = nil
        }

        guard let candidateApplicationName else { return nil }
        let normalizedCandidate =
            candidateApplicationName
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return knownApplicationAliases[normalizedCandidate]
    }
}
