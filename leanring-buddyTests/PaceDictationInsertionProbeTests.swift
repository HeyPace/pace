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

    @Test func permissionLossOrFailedPostNeverSamplesAgain() {
        var allowed = false
        var samples = 0
        let probe = PaceDictationInsertionProbe(
            permitted: { allowed },
            sample: {
                samples += 1
                return Snapshot(field: AXUIElementCreateApplication(42), length: 10, caret: 2)
            })
        probe.begin()
        probe.finish(posted: true, insertedUnits: 2)
        #expect(samples == 0)
        allowed = true
        probe.begin()
        allowed = false
        probe.finish(posted: true, insertedUnits: 2)
        #expect(samples == 1)
        allowed = true
        probe.begin()
        probe.finish(posted: false, insertedUnits: 2)
        #expect(samples == 2)
        #expect(probe.auditDetail == nil)
    }

    @Test func onlyASingleFixedLabelLeavesAnObservedPair() {
        let field = AXUIElementCreateApplication(42)
        var samples = [
            Snapshot(field: field, length: 1, caret: 1),
            Snapshot(field: field, length: 3, caret: 3),
            Snapshot(field: field, length: 3, caret: 3),
            Snapshot(field: field, length: 3, caret: 3),
        ]
        let probe = PaceDictationInsertionProbe(permitted: { true }, sample: { samples.removeFirst() })
        probe.begin()
        probe.finish(posted: true, insertedUnits: 2)
        #expect(probe.auditDetail == "dictation_geometry_match")
        probe.begin()
        probe.finish(posted: true, insertedUnits: 1)
        #expect(probe.auditDetail == "dictation_geometry_mismatch")
        #expect(samples.isEmpty)
    }

    @Test func appSwitchDuringSamplingCancelsPosting() {
        var front: pid_t = 42
        let probe = PaceDictationInsertionProbe(
            permitted: { true },
            sample: {
                front = 43
                return nil
            })
        #expect(!probe.beginIfStillFocused(target: front, frontmost: { front }))
        #expect(probe.beginIfStillFocused(target: 43, frontmost: { front }))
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
