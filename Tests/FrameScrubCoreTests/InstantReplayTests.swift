import Testing
import FrameScrubCore

@Suite struct InstantReplayTests {
    private let camera = VirtualCutSource(kind: .file, locator: "/pair CAM2.mp4", version: "alternate")

    @Test func entryIsExclusiveAndDifferentFrameRateCanRoundStartUp() throws {
        let replay = try #require(InstantReplay(endingAt: 7.625))
        #expect(replay.range == 2.625..<7.625)
        let plan = try #require(replay.plan(source: camera, duration: 7.625, firstPicture: 2.64))
        #expect(plan.spans.map(\.range) == [2.64..<7.625])
        #expect(plan.source == camera)
        #expect(plan.spanIndex(atSourceTime: 7.625) == nil)
        #expect(replay.plan(source: camera, duration: 7.624, firstPicture: 2.64) == nil)
        #expect(replay.plan(source: camera, duration: 10, firstPicture: 2.6) == nil)
        #expect(replay.plan(source: camera, duration: 10, firstPicture: 7.625) == nil)
    }

    @Test func earlyAndMissingHistory() throws {
        let replay = try #require(InstantReplay(endingAt: 1.25))
        #expect(replay.range == 0..<1.25)
        #expect(replay.plan(source: camera, duration: 10, firstPicture: 0)?.duration == 1.25)
        #expect(InstantReplay(endingAt: 0) == nil)
        #expect(InstantReplay(endingAt: -.infinity) == nil)
        #expect(InstantReplay(endingAt: .nan) == nil)
    }
}
