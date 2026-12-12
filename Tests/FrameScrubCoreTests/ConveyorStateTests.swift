import Foundation
import Testing
@testable import FrameScrubCore

@Suite struct ConveyorStateTests {
    private func plan(count: Int) throws -> HighlightPlan {
        let source = VirtualCutSource(kind: .file, locator: "/test-clip.mp4", version: "version")
        let spans = (0..<count).compactMap { offset in
            HighlightSpan(id: offset + 10, start: Double(offset * 5), end: Double(offset * 5 + 2))
        }
        return try #require(HighlightPlan(source: source, duration: 30, spans: spans))
    }

    @Test func oneSpanHasNoDuplicateTargets() throws {
        let plan = try plan(count: 1)
        var conveyor = try #require(ConveyorState(plan: plan, spanIndex: 0, sourceSeconds: 1.25))
        #expect(conveyor.previous == nil)
        #expect(conveyor.next == nil)
        #expect(conveyor.current.spanID == 10)
        #expect(conveyor.current.localTime == 1.25)
        let backward = conveyor.request(step: -1)
        let forward = conveyor.request(step: 1)
        #expect(backward == nil)
        #expect(forward == nil)
    }

    @Test func rapidReversalKeepsOnlyTheLatestTarget() throws {
        let plan = try plan(count: 3)
        var conveyor = try #require(ConveyorState(plan: plan, spanIndex: 0, sourceSeconds: 1))
        let firstRequest = conveyor.request(step: 1)
        let secondRequest = conveyor.request(step: 1)
        let lastRequest = conveyor.request(step: -1)
        let forward = try #require(firstRequest)
        let again = try #require(secondRequest)
        let back = try #require(lastRequest)
        #expect(forward.position.spanIndex == 1)
        #expect(again.position.spanIndex == 2)
        #expect(back.position.spanIndex == 1)
        let acceptedSecond = conveyor.confirm(again)
        let acceptedFirst = conveyor.confirm(forward)
        #expect(!acceptedSecond)
        #expect(!acceptedFirst)
        #expect(conveyor.current.spanIndex == 0)
        let acceptedLatest = conveyor.confirm(back, shownSeconds: 5.5)
        #expect(acceptedLatest)
        #expect(conveyor.current.spanIndex == 1)
        #expect(conveyor.current.localTime == 0.5)
        #expect(conveyor.previous?.id == 10)
        #expect(conveyor.next?.id == 12)
    }

    @Test func movingBetweenPresentationsKeepsSpanAndLocalTime() throws {
        let plan = try plan(count: 3)
        var conveyor = try #require(ConveyorState(plan: plan, spanIndex: 1, sourceSeconds: 6.45))
        let current = conveyor.current
        let requested = conveyor.request(step: 1)
        let target = try #require(requested)
        conveyor.cancel()
        let accepted = conveyor.confirm(target)
        #expect(!accepted)
        #expect(conveyor.current == current)
        let showedNext = conveyor.show(spanIndex: 2, sourceSeconds: 11)
        #expect(showedNext)
        #expect(conveyor.current.spanID == 12)
        #expect(conveyor.current.localTime == 1)
    }
}
