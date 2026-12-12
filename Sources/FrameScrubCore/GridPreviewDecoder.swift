import CoreGraphics
import Foundation

/// Inputs resolved by the window's current open, before preview work leaves the main actor.
public struct GridPreviewSource: Sendable {
    public let url: URL
    public var index: FrameIndex
    public let rotationClockwise: Int
    public let sampleAspect: Double
    public let readCache: ReadCache
    public let policy: NetworkPolicy
    let imagePool: PreviewImagePool?
    let frameCache: FrameCache?
    let shouldYield: @Sendable () -> Bool
    public var foregroundIsBusy: Bool { shouldYield() }

    public init(url: URL, index: FrameIndex, rotationClockwise: Int, sampleAspect: Double,
                readCache: ReadCache, policy: NetworkPolicy, imagePool: PreviewImagePool?, frameCache: FrameCache?,
                shouldYield: @escaping @Sendable () -> Bool = { false }) {
        self.url = url
        self.index = index
        self.rotationClockwise = rotationClockwise
        self.sampleAspect = sampleAspect.isFinite && sampleAspect > 0 ? sampleAspect : 1
        self.readCache = readCache
        self.policy = policy
        self.imagePool = imagePool.flatMap { $0.matches(url: url, rotationClockwise: rotationClockwise) ? $0 : nil }
        self.frameCache = frameCache
        self.shouldYield = shouldYield
    }

    public func readyPoster(for cell: LivingGridLayout.Cell, maximumBytes: Int) -> GridPreviewSample? {
        guard let imagePool, maximumBytes > 0, index.frameCount > 0, index.timeBase.isFinite,
              index.timeBase > 0, cell.target.isFinite else { return nil }
        let target = index.frameNumber(forSeconds: cell.target)
        let pts = index.pts(forFrame: target)
        let time = index.seconds(forPTS: pts)
        if cell.range.contains(time), let image = imagePool.image(pts: pts, widthPixels: 1),
           image.bytesPerRow * image.height <= maximumBytes {
            return GridPreviewSample(image: image, pts: pts, seconds: time)
        }
        guard index.isExact else { return nil }
        let earlier = index.frameNumber(before: cell.range.lowerBound)
        let first = index.seconds(forFrame: earlier) < cell.range.lowerBound ? earlier + 1 : earlier
        let last = index.frameNumber(before: cell.range.upperBound)
        guard first <= last, let hit = imagePool.seekPreview(url: url, rotationClockwise: rotationClockwise,
                                                            index: index, frames: first...last),
              hit.image.bytesPerRow * hit.image.height <= maximumBytes else { return nil }
        let hitTime = index.seconds(forFrame: hit.frame)
        guard cell.range.contains(hitTime) else { return nil }
        return GridPreviewSample(image: hit.image, pts: index.pts(forFrame: hit.frame), seconds: hitTime)
    }
}

public struct GridPreviewSample: @unchecked Sendable {
    public let image: CGImage
    public let pts: Int64
    public let seconds: Double
    public var bytes: Int { image.bytesPerRow * image.height }
}

/// One worker owns the demuxer, codec and renderer across a bounded batch of visible cells.
public final class GridPreviewDecoder {
    private let source: GridPreviewSource
    private let cancellation: GridPreviewCancellation
    private let foregroundInterruption = CancellationFlag()
    private var decoder: VideoDecoder?
    private var throttle: PreviewReadThrottle
    private lazy var renderer = FrameImageRenderer()

    public init(source: GridPreviewSource, cancellation: GridPreviewCancellation) {
        self.source = source
        self.cancellation = cancellation
        throttle = PreviewReadThrottle(interval: source.policy.previewSettle)
    }

    public var shouldDefer: Bool { !cancellation.isCancelled && foregroundInterruption.isCancelled }

    private var obsolete: Bool { cancellation.isCancelled || foregroundWasInterrupted() }

    private func foregroundWasInterrupted() -> Bool {
        if source.shouldYield() { foregroundInterruption.cancel() }
        return foregroundInterruption.isCancelled
    }

    public func samples(for cell: LivingGridLayout.Cell, width: Int, duration: Double,
                        frequency: Double, maximumBytes: Int,
                        onPoster: (GridPreviewSample) -> Void = { _ in }) throws -> [GridPreviewSample] {
        guard !cancellation.isCancelled else { throw CancellationError() }
        let index = source.index
        guard index.frameCount > 0, index.timeBase.isFinite, index.timeBase > 0,
              cell.target.isFinite, cell.range.contains(cell.target),
              duration.isFinite, duration >= 0, width > 0, frequency.isFinite, frequency > 0,
              maximumBytes > 0 else { return [] }
        let targetNumber = index.frameNumber(forSeconds: cell.target)
        let targetPTS = index.pts(forFrame: targetNumber)
        if duration == 0, let ready = source.frameCache?.frame(targetNumber), ready.pts == targetPTS,
           cell.range.contains(index.seconds(forPTS: targetPTS)),
           let image = thumbnail(for: ready, width: width), image.bytesPerRow * image.height <= maximumBytes {
            source.imagePool?.set(image, pts: ready.pts, widthPixels: width)
            return [GridPreviewSample(image: image, pts: ready.pts, seconds: index.seconds(forPTS: ready.pts))]
        }
        let settle = source.readCache.previewInterval(fallback: source.policy.previewSettle, foregroundBusy: source.shouldYield)
        guard !obsolete, cancellation.wait(for: throttle.delay(at: ProcessInfo.processInfo.systemUptime, interval: settle)),
              !obsolete else { throw CancellationError() }
        throttle.started(at: ProcessInfo.processInfo.systemUptime)
        let decoder = try openDecoder()
        let start = max(cell.range.lowerBound, min(cell.target, cell.range.upperBound - duration))
        let end = duration > 0 ? min(cell.range.upperBound, start + duration) : cell.range.upperBound
        let target = index.frameNumber(forSeconds: start)
        var sampleNumber = target
        if index.isExact, index.seconds(forFrame: sampleNumber) < start, sampleNumber + 1 < index.frameCount {
            sampleNumber += 1
        }
        if index.isExact {
            try decoder.seek(toFrame: sampleNumber)
            decoder.skipNonReference(before: sampleNumber)
        } else {
            let estimatedPTS = index.zeroPTS + Int64((start / index.timeBase).rounded(.down))
            try decoder.seekToKeyframe(atOrBeforePTS: estimatedPTS)
        }
        defer { decoder.skipNonReference(before: nil) }
        var results: [GridPreviewSample] = []
        var bytes = 0
        var next = start
        // The review's longest detailed loop is 2 s at 12 Hz. Extra inputs cannot expand the buffer.
        let maximumSamples = duration > 0 ? Int(min(31, (duration * frequency).rounded(.up))) + 1 : 1
        while results.count < maximumSamples {
            let accepted = try autoreleasepool { () -> Bool in
                guard let frame = try decoder.nextFrame(keepingPrerollFrom: nil, isObsolete: { self.obsolete }, onPreroll: { _ in }) else {
                    return false
                }
                guard !obsolete else { throw CancellationError() }
                let time = index.seconds(forPTS: frame.pts)
                guard time < end else { return false }
                guard time >= next, cell.range.contains(time), results.last.map({ frame.pts > $0.pts }) ?? true else { return true }
                guard let image = thumbnail(for: frame, width: width) else { return true }
                let sample = GridPreviewSample(image: image, pts: frame.pts, seconds: time)
                guard bytes <= maximumBytes - sample.bytes else { return false }
                bytes += sample.bytes
                if results.isEmpty {
                    source.imagePool?.set(image, pts: frame.pts, widthPixels: width)
                    if duration > 0 { onPoster(sample) }
                }
                results.append(sample)
                next = time + 1 / max(1, frequency) - max(index.timeBase / 2, time.ulp)
                return true
            }
            if !accepted { break }
        }
        if obsolete { throw CancellationError() }
        if let code = decoder.source.byteReadError { throw FFmpegError(code, "read preview") }
        return results
    }

    private func openDecoder() throws -> VideoDecoder {
        if let decoder { return decoder }
        let cache = try PreviewByteSource.makeCache(sharing: source.readCache) {
            [cancellation, foregroundInterruption, shouldYield = source.shouldYield] in
            if shouldYield() { foregroundInterruption.cancel() }
            return cancellation.isCancelled || foregroundInterruption.isCancelled
        }
        let media = try MediaSource(url: source.url, readCache: cache, readAhead: false)
        let cursor = try VideoDecoder(source: media, index: source.index, preferHardware: true,
                                      allowVideoToolboxBackend: true, softwareThreads: 1)
        cursor.diagnosticRole = "highlights-grid"
        decoder = cursor
        return cursor
    }

    private func thumbnail(for frame: DecodedFrame, width: Int) -> CGImage? {
        renderer.thumbnail(for: frame, rotationClockwise: source.rotationClockwise, width: width)
    }
}
