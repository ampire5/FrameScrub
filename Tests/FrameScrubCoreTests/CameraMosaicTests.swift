import Foundation
import Testing
@testable import FrameScrubCore

@Suite struct CameraMosaicTests {
    @Test func viewportPreservesAnchorAndShiftsAtEdges() {
        let first = CameraMosaicLayout(center: 0, duration: 100, columns: 3, spacing: 10)
        #expect(first.times == [0, 10, 20])
        #expect(first.focus == 0)
        let middle = CameraMosaicLayout(center: 40.5, duration: 100, columns: 3, spacing: 10)
        #expect(middle.times == [30.5, 40.5, 50.5])
        #expect(middle.focus == 1)
        let last = CameraMosaicLayout(center: 99, duration: 100, columns: 3, spacing: 10)
        #expect(last.times == [79, 89, 99])
        #expect(last.focus == 2)
        let short = CameraMosaicLayout(center: 0.6, duration: 1, columns: 5, spacing: 30)
        #expect(short.times.count == 5 && short.times[short.focus] == 0.6)
        #expect(short.times.allSatisfy { $0 >= 0 && $0 < 1 })
        #expect(zip(short.times, short.times.dropFirst()).allSatisfy { $0 < $1 })
        #expect(CameraMosaicLayout(center: 0, duration: .nan, columns: 3, spacing: 1).times.isEmpty)
        #expect(CameraMosaicLayout(center: 2, duration: 5, columns: .max, spacing: 1).times.count == 12)
    }

    @Test func commonClockSelectsTheCoveringPictureWithoutAccumulatingDrift() {
        let a = FrameIndex(pts: (0..<120).map { Int64(80 + $0 * 4) }, keyframePTS: [80], timeBase: 1 / 120)
        let b = FrameIndex(pts: (0..<100).map { Int64(500 + $0 * 4) }, keyframePTS: [500], timeBase: 1 / 100)
        for sample in 0..<12 {
            let time = 2 + Double(sample) / 6
            #expect(CameraMosaicLayout.picture(at: time, duration: 4, index: a) == 60 + 5 * sample)
            #expect(CameraMosaicLayout.picture(at: time, duration: 4, index: b) == 50 + 25 * sample / 6)
        }
        let vfr = FrameIndex(pts: [200, 201, 202, 220, 230], keyframePTS: [200], timeBase: 0.01)
        #expect(CameraMosaicLayout.picture(at: 0.19, duration: 0.4, index: vfr) == 2)
        #expect(CameraMosaicLayout.picture(at: 0.20, duration: 0.4, index: vfr) == 3)
        #expect(CameraMosaicLayout.picture(at: 0.40, duration: 0.4, index: vfr) == nil)
    }

    @Test func pairedMediaUsesCameraOrderExactPTSAndARealGap() throws {
        let (source, index) = try openIndexed(Fixtures.h264)
        let url = Fixtures.url(Fixtures.h264)
        let cache = try ReadCache(url: url, budgetBytes: 4 << 20)
        let primary = GridPreviewSource(url: url, index: index, rotationClockwise: source.rotationClockwise,
                                        sampleAspect: source.sampleAspect, readCache: cache, policy: .local,
                                        imagePool: nil, frameCache: nil)
        let identity = try #require(MediaFileIdentity.read(url))
        let otherURL = Fixtures.url(Fixtures.vfr)
        let otherCache = try ReadCache(url: otherURL, budgetBytes: 4 << 20)
        let other = try MediaSource(url: otherURL, readCache: otherCache)
        let otherIndex = try MediaSource(url: otherURL).buildIndex()
        let prepared = PreparedOpen(url: otherURL, policy: .local, readCache: otherCache, source: other,
                                    identity: MediaFileIdentity.read(otherURL))
        defer { prepared.discard() }
        let cancellation = GridPreviewCancellation()
        let mosaic = try CameraMosaicMedia(primary: primary, identity: identity, duration: source.durationSeconds,
            current: 1, alternate: prepared, expectedVersion: nil, cancellation: cancellation)
        var poster: CameraMosaicFrame?
        let frames = try mosaic.column(at: 0, animated: true) { poster = $0 }
        #expect(frames.count == 12)
        #expect(poster?.time == 0)
        for frame in frames {
            for (row, frameIndex) in [otherIndex, index].enumerated() {
                let sample = try #require(frame.samples[row])
                let expected = frameIndex.frameNumber(before: frame.time.nextUp.nextUp)
                #expect(sample.pts == frameIndex.pts(forFrame: expected))
            }
        }
        let gap = try mosaic.column(at: other.durationSeconds, animated: false) { _ in }
        #expect(gap.count == 1 && gap.first?.samples[0] == nil && gap.first?.samples[1] != nil)
        #expect(throws: DirectorMedia.Failure.changed) {
            _ = try CameraMosaicMedia(primary: primary, identity: identity, duration: source.durationSeconds,
                current: 1, alternate: prepared, expectedVersion: "changed", cancellation: cancellation)
        }
        // The short row still yields a partial poster instantly. Cancelling
        // there must interrupt the other row before it can finish its loop.
        var partial: CameraMosaicFrame?
        #expect(throws: CancellationError.self) {
            _ = try mosaic.column(at: other.durationSeconds, animated: true) { poster in
                partial = poster
                cancellation.cancel()
            }
        }
        #expect(partial?.samples[0] == nil && partial?.samples[1] != nil)
        #expect(throws: CancellationError.self) {
            _ = try mosaic.column(at: 0, animated: false) { _ in }
        }
    }
}
