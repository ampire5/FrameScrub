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
