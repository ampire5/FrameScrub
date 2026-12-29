import Testing
@testable import FrameScrubCore

struct SequentialScrubTests {
    private let ready: (Int) -> Bool = { _ in true }

    @Test func overflowingPresentationCapacityReturnsAllPendingTravel() {
        var scrub = SequentialScrub()
        #expect(scrub.offer(1, limit: 3) == nil)
        #expect(scrub.beginStep(nextFrameReady: ready) == .present(1))
        #expect(scrub.offer(2, limit: 3) == nil)
        #expect(scrub.offer(2, limit: 3) == 4)
        #expect(scrub.beginStep(nextFrameReady: ready) == nil)
        #expect(scrub.offer(-1, limit: 3) == nil)
        #expect(scrub.beginStep(nextFrameReady: ready) == .present(-1))
    }

    @Test func aCacheGapUsesTheRemainingDistanceWithoutWaitingForPresentation() {
        var scrub = SequentialScrub()
        #expect(scrub.offer(3, limit: 3) == nil)
        #expect(scrub.beginStep(nextFrameReady: ready) == .present(1))
        scrub.finishStep()
        #expect(scrub.beginStep(nextFrameReady: { _ in false }) == .jump(2))
        #expect(scrub.offer(-2, limit: 3) == nil)
        #expect(scrub.beginStep(nextFrameReady: { _ in false }) == .jump(-2))
    }

    @Test func aLargeStepAdvancesOneFramePerPresentation() {
        var scrub = SequentialScrub()
        #expect(scrub.offer(3, limit: 3) == nil)
        #expect(scrub.beginStep(nextFrameReady: ready) == .present(1))
        #expect(scrub.beginStep(nextFrameReady: ready) == nil)
        scrub.finishStep()
        #expect(scrub.beginStep(nextFrameReady: ready) == .present(1))
        scrub.finishStep()
        #expect(scrub.beginStep(nextFrameReady: ready) == .present(1))
        scrub.finishStep()
        #expect(scrub.beginStep(nextFrameReady: ready) == nil)
    }

    @Test func reversalDropsUnshownForwardTravel() {
        var scrub = SequentialScrub()
        #expect(scrub.offer(3, limit: 3) == nil)
        #expect(scrub.beginStep(nextFrameReady: ready) == .present(1))
        #expect(scrub.offer(-1, limit: 3) == nil)
        #expect(scrub.beginStep(nextFrameReady: ready) == nil)
        scrub.finishStep()
        #expect(scrub.beginStep(nextFrameReady: ready) == .present(-1))
        scrub.finishStep()
        #expect(scrub.beginStep(nextFrameReady: ready) == nil)
    }

    @Test func failedPresentationConsumesOnlyUnappliedTravelOnce() {
        var scrub = SequentialScrub()
        #expect(scrub.offer(3, limit: 3) == nil)
        #expect(scrub.beginStep(nextFrameReady: ready) == .present(1))
        #expect(scrub.finishFailedStep() == 2)
        #expect(scrub.finishFailedStep() == 0)
        #expect(scrub.beginStep(nextFrameReady: ready) == nil)
    }

    @Test func failedPresentationUsesTheReversedTravel() {
        var scrub = SequentialScrub()
        #expect(scrub.offer(3, limit: 3) == nil)
        #expect(scrub.beginStep(nextFrameReady: ready) == .present(1))
        #expect(scrub.offer(-1, limit: 3) == nil)
        #expect(scrub.finishFailedStep() == -1)
    }

    @Test func veryLargeInputJumpsWithoutOverflowing() {
        var scrub = SequentialScrub()
        #expect(scrub.offer(1, limit: 2) == nil)
        #expect(scrub.offer(Int.max, limit: 2) == Int.max)
        #expect(scrub.offer(-1, limit: 2) == nil)
        #expect(scrub.offer(Int.min, limit: 2) == Int.min)
    }
}
