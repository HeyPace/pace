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
    private let sample: @MainActor () -> Snapshot?
    private var before: Snapshot?
    private(set) var auditDetail: String?

    init(permitted: @escaping () -> Bool, sample: @escaping @MainActor () -> Snapshot? = focusedCaret) {
        self.permitted = permitted
        self.sample = sample
    }

    func beginIfStillFocused(
        target: pid_t, frontmost: () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    ) -> Bool {
        begin()
        return frontmost() == target
    }

    func begin() {
        auditDetail = nil
        before = !Task.isCancelled && permitted() ? sample() : nil
    }

    func finish(posted: Bool, insertedUnits: Int) {
        defer { before = nil }
        guard posted, !Task.isCancelled, let before, permitted(), let after = sample(),
            before.field == after.field
        else { return }
        auditDetail =
            before.matches(after, insertedUnits: insertedUnits)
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

    private static func focusedCaret() -> Snapshot? {
        guard !IsSecureEventInputEnabled(), AXIsProcessTrusted(),
            PaceScreenWatchSessionSnapshot.current().allowsScreenWatch,
            let app = NSWorkspace.shared.frontmostApplication,
            !PaceScreenSuggestionPrivacy.isSensitiveApplication(app.bundleIdentifier),
            app.processIdentifier != getpid()
        else { return nil }
        let process = app.processIdentifier
        let application = AXUIElementCreateApplication(process)
        var focused: CFTypeRef?
        guard AXUIElementSetMessagingTimeout(application, 0.015) == .success,
            AXUIElementCopyAttributeValue(application, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
            let focused, CFGetTypeID(focused) == AXUIElementGetTypeID()
        else { return nil }
        let field = focused as! AXUIElement
        var owner: pid_t = 0
        var roleValues: CFArray?
        let roleKeys = [kAXRoleAttribute, kAXSubroleAttribute] as CFArray
        guard AXUIElementGetPid(field, &owner) == .success, owner == process,
            AXUIElementSetMessagingTimeout(field, 0.015) == .success,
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
