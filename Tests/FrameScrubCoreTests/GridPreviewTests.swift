import CoreGraphics
import Foundation
import Testing
@testable import FrameScrubCore

@Suite struct GridPreviewTests {
    @Test func latePageAndGeometryResponsesCannotReplaceCurrentContent() {
        var generation = GridPreviewGeneration()
        let oldPage = generation.begin()
        let oldGeometry = generation.begin()
        let current = generation.begin()
        #expect(generation.accepts(current))
        #expect(!generation.accepts(oldGeometry))
        #expect(!generation.accepts(oldPage))
        #expect(oldPage.cancellation.isCancelled)
        #expect(oldGeometry.cancellation.isCancelled)
        generation.cancel()
        #expect(!generation.accepts(current))
        #expect(current.cancellation.isCancelled)
    }

    @Test func cancellationWakesAWaitingColdReadWithoutWaitingForDeadline() async {
        let token = GridPreviewCancellation()
        let waiting = Task.detached { token.wait(for: 30) }
        token.cancel()
        #expect(await waiting.value == false)
    }

    @Test func cancelledCursorStopsReadingWithoutClosingPlaybackCache() throws {
        let token = GridPreviewCancellation()
        let bytes = CancellingBytes(token: token)
        let shared = try ReadCache(url: URL(fileURLWithPath: "/preview-test.mp4"), budgetBytes: 0, source: bytes)
        let preview = PreviewByteSource(readCache: shared) { token.isCancelled }
        var buffer = Data(count: 4)
        try buffer.withUnsafeMutableBytes {
            let address = try #require($0.baseAddress)
            #expect(throws: POSIXError(.ECANCELED)) { try preview.read(at: 0, count: 4, into: address) }
            #expect(throws: POSIXError(.ECANCELED)) { try preview.read(at: 4, count: 4, into: address) }
            #expect(bytes.reads.value == 1)
            var cursor = ReadCursor()
            #expect(try shared.read(at: 4, count: 4, into: address, cached: true, cursor: &cursor) == 4)
        }
    }

    @Test func retinaFilmstripImagesServeStaticPreviewsWithoutReadingOrChangingPTS() throws {
        let url = URL(fileURLWithPath: "/preview-test.mp4")
        let token = GridPreviewCancellation()
        let bytes = CancellingBytes(token: token)
        let cache = try ReadCache(url: url, budgetBytes: 0, source: bytes)
        let index = FrameIndex(pts: [100, 110, 150, 200], keyframePTS: [100], timeBase: 0.01)
        let pool = PreviewImagePool(url: url, rotationClockwise: 90)
        let context = try #require(CGContext(data: nil, width: 180, height: 320, bitsPerComponent: 8, bytesPerRow: 720,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try #require(context.makeImage())
        func source(rotation: Int = 90, mediaURL: URL) -> GridPreviewSource {
            GridPreviewSource(url: mediaURL, index: index, rotationClockwise: rotation, sampleAspect: 1,
                              readCache: cache, policy: .local, imagePool: pool, frameCache: nil)
        }
        let primary = source(mediaURL: url)
        let decoder = GridPreviewDecoder(source: primary, cancellation: token)
        let cell = LivingGridLayout.Cell(range: 0.1..<1, target: 0.5, spanID: nil, canZoom: true)
        let budget = 160 << 10
        pool.set(image, pts: 120, widthPixels: 320) // Off-index PTS.
        pool.set(image, pts: 200, widthPixels: 320) // End of the half-open cell.
        #expect(primary.readyPoster(for: cell, maximumBytes: .max) == nil)
        pool.set(image, pts: 110, widthPixels: 320)
        #expect(primary.readyPoster(for: cell, maximumBytes: .max, requiresExactTarget: true) == nil)
        #expect(primary.readyPoster(for: cell, maximumBytes: .max, minimumSide: 448) == nil)
        let nearby = try decoder.samples(for: cell, width: 160, duration: 0, frequency: 6,
                                         maximumBytes: budget, requiresExactTarget: false)
        #expect(nearby.first?.pts == 110 && nearby.first?.seconds == 0.1)

        pool.set(image, pts: 150, widthPixels: 320)
        #expect(source(rotation: 0, mediaURL: url).readyPoster(for: cell, maximumBytes: .max) == nil)
        #expect(source(mediaURL: url.appendingPathExtension("new")).readyPoster(for: cell, maximumBytes: .max) == nil)
        #expect(primary.readyPoster(for: cell, maximumBytes: budget) == nil)
        #expect(primary.readyPoster(for: cell, maximumBytes: .max, minimumSide: 448) == nil)
        #expect(primary.readyPoster(for: cell, maximumBytes: .max, minimumSide: 320)?.pts == 150)
        let exact = try decoder.samples(for: cell, width: 160, duration: 0, frequency: 6, maximumBytes: budget)
        let hit = try #require(exact.first)
        #expect(hit.pts == 150 && hit.seconds == 0.5)
        #expect(hit.image.width == 90 && hit.image.height == 160 && hit.bytes <= budget)

        var cursor = GridPreviewDecoder.MosaicCursor(owner: decoder, duration: 2, width: 176,
                                                     single: true, remainingBytes: budget)
        let covering = try #require(try cursor.sample(at: 0.49))
        #expect(covering.pts == 110 && covering.bytes <= budget)
        #expect(pool.image(pts: 110, widthPixels: 320) === image)
        #expect(bytes.reads.value == 0)
    }

    @Test func densePostersStayExactAcrossForwardReverseAndKeyframeBoundaries() throws {
        let url = Fixtures.url(Fixtures.h264)
        let (media, index) = try openIndexed(Fixtures.h264)
        let cache = try ReadCache(url: url, budgetBytes: 4 << 20)
        cache.probe = StreamProbe(media)
        let source = GridPreviewSource(url: url, index: index, rotationClockwise: 0,
                                       sampleAspect: 1, readCache: cache, policy: .local,
                                       imagePool: nil, frameCache: nil)
        let decoder = GridPreviewDecoder(source: source, cancellation: GridPreviewCancellation())
        for frame in [2, 9, 30, 87, 44, 249, 250, 251, 274, 111] {
            let time = index.seconds(forFrame: frame)
            let cell = LivingGridLayout.Cell(range: time..<index.seconds(forFrame: frame + 1),
                                             target: time, spanID: nil, canZoom: false)
            let images = try decoder.samples(for: cell, width: 320, duration: 0, frequency: 8, maximumBytes: 1 << 20)
            #expect(images.map(\.pts) == [index.pts(forFrame: frame)])
        }
    }

    @Test func sequentialPreviewKeepsExactInRangePresentationTimes() throws {
        let url = Fixtures.url(Fixtures.vfr)
        let (media, index) = try openIndexed(Fixtures.vfr)
        let cache = try ReadCache(url: url, budgetBytes: 4 << 20)
        cache.probe = StreamProbe(media)
        let source = GridPreviewSource(url: url, index: index, rotationClockwise: media.rotationClockwise,
                                       sampleAspect: media.sampleAspect, readCache: cache, policy: .local,
                                       imagePool: nil, frameCache: nil)
        let layout = try #require(LivingGridLayout(duration: media.durationSeconds, focus: 1))
        let cell = try #require(layout.cells(capacity: 3, index: index).first)
        let decoder = GridPreviewDecoder(source: source, cancellation: GridPreviewCancellation())
        let series = try decoder.samples(for: cell, width: 120, duration: 1.2, frequency: 6, maximumBytes: 1 << 20)
        #expect(series.count > 1)
        #expect(series.allSatisfy {
            index.pts(forFrame: index.frameNumber(forPTS: $0.pts)) == $0.pts && cell.range.contains($0.seconds)
        })
        #expect(zip(series, series.dropFirst()).allSatisfy { $0.pts < $1.pts })
    }

    @Test func anInterruptedPreviewCanBeRetriedAfterForegroundReadinessReturns() throws {
        let url = Fixtures.url(Fixtures.vfr)
        let (media, index) = try openIndexed(Fixtures.vfr)
        let cache = try ReadCache(url: url, budgetBytes: 4 << 20)
        let foregroundBusy = Locked(true)
        let source = GridPreviewSource(url: url, index: index, rotationClockwise: media.rotationClockwise,
                                       sampleAspect: media.sampleAspect, readCache: cache, policy: .local,
                                       imagePool: nil, frameCache: nil, shouldYield: { foregroundBusy.value })
        let cell = LivingGridLayout.Cell(range: 0..<media.durationSeconds, target: 0, spanID: nil, canZoom: true)
        let interrupted = GridPreviewDecoder(source: source, cancellation: GridPreviewCancellation())
        #expect(throws: CancellationError.self) {
            try interrupted.samples(for: cell, width: 120, duration: 1.2, frequency: 6, maximumBytes: 1 << 20)
        }
        foregroundBusy.mutate { $0 = false }
        #expect(interrupted.shouldDefer)
        let replacement = GridPreviewDecoder(source: source, cancellation: GridPreviewCancellation())
        #expect(try replacement.samples(for: cell, width: 120, duration: 1.2, frequency: 6, maximumBytes: 1 << 20).count > 1)
    }
}

private final class CancellingBytes: ByteSource {
    let token: GridPreviewCancellation
    let size: Int64 = 8
    let reads = Locked(0)

    init(token: GridPreviewCancellation) { self.token = token }

    func read(at offset: Int64, count: Int, into buffer: UnsafeMutableRawPointer) throws -> Int {
        reads.mutate { $0 += 1 }
        token.cancel()
        buffer.initializeMemory(as: UInt8.self, repeating: 0, count: count)
        return count
    }
}
