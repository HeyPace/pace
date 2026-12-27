import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// One direct dictation only. No field value, selected text, app identity, or coordinates enter the audit.
@MainActor
final class PaceDictationInsertionProbe {
    // Immutable AX identity crosses executors for equality checks only.
    nonisolated struct Snapshot: @unchecked Sendable {
        let field: AXUIElement
        let length: Int
        let caret: Int

        func matches(_ after: Snapshot, insertedUnits: Int) -> Bool {
            insertedUnits > 0 && field == after.field
                && length >= 0 && caret >= 0 && caret <= length
                && after.length >= length && after.caret >= caret
                && after.length - length == insertedUnits && after.caret - caret == insertedUnits
        }
    }

    private let permitted: () -> Bool
    private let sample: @MainActor (pid_t, Snapshot?) async -> Snapshot?
    private var baseline: (target: pid_t, snapshot: Snapshot, suffix: Int)?
    private var remaining = 0
    private var first = false
    private var observation: String?
    private(set) var pending: Task<Void, Never>?
    private(set) var auditDetail: String?

    init(
        permitted: @escaping () -> Bool,
        sample: @escaping @MainActor (pid_t, Snapshot?) async -> Snapshot? = { await capture($0, matching: $1) }
    ) {
        self.permitted = permitted
        self.sample = sample
    }

    func prepare(totalUnits: Int) {
        endInterval()
        remaining = totalUnits
        first = true
        baseline = nil
        observation = nil
        auditDetail = nil
    }

    /// Observe only during the existing inter-key pauses, after the first and last posts.
    /// No baseline exists for the first grapheme. A match only corroborates the suffix.
    func didPost(target: pid_t, units: Int) {
        guard units > 0, units <= remaining else { return }
        remaining -= units
        let isFirst = first
        first = false
        guard !Task.isCancelled, isFirst ? remaining > 0 : remaining == 0,
            isFirst || baseline?.target == target
        else { return }
        let previous = baseline
        let suffix = remaining
        pending = Task { @MainActor [weak self] in
            // Give the target time to consume the boundary key without extending the keyboard's pause.
            try? await Task.sleep(nanoseconds: 3_000_000)
            guard let self, !Task.isCancelled, self.permitted(),
                let result = await self.sample(target, previous?.snapshot),
                !Task.isCancelled, self.permitted()
            else { return }
            if let previous {
                guard previous.snapshot.field == result.field else { return }
                self.observation =
                    previous.snapshot.matches(result, insertedUnits: previous.suffix)
                    ? "dictation_suffix_geometry_match" : "dictation_suffix_geometry_inconclusive"
            } else {
                self.baseline = (target, result, suffix)
            }
        }
    }

    func endInterval() {
        pending?.cancel()
        pending = nil
    }

    func finish(posted: Bool) {
        endInterval()
        defer { baseline = nil }
        guard posted, !Task.isCancelled, remaining == 0, let observation, permitted() else { return }
        auditDetail = observation
    }

    @concurrent private static func capture(_ target: pid_t, matching initial: Snapshot?) async -> Snapshot? {
        guard !Task.isCancelled, let field = focusedField(target),
            initial == nil || initial?.field == field, !Task.isCancelled,
            let result = focusedCaret(field, target), !Task.isCancelled, focusedField(target) == field
        else { return nil }
        return result
    }

    nonisolated static func singleCaret(primary: Any, ranges: Any) -> Int? {
        guard let array = ranges as? [Any], array.count == 1 else { return nil }
        func location(_ raw: Any) -> Int? {
            guard CFGetTypeID(raw as CFTypeRef) == AXValueGetTypeID() else { return nil }
            let value = raw as! AXValue
            var range = CFRange()
            guard AXValueGetType(value) == .cfRange, AXValueGetValue(value, .cfRange, &range),
                range.length == 0, range.location >= 0
            else { return nil }
            return range.location
        }
        guard let caret = location(primary), location(array[0]) == caret else { return nil }
        return caret
    }

    nonisolated private static func focusedField(_ process: pid_t) -> AXUIElement? {
        guard !IsSecureEventInputEnabled(), AXIsProcessTrusted(),
            PaceScreenWatchSessionSnapshot.current().allowsScreenWatch,
            let app = NSWorkspace.shared.frontmostApplication,
            !PaceScreenSuggestionPrivacy.isSensitiveApplication(app.bundleIdentifier),
            app.processIdentifier == process, process != getpid()
        else { return nil }
        let application = AXUIElementCreateApplication(process)
        var focused: CFTypeRef?
        guard AXUIElementSetMessagingTimeout(application, 0.015) == .success,
            AXUIElementCopyAttributeValue(application, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
            let focused, CFGetTypeID(focused) == AXUIElementGetTypeID()
        else { return nil }
        let field = focused as! AXUIElement
        var owner: pid_t = 0
        guard AXUIElementGetPid(field, &owner) == .success, owner == process else { return nil }
        return field
    }

    nonisolated static func allows(role: String, subrole: Any) -> Bool {
        guard role == kAXTextFieldRole || role == kAXTextAreaRole else { return false }
        if let name = subrole as? String {
            return name == kAXUnknownSubrole || name == kAXSearchFieldSubrole
        }
        // AppKit reports no subrole on ordinary NSTextView. Do not relax the text-field guard.
        guard role == kAXTextAreaRole, CFGetTypeID(subrole as CFTypeRef) == AXValueGetTypeID() else { return false }
        let value = subrole as! AXValue
        var status = AXError.success
        guard AXValueGetType(value) == .axError, AXValueGetValue(value, .axError, &status) else { return false }
        return status == .attributeUnsupported || status == .noValue
    }

    nonisolated private static func focusedCaret(_ field: AXUIElement, _ process: pid_t) -> Snapshot? {
        var roleValues: CFArray?
        let roleKeys = [kAXRoleAttribute, kAXSubroleAttribute] as CFArray
        guard AXUIElementSetMessagingTimeout(field, 0.015) == .success,
            AXUIElementCopyMultipleAttributeValues(field, roleKeys, [], &roleValues) == .success,
            let roles = roleValues as? [Any], roles.count == 2,
            let role = roles[0] as? String, allows(role: role, subrole: roles[1])
        else { return nil }

        // A single attempt, never poll or retry the keystrokes. Skip nonempty selections.
        let keys =
            [kAXNumberOfCharactersAttribute, kAXSelectedTextRangeAttribute, kAXSelectedTextRangesAttribute] as CFArray
        var values: CFArray?
        guard !Task.isCancelled, !IsSecureEventInputEnabled(),
            AXUIElementCopyMultipleAttributeValues(field, keys, [], &values) == .success,
            let fields = values as? [Any], fields.count == 3, let length = fields[0] as? Int,
            let caret = singleCaret(primary: fields[1], ranges: fields[2]), caret <= length,
            NSWorkspace.shared.frontmostApplication?.processIdentifier == process,
            !IsSecureEventInputEnabled()
        else { return nil }
        return Snapshot(field: field, length: length, caret: caret)
    }
}
