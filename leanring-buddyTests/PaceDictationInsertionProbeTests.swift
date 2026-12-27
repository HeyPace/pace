import AppKit
import ApplicationServices
import Testing

@testable import Pace

@MainActor
struct PaceDictationInsertionProbeTests {
    typealias Snapshot = PaceDictationInsertionProbe.Snapshot

    @Test func acceptsOnlyMatchingUTF16DeltasOnSameField() {
        let first = AXUIElementCreateApplication(42)
        let other = AXUIElementCreateApplication(43)
        let start = Snapshot(field: first, length: 10, caret: 2)
        let units = "🦋".utf16.count
        #expect(start.matches(Snapshot(field: first, length: 12, caret: 4), insertedUnits: units))
        #expect(!start.matches(Snapshot(field: first, length: 12, caret: 3), insertedUnits: units))
        #expect(!start.matches(Snapshot(field: first, length: 11, caret: 4), insertedUnits: units))
        #expect(!start.matches(Snapshot(field: other, length: 12, caret: 4), insertedUnits: units))
        #expect(!start.matches(start, insertedUnits: 0))
    }

    @Test func observesOnlyTwoIntervalsAndExcludesFirstGrapheme() async {
        let field = AXUIElementCreateApplication(42)
        var samples = [
            Snapshot(field: field, length: 2, caret: 2),
            Snapshot(field: field, length: 5, caret: 5),
            Snapshot(field: field, length: 5, caret: 5),
            Snapshot(field: field, length: 5, caret: 5),
        ]
        let probe = PaceDictationInsertionProbe(
            permitted: { true }, sample: { _, _ in samples.removeFirst() })
        probe.prepare(totalUnits: 5)
        for units in [2, 1, 1, 1] {
            probe.didPost(target: 42, units: units)
            await probe.pending?.value
            probe.endInterval()
        }
        probe.finish(posted: true)
        #expect(probe.auditDetail == "dictation_suffix_geometry_match")
        probe.prepare(totalUnits: 2)
        for _ in 0..<2 {
            probe.didPost(target: 42, units: 1)
            await probe.pending?.value
            probe.endInterval()
        }
        probe.finish(posted: true)
        #expect(probe.auditDetail == "dictation_suffix_geometry_inconclusive")
        #expect(samples.isEmpty)
    }

    @Test func singleGraphemeOrDisabledPermissionDoesNotSample() async {
        var allowed = true
        var samples = 0
        let probe = PaceDictationInsertionProbe(
            permitted: { allowed },
            sample: { _, _ in
                samples += 1
                return nil
            })
        for units in [[2], [1, 1]] {
            probe.prepare(totalUnits: 2)
            for count in units {
                probe.didPost(target: 42, units: count)
                await probe.pending?.value
                probe.endInterval()
            }
            probe.finish(posted: true)
            #expect(probe.auditDetail == nil)
            allowed = false
        }
        #expect(samples == 0)
    }

    @Test func timeoutRevocationAndUnstableDestinationsStayUnknown() async {
        let field = AXUIElementCreateApplication(42)
        let replacement = AXUIElementCreateApplication(43)
        for scenario in ["late", "timeout", "revoked", "changedField", "changedApp", "failed"] {
            var allowed = true
            var samples = 0
            let probe = PaceDictationInsertionProbe(
                permitted: { allowed },
                sample: { _, initial in
                    samples += 1
                    if initial != nil && scenario == "timeout" { return nil }
                    let destination = initial != nil && scenario == "changedField" ? replacement : field
                    return Snapshot(field: destination, length: samples, caret: samples)
                })
            probe.prepare(totalUnits: 2)
            probe.didPost(target: 42, units: 1)
            let baseline = probe.pending
            if scenario == "late" { probe.endInterval() }
            await baseline?.value
            probe.endInterval()
            if scenario == "revoked" { allowed = false }
            probe.didPost(target: scenario == "changedApp" ? 43 : 42, units: 1)
            await probe.pending?.value
            probe.endInterval()
            probe.finish(posted: scenario != "failed")
            #expect(probe.auditDetail == nil)
            if scenario == "late" { #expect(samples == 0) }
            if scenario == "changedApp" || scenario == "revoked" { #expect(samples == 1) }
        }
    }

    @Test func requireOneConsistentCollapsedSelection() {
        func range(_ location: Int, _ length: Int = 0) -> AXValue {
            var value = CFRange(location: location, length: length)
            return AXValueCreate(.cfRange, &value)!
        }
        let caret = range(3)
        #expect(PaceDictationInsertionProbe.singleCaret(primary: caret, ranges: [caret]) == 3)
        #expect(PaceDictationInsertionProbe.singleCaret(primary: caret, ranges: [caret, range(5)]) == nil)
        #expect(PaceDictationInsertionProbe.singleCaret(primary: caret, ranges: [range(5)]) == nil)
        #expect(PaceDictationInsertionProbe.singleCaret(primary: caret, ranges: [range(3, 1)]) == nil)
        #expect(PaceDictationInsertionProbe.singleCaret(primary: caret, ranges: []) == nil)
    }

    @Test func keyboardPermissionsPreventPostsAndSampling() async {
        for enabled in [false, true] {
            let executor = PaceActionExecutor(
                actionsAreEnabledOverride: enabled, accessibilityPermissionCheck: { false })
            var samples = 0
            let probe = PaceDictationInsertionProbe(
                permitted: { false },
                sample: { _, _ in
                    samples += 1
                    return nil
                })
            probe.prepare(totalUnits: 3)
            let posted = await executor.typeText("a🦋", insertionProbe: probe)
            probe.finish(posted: posted)
            #expect(!posted)
            #expect(samples == 0)
            #expect(probe.pending == nil)
            #expect(probe.auditDetail == nil)
        }
    }

    @Test func ordinaryAppKitAreaHasNoSubroleAndSupportsSuffixMeasurement() async {
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 240, height: 80))
        #expect(editor.accessibilityRole() == .textArea)
        #expect(editor.accessibilitySubrole() == nil)
        var absent = AXError.attributeUnsupported
        let noSubrole = AXValueCreate(.axError, &absent)!
        #expect(PaceDictationInsertionProbe.allows(role: kAXTextAreaRole, subrole: noSubrole))
        #expect(!PaceDictationInsertionProbe.allows(role: kAXTextFieldRole, subrole: noSubrole))
        #expect(!PaceDictationInsertionProbe.allows(role: kAXTextFieldRole, subrole: kAXSecureTextFieldSubrole))
        var failure = AXError.cannotComplete
        #expect(!PaceDictationInsertionProbe.allows(role: kAXTextAreaRole, subrole: AXValueCreate(.axError, &failure)!))

        let field = AXUIElementCreateApplication(42)
        let probe = PaceDictationInsertionProbe(
            permitted: { true },
            sample: { _, _ in
                let range = editor.accessibilitySelectedTextRange()
                guard editor.accessibilitySelectedTextRanges()?.count == 1, range.length == 0 else { return nil }
                return Snapshot(field: field, length: editor.accessibilityNumberOfCharacters(), caret: range.location)
            })
        let fixture = "ab🦋"
        probe.prepare(totalUnits: fixture.utf16.count)
        for character in fixture {
            editor.insertText(String(character), replacementRange: editor.selectedRange())
            probe.didPost(target: 42, units: String(character).utf16.count)
            await probe.pending?.value
            probe.endInterval()
        }
        probe.finish(posted: true)
        #expect(probe.auditDetail == "dictation_suffix_geometry_match")
    }
}
