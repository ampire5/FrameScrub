import Testing
@testable import FrameScrubCore

@Suite struct PulsePlanTests {
    private let source = VirtualCutSource(kind: .file, locator: "/fixture.mp4", version: "fixture-v1")

    @Test func sevenMinuteBudgetSamplesAllTwoHours() throws {
        let plan = try PulsePlanner.budget(source: source, duration: 7200, target: 420)
        let first = try #require(plan.spans.first)
        let last = try #require(plan.spans.last)
        #expect(plan.spans.count == 210)
        #expect(abs(plan.duration - 420) < 1e-8)
        #expect(abs((first.start + first.end) / 2 - 7200.0 / 420) < 1e-8)
        #expect(abs((last.start + last.end) / 2 - (7200 - 7200.0 / 420)) < 1e-8)
    }

    @Test func fixedSpacingRetainsWholeSelectionsAndShortTail() throws {
        let long = try PulsePlanner.interval(source: source, duration: 7200, spacing: 30, length: 2)
        #expect(long.spans.count == 240)
        #expect(long.duration == 480)
        let fixture = try PulsePlanner.interval(source: source, duration: 120, spacing: 10, length: 2)
        #expect(fixture.spans.count == 12)
        #expect(fixture.duration == 24)
        let tail = try PulsePlanner.interval(source: source, duration: 21, spacing: 10, length: 2)
        #expect(tail.spans.map(\.range) == [0..<2, 10..<12, 20..<21])
        #expect(tail.duration == 5)
    }

    @Test func fullBudgetAndOverlappingIntervalPlaySelectedRegionContinuously() throws {
        let range = 10.0..<25.0
        let budget = try PulsePlanner.budget(source: source, duration: 30, target: 20, range: range)
        let interval = try PulsePlanner.interval(source: source, duration: 30, spacing: 4, length: 7, range: range)
        #expect(budget.spans.map(\.range) == [range])
        #expect(interval == budget)
        #expect(interval.duration == 15)
        #expect(interval.sourceDuration == 30)
    }

    @Test func rejectsInvalidSourceAndArithmeticInputs() {
        for invalid: Double in [.nan, -.infinity, .infinity, -1, 0] {
            #expect(throws: PulsePlanner.Failure.invalidParameters) {
                try PulsePlanner.budget(source: source, duration: 120, target: invalid)
            }
            #expect(throws: PulsePlanner.Failure.invalidParameters) {
                try PulsePlanner.interval(source: source, duration: 120, spacing: 10, length: invalid)
            }
            #expect(throws: PulsePlanner.Failure.invalidParameters) {
                try PulsePlanner.interval(source: source, duration: invalid, spacing: 10, length: 2)
            }
        }
        #expect(throws: PulsePlanner.Failure.invalidParameters) {
            try PulsePlanner.budget(source: source, duration: 30, target: 10, range: 7..<7)
        }
        #expect(throws: PulsePlanner.Failure.invalidParameters) {
            try PulsePlanner.interval(source: source, duration: 30, spacing: 10, length: 2, range: 10..<31)
        }
        let badSource = VirtualCutSource(kind: .file, locator: "/fixture.mp4", version: "")
        #expect(throws: PulsePlanner.Failure.invalidParameters) {
            try PulsePlanner.interval(source: badSource, duration: 30, spacing: 10, length: 2)
        }
    }

    @Test func capPreservesBudgetCoverageAndReportsUnrepresentableSpacing() throws {
        let capped = try PulsePlanner.budget(source: source, duration: 7200, target: 420,
                                             preferredLength: .leastNonzeroMagnitude)
        #expect(capped.spans.count == VirtualCutTimeline.maximumRanges)
        #expect(abs(capped.duration - 420) < 1e-6)
        #expect((capped.spans.last?.start ?? 0) > 7190)
        #expect(throws: PulsePlanner.Failure.spacingTooSmall(minimum: 3.6)) {
            try PulsePlanner.interval(source: source, duration: 7200, spacing: 1, length: 0.5)
        }
        let full = try PulsePlanner.interval(source: source, duration: 7200, spacing: 3.6, length: 1)
        #expect(full.spans.count == VirtualCutTimeline.maximumRanges)
        #expect((full.spans.last?.start ?? 0) > 7190)
    }

    @Test func variableFrameTimesUseSourcePTSAndRetainLastPicture() throws {
        let index = FrameIndex(pts: [300, 305, 305, 317, 355], keyframePTS: [300], timeBase: 0.01)
        let plan = try PulsePlanner.interval(source: source, duration: 0.6, spacing: 0.25, length: 0.12, index: index)
        #expect(plan.spans.count == 3)
        #expect(plan.spans[0].range == index.seconds(forFrame: 0)..<index.seconds(forFrame: 2))
        #expect(plan.spans[1].range == index.seconds(forFrame: 2)..<index.seconds(forFrame: 3))
        #expect(plan.spans[2].range == index.seconds(forFrame: 3)..<0.6)
        #expect(abs(plan.duration - 0.6) < 1e-10)
        #expect(plan.spanIndex(atSourceTime: index.seconds(forFrame: 3)) == 2)
    }

    @Test func shortSelectionsReuseVisiblePictureWithoutRepeatingIt() throws {
        let index = FrameIndex(pts: [0, 100, 400], keyframePTS: [0], timeBase: 0.01)
        let plan = try PulsePlanner.budget(source: source, duration: 5, target: 0.01, index: index)
        #expect(plan.spans.map(\.range) == [1..<4])
        let dense = try PulsePlanner.interval(source: source, duration: 5, spacing: 0.2, length: 0.1, index: index)
        #expect(dense.spans.map(\.range) == [0..<1, 1..<4, 4..<5])
        #expect(dense.spans.map(\.id) == [0, 5, 20])
        #expect(throws: PulsePlanner.Failure.noPictures) {
            try PulsePlanner.budget(source: source, duration: 5, target: 0.02, range: 1.1..<1.2, index: index)
        }
    }

    @Test func timelineKeepsHalfOpenJoinsAndDoesNotMapGaps() throws {
        let plan = try PulsePlanner.interval(source: source, duration: 21, spacing: 10, length: 2)
        let before = try #require(plan.location(at: 2.0.nextDown))
        let join = try #require(plan.location(at: 2))
        let end = try #require(plan.location(at: 5))
        #expect(before.spanIndex == 0)
        #expect(before.sourceTime < 2)
        #expect(join.spanIndex == 1)
        #expect(join.sourceTime == 10)
        #expect(end.spanIndex == 2)
        #expect(end.sourceTime == 21.0.nextDown)
        #expect(plan.programTime(spanIndex: 1, sourceTime: 11) == 3)
        #expect(plan.spanIndex(atSourceTime: 2) == nil)
        #expect(plan.spanIndex(atSourceTime: 10) == 1)
        #expect(plan.location(at: .nan) == nil)
    }

    @Test func planValidatesCoverageAndPreservesEvents() throws {
        let first = try #require(HighlightSpan(id: 5, start: 0, end: 3, eventTime: 2))
        let duplicateID = try #require(HighlightSpan(id: 5, start: 3, end: 5))
        let overlap = try #require(HighlightSpan(id: 6, start: 2, end: 5))
        #expect(HighlightPlan(source: source, duration: 5, spans: [first, duplicateID]) == nil)
        #expect(HighlightPlan(source: source, duration: 5, spans: [first, overlap]) == nil)
        #expect(HighlightPlan(source: source, duration: 2, spans: [first]) == nil)
        #expect(HighlightSpan(id: 5, start: 0, end: 3, eventTime: 3) == nil)
        let plan = try #require(HighlightPlan(source: source, duration: 5, spans: [first]))
        let index = FrameIndex(pts: [20, 22, 24], keyframePTS: [20], timeBase: 1)
        let clipped = try #require(plan.snapped(to: index, within: 1..<4))
        #expect(clipped.spans[0].range == 2..<4)
        #expect(clipped.spans[0].eventTime == 2)
    }
}
