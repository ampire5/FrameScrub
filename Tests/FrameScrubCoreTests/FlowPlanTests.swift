import Testing
@testable import FrameScrubCore

private let flowSource = VirtualCutSource(kind: .file, locator: "/fixture.mov", version: "fixture")

private func event(_ time: Double, score: Double = 0.8, reason: ActivityReason = .pictureChange) throws -> ActivitySample {
    try #require(ActivitySample(start: max(0, time - 0.5), end: time, score: score, reason: reason))
}

@Suite struct FlowPlanTests {
    @Test func includesBoundaryEventsAndGroupsNearbyChangesAtEqualBudget() throws {
        let pulse = try PulsePlanner.budget(source: flowSource, duration: 120, target: 24)
        let samples = try [event(0.5), event(60), event(60.4, score: 0.9), event(119.5)]
        let activity = ActivityMap(duration: 120, samples: samples)
        let flow = FlowPlanner.plan(baseline: pulse, activity: activity)
        #expect(flow.spans.compactMap(\.eventTime) == [0.5, 60.4, 119.5])
        #expect(flow.spans.first?.start == 0)
        #expect(flow.spans.last?.end == 120)
        #expect(abs(flow.duration - pulse.duration) < 1e-8)
        #expect(zip(flow.spans, flow.spans.dropFirst()).allSatisfy { $0.0.end <= $0.1.start })
    }

    @Test func absentSignalReturnsTheSamePlanAndUnknownBucketsRetainCoverage() throws {
        let pulse = try PulsePlanner.budget(source: flowSource, duration: 120, target: 24)
        let empty = ActivityMap(duration: 120, samples: [])
        #expect(FlowPlanner.plan(baseline: pulse, activity: empty) == pulse)
        let activity = ActivityMap(duration: 120, samples: [try event(2)])
        let flow = FlowPlanner.plan(baseline: pulse, activity: activity)
        #expect(flow.spans.first?.eventTime == 2)
        #expect(Array(flow.spans.dropFirst()) == Array(pulse.spans.dropFirst()))
    }

    @Test func calmMeasuredNeighborLendsContextButKeepsItsOwnSample() throws {
        let pulse = try PulsePlanner.budget(source: flowSource, duration: 30, target: 6)
        let stillBefore = try #require(ActivitySample(start: 0, end: 10, score: 0, reason: .pictureChange))
        let stillAfter = try #require(ActivitySample(start: 20, end: 30, score: 0, reason: .pictureChange))
        let activity = ActivityMap(duration: 30, samples: [stillBefore, try event(15), stillAfter])
        let flow = FlowPlanner.plan(baseline: pulse, activity: activity)
        #expect(flow.spans[0].end - flow.spans[0].start == 1)
        #expect(flow.spans[1].end - flow.spans[1].start == 4)
        #expect(flow.spans[2].end - flow.spans[2].start == 1)
        #expect(flow.spans[1].eventTime == 15)
        #expect(abs(flow.duration - pulse.duration) < 1e-8)
    }

    @Test func tiesPreferEarlierEventAndPlanDoesNotChangeWhenMapChanges() throws {
        let pulse = try PulsePlanner.budget(source: flowSource, duration: 40, target: 4)
        let first = try event(3)
        let second = try event(8)
        let activity = ActivityMap(duration: 40, samples: [first, second])
        let flow = FlowPlanner.plan(baseline: pulse, activity: activity)
        #expect(flow.spans.first?.eventTime == 3)
        let laterMap = ActivityMap(duration: 40, samples: [first, second, try event(11, score: 1)])
        #expect(FlowPlanner.plan(baseline: pulse, activity: laterMap).spans.first?.eventTime == 11)
        #expect(flow.spans.first?.eventTime == 3)
    }
}

@Suite struct FlowQualityTests {
    @Test func includesMoreAnnotatedEventsThanPulseAtEqualBudget() throws {
        let pulse = try PulsePlanner.budget(source: flowSource, duration: 120, target: 24)
        let annotations = [3.0, 27.0, 61.0, 82.0, 113.0]
        var samples = try annotations.map { try event($0, score: 0.72) }
        // A strong cut and a global lighting change compete with the annotated changes.
        samples.append(try event(5, score: 0.98, reason: .sceneCut))
        samples.append(try event(25, score: 0.16, reason: .lightingChange))
        let flow = FlowPlanner.plan(baseline: pulse, activity: ActivityMap(duration: 120, samples: samples))
        func hits(_ plan: HighlightPlan) -> Int {
            annotations.filter { event in plan.spans.contains { $0.range.contains(event) } }.count
        }
        #expect(hits(flow) == annotations.count)
        #expect(hits(flow) > hits(pulse))
        #expect(abs(flow.duration - pulse.duration) < 1e-8)
    }

    @Test func longMeasuredPanDoesNotDominateAShortLocalEvent() throws {
        let pulse = try PulsePlanner.budget(source: flowSource, duration: 20, target: 2)
        let pan = try (1...10).map { try event(Double($0) * 0.5, score: 0.82) }
        let short = try event(18, score: 0.65)
        let map = ActivityMap(duration: 20, samples: pan + [short])
        let flow = FlowPlanner.plan(baseline: pulse, activity: map)
        #expect(map.peaks.count == 2)
        #expect(flow.spans.first?.eventTime == 18)
    }
}
