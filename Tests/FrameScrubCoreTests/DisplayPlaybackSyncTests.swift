import Testing
@testable import FrameScrubCore

@Suite struct DisplayPlaybackSyncTests {
    private let interval = 1.0 / 60
    private let frameDuration = 1001.0 / 60000

    @Test func locksToRefreshSlotsAndCatchesUpOnAnOmittedCallback() throws {
        var sync = DisplayPlaybackSync()
        func update(_ slot: Int, jitter: Double = 0) -> DisplayPlaybackSync.Timing? {
            let target = 10 + Double(slot) * interval + jitter
            return sync.update(refresh: PlaybackRefresh(timestamp: target - interval, targetTimestamp: target),
                               frameDuration: frameDuration, mediaTime: 2, frame: 120, audioTime: nil)
        }
        for slot in 0..<7 { #expect(update(slot) == nil) }
        let first = try #require(update(7))
        #expect(abs(first.videoRate - 1.001) < 1e-10)
        #expect(first.audioRate == first.videoRate)
        #expect(first.frame == 120)
        #expect(update(8, jitter: 0.007)?.frame == 121)
        let later = try #require(update(10))
        #expect(later.frame == 123)
        #expect(abs(later.seconds - (2 + 3 * frameDuration)) < 1e-10)
    }

    @Test func retimesIntegerMultiplesAndRejectsAnIncompatibleRate() throws {
        var sync = DisplayPlaybackSync()
        func update(_ slot: Int, duration: Double) -> DisplayPlaybackSync.Timing? {
            let timestamp = Double(slot) * interval
            return sync.update(refresh: PlaybackRefresh(timestamp: timestamp, targetTimestamp: timestamp + interval),
                               frameDuration: duration, mediaTime: 2, frame: 60, audioTime: nil)
        }
        for slot in 0..<8 { #expect(update(slot, duration: 1.0 / 24) == nil) }
        let first = try #require(update(8, duration: 2 * frameDuration))
        #expect(first.refreshesPerFrame == 2)
        #expect(abs(first.videoRate - 1.001) < 1e-10)
        #expect(update(9, duration: 2 * frameDuration)?.frame == first.frame)
        #expect(update(10, duration: 2 * frameDuration)?.frame == first.frame + 1)
    }

    @Test func audioRateCorrectsDriftWhileTheDisplayKeepsItsCadence() throws {
        var sync = DisplayPlaybackSync()
        func update(_ slot: Int, audioTime: Double) -> DisplayPlaybackSync.Timing? {
            let timestamp = Double(slot) * interval
            return sync.update(refresh: PlaybackRefresh(timestamp: timestamp, targetTimestamp: timestamp + interval),
                               frameDuration: frameDuration, mediaTime: audioTime, frame: 120, audioTime: audioTime)
        }
        for slot in 0..<7 { _ = update(slot, audioTime: 2) }
        let first = try #require(update(7, audioTime: 2))
        let late = try #require(update(23, audioTime: 2 + 16 * frameDuration - 0.010))
        #expect(late.frame == 136)
        #expect(abs(late.videoRate - first.videoRate) < 1e-10)
        #expect(late.audioRate > late.videoRate)
        #expect(late.audioRate <= late.videoRate * 1.00125)
        sync.reset()
        #expect(update(24, audioTime: 10) == nil)
    }

    @Test func recognizesQuantizedConstantFrameTimestampsAndRejectsVariableTiming() throws {
        let constant = FrameIndex(pts: [101, 118, 134, 151, 168], keyframePTS: [], timeBase: 0.001)
        let duration = try #require(constant.constantFrameDuration)
        #expect(abs(duration - 0.01675) < 1e-10)
        let variable = FrameIndex(pts: [101, 118, 149, 151, 168], keyframePTS: [], timeBase: 0.001)
        #expect(variable.constantFrameDuration == nil)
        let approximate = FrameIndex.approximate(startPTS: 0, ticksPerFrame: 1001, frameCount: 100, timeBase: 1.0 / 60000)
        #expect(approximate.constantFrameDuration == nil)
    }

    @Test func parsesAndSerializesTheOptInMode() {
        var config = Config()
        #expect(config.videoSync == .audio)
        let accepted = config.set("video-sync", "display-resample")
        #expect(accepted)
        #expect(config.videoSync == .displayResample)
        #expect(config.text(forKey: "video-sync") == "display-resample")
    }
}
