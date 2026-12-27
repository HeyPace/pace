import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// One direct dictation only. No field value, selected text, app identity, or coordinates enter the audit.
@MainActor
final class PaceDictationInsertionProbe {
    struct Snapshot {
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
    private let focused: @MainActor (pid_t) -> AXUIElement?
    private let sample: @MainActor (AXUIElement, pid_t) -> Snapshot?
    private var before: (target: pid_t, snapshot: Snapshot)?
    private(set) var auditDetail: String?

    init(
        permitted: @escaping () -> Bool,
        focused: @escaping @MainActor (pid_t) -> AXUIElement? = focusedField,
        sample: @escaping @MainActor (AXUIElement, pid_t) -> Snapshot? = focusedCaret
    ) {
        self.permitted = permitted
        self.focused = focused
        self.sample = sample
    }

    func beginIfStillFocused(
        target: pid_t, frontmost: () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    ) -> Bool {
        auditDetail = nil
        before = nil
        guard !Task.isCancelled, frontmost() == target else { return false }
        guard permitted(), let field = focused(target) else { return frontmost() == target }
        let snapshot = sample(field, target)
        guard !Task.isCancelled, permitted(), focused(target) == field, frontmost() == target else { return false }
        if let snapshot { before = (target, snapshot) }
        return true
    }

    func finish(posted: Bool, insertedUnits: Int) {
        defer { before = nil }
        guard posted, !Task.isCancelled, let before, permitted(),
            focused(before.target) == before.snapshot.field,
            let after = sample(before.snapshot.field, before.target)
        else { return }
        auditDetail =
            before.snapshot.matches(after, insertedUnits: insertedUnits)
            ? "dictation_geometry_match" : "dictation_geometry_mismatch"
    }

    static func singleCaret(primary: Any, ranges: Any) -> Int? {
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

    private static func focusedField(_ process: pid_t) -> AXUIElement? {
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

    private static func focusedCaret(_ field: AXUIElement, _ process: pid_t) -> Snapshot? {
        var roleValues: CFArray?
        let roleKeys = [kAXRoleAttribute, kAXSubroleAttribute] as CFArray
        guard AXUIElementSetMessagingTimeout(field, 0.015) == .success,
            AXUIElementCopyMultipleAttributeValues(field, roleKeys, [], &roleValues) == .success,
            let roles = roleValues as? [Any], roles.count == 2,
            let role = roles[0] as? String, role == kAXTextFieldRole || role == kAXTextAreaRole,
            let subrole = roles[1] as? String, subrole == kAXUnknownSubrole || subrole == kAXSearchFieldSubrole
        else { return nil }

        // A single attempt, never poll or retry the keystrokes. Skip nonempty selections.
        let keys =
            [kAXNumberOfCharactersAttribute, kAXSelectedTextRangeAttribute, kAXSelectedTextRangesAttribute] as CFArray
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(field, keys, [], &values) == .success,
            let fields = values as? [Any], fields.count == 3, let length = fields[0] as? Int,
            let caret = singleCaret(primary: fields[1], ranges: fields[2]), caret <= length,
            NSWorkspace.shared.frontmostApplication?.processIdentifier == process,
            !IsSecureEventInputEnabled()
        else { return nil }
        return Snapshot(field: field, length: length, caret: caret)
    }
}
