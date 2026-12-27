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
        #expect(probe.auditDetail == "dictation_suffix_geometry_mismatch")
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
}
