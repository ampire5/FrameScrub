import Testing
@testable import FrameScrubCore

struct SequentialScrubTests {
    private let ready: (Int) -> Bool = { _ in true }

    @Test func aCacheGapUsesTheRemainingDistanceWithoutWaitingForPresentation() {
        var scrub = SequentialScrub()
        scrub.offer(9, limit: 3)
        #expect(scrub.beginStep(nextFrameReady: { _ in true }, uncappedDistance: 9) == .present(1))
        scrub.finishStep()
        #expect(scrub.beginStep(nextFrameReady: { _ in false }) == .jump(2))
        scrub.offer(-9, limit: 3)
        #expect(scrub.beginStep(nextFrameReady: { _ in false }, uncappedDistance: -9) == .jump(-9))
    }

    @Test func aLargeStepAdvancesOneFramePerPresentation() {
        var scrub = SequentialScrub()
        scrub.offer(9, limit: 3)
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
        scrub.offer(3, limit: 3)
        #expect(scrub.beginStep(nextFrameReady: ready) == .present(1))
        scrub.offer(-1, limit: 3)
        #expect(scrub.beginStep(nextFrameReady: ready) == nil)
        scrub.finishStep()
        #expect(scrub.beginStep(nextFrameReady: ready) == .present(-1))
        scrub.finishStep()
        #expect(scrub.beginStep(nextFrameReady: ready) == nil)
    }

    @Test func repeatedInputWhileWaitingCannotGrowTheBacklog() {
        var scrub = SequentialScrub()
        scrub.offer(1, limit: 2)
        #expect(scrub.beginStep(nextFrameReady: ready) == .present(1))
        scrub.offer(Int.max, limit: 2)
        scrub.offer(Int.max, limit: 2)
        #expect(scrub.beginStep(nextFrameReady: ready) == nil)
        scrub.finishStep()
        #expect(scrub.beginStep(nextFrameReady: ready) == .present(1))
        scrub.finishStep()
        #expect(scrub.beginStep(nextFrameReady: ready) == .present(1))
        scrub.finishStep()
        #expect(scrub.beginStep(nextFrameReady: ready) == nil)
    }
}
