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
    private(set) var shouldYield: @Sendable () -> Bool
    public var foregroundIsBusy: Bool { shouldYield() }

    /// A cancelled byte read or index probe can surface as a codec error after
    /// playback becomes idle again. Remember the interruption for the whole batch.
    package func trackingInterruptions(_ flag: CancellationFlag) -> Self {
        var copy = self
        copy.shouldYield = { [shouldYield] in
            if shouldYield() { flag.cancel() }
            return flag.isCancelled
        }
        return copy
    }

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

    public func readyPoster(for cell: LivingGridLayout.Cell, maximumBytes: Int,
                            requiresExactTarget: Bool = false, minimumSide: Int = 1) -> GridPreviewSample? {
        guard let imagePool, maximumBytes > 0, index.frameCount > 0, index.timeBase.isFinite,
              index.timeBase > 0, cell.target.isFinite else { return nil }
        let target = index.frameNumber(forSeconds: cell.target)
        let pts = index.pts(forFrame: target)
        let time = index.seconds(forPTS: pts)
        if cell.range.contains(time), !requiresExactTarget || time == cell.target,
           let image = imagePool.image(pts: pts, widthPixels: 1, use: .review),
           max(image.width, image.height) >= minimumSide, image.bytesPerRow * image.height <= maximumBytes {
            return GridPreviewSample(image: image, pts: pts, seconds: time)
        }
        guard !requiresExactTarget, index.isExact else { return nil }
        let earlier = index.frameNumber(before: cell.range.lowerBound)
        let first = index.seconds(forFrame: earlier) < cell.range.lowerBound ? earlier + 1 : earlier
        let last = index.frameNumber(before: cell.range.upperBound)
        guard first <= last, let hit = imagePool.seekPreview(url: url, rotationClockwise: rotationClockwise,
                                                            index: index, frames: first...last),
              max(hit.image.width, hit.image.height) >= minimumSide,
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
    private var lastPosterFrame: Int?
    private var throttle: PreviewReadThrottle
    private lazy var renderer = FrameImageRenderer()

    public init(source: GridPreviewSource, cancellation: GridPreviewCancellation) {
        self.source = source.trackingInterruptions(foregroundInterruption)
        self.cancellation = cancellation
        throttle = PreviewReadThrottle(interval: source.policy.previewSettle)
    }

    public var shouldDefer: Bool { !cancellation.isCancelled && foregroundInterruption.isCancelled }

    private var obsolete: Bool { cancellation.isCancelled || source.foregroundIsBusy }

    public func samples(for cell: LivingGridLayout.Cell, width: Int, duration: Double,
                        frequency: Double, maximumBytes: Int, requiresExactTarget: Bool = true, minimumPosterSide: Int = 1,
                        onPoster: (GridPreviewSample) -> Void = { _ in }) throws -> [GridPreviewSample] {
        guard !obsolete else { throw CancellationError() }
        let index = source.index
        guard index.frameCount > 0, index.timeBase.isFinite, index.timeBase > 0,
              cell.target.isFinite, cell.range.contains(cell.target),
              duration.isFinite, duration >= 0, width > 0, frequency.isFinite, frequency > 0,
              maximumBytes > 0 else { return [] }
        // The main-thread ready path cannot scale a Retina filmstrip/hover image.
        // Recheck on the utility worker, including pictures that arrived while queued.
        if duration == 0,
           let hit = source.readyPoster(for: cell, maximumBytes: .max, requiresExactTarget: requiresExactTarget,
                                        minimumSide: minimumPosterSide),
           let image = Self.fittedPoster(hit.image, width: width, maximumBytes: maximumBytes) {
            return [GridPreviewSample(image: image, pts: hit.pts, seconds: hit.seconds)]
        }
        let targetNumber = index.frameNumber(forSeconds: cell.target)
        let targetPTS = index.pts(forFrame: targetNumber)
        if duration == 0, let ready = source.frameCache?.frame(targetNumber), ready.pts == targetPTS,
           cell.range.contains(index.seconds(forPTS: targetPTS)),
           let image = thumbnail(for: ready, width: width), image.bytesPerRow * image.height <= maximumBytes {
            source.imagePool?.set(image, pts: ready.pts, widthPixels: width, use: .review)
            return [GridPreviewSample(image: image, pts: ready.pts, seconds: index.seconds(forPTS: ready.pts))]
        }
        let start = max(cell.range.lowerBound, min(cell.target, cell.range.upperBound - duration))
        let end = duration > 0 ? min(cell.range.upperBound, start + duration) : cell.range.upperBound
        let target = index.frameNumber(forSeconds: start)
        var sampleNumber = target
        if index.isExact, index.seconds(forFrame: sampleNumber) < start, sampleNumber + 1 < index.frameCount {
            sampleNumber += 1
        }
        // Adjacent stills often share a long GOP. Continue only from a verified
        // earlier output. VideoDecoder retries an overshoot with an ordinary seek.
        var continuingTo: Int?
        if duration == 0, index.isExact, let previous = lastPosterFrame,
           previous < sampleNumber, previous >= index.keyframe(atOrBefore: sampleNumber) {
            continuingTo = sampleNumber
        }
        lastPosterFrame = nil
        let decoder = try continuingTo == nil ? admittedDecoder() : openDecoder()
        if index.isExact {
            if continuingTo == nil { try decoder.seek(toFrame: sampleNumber) }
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
                let continuation = continuingTo
                continuingTo = nil
                guard let frame = try decoder.nextFrame(keepingPrerollFrom: nil, continuingTo: continuation,
                    isObsolete: { self.obsolete }, onPreroll: { _ in }) else {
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
                    source.imagePool?.set(image, pts: frame.pts, widthPixels: width, use: .review)
                    if duration > 0 { onPoster(sample) }
                }
                if duration == 0, index.isExact, frame.number == sampleNumber,
                   frame.pts == index.pts(forFrame: sampleNumber) { lastPosterFrame = sampleNumber }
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

    /// One forward-only cursor per camera and column. Alternating the two cursors
    /// makes the first synchronized pair available before either loop is decoded.
    struct MosaicCursor {
        let owner: GridPreviewDecoder
        let duration: Double
        let width: Int
        let single: Bool
        var remainingBytes: Int
        private(set) var previous: GridPreviewSample? = nil

        mutating func sample(at time: Double) throws -> GridPreviewSample? {
            guard !owner.obsolete else { throw CancellationError() }
            let source = owner.source
            let index = source.index
            guard let target = CameraMosaicLayout.picture(at: time, duration: duration, index: index) else { return nil }
            let pts = index.pts(forFrame: target)
            if let previous, previous.pts == pts { return previous } // Long-held VFR picture.
            if single {
                let image = source.imagePool?.image(pts: pts, widthPixels: width, use: .review) ??
                    source.frameCache?.frame(target).flatMap { frame in
                        frame.pts == pts ? owner.thumbnail(for: frame, width: width) : nil
                    }
                if let image, let poster = GridPreviewDecoder.fittedPoster(image, width: width, maximumBytes: remainingBytes) {
                    source.imagePool?.set(poster, pts: pts, widthPixels: width, use: .review)
                    return GridPreviewSample(image: poster, pts: pts, seconds: index.seconds(forPTS: pts))
                }
            }
            let decoder: VideoDecoder
            let first = previous == nil
            if first {
                decoder = try owner.admittedDecoder()
                try decoder.seek(toFrame: target)
                decoder.skipNonReference(before: target)
            } else {
                decoder = try owner.openDecoder()
            }
            defer { if first { decoder.skipNonReference(before: nil) } }
            let cursor = owner
            while let frame = try decoder.nextFrame(keepingPrerollFrom: nil, isObsolete: { cursor.obsolete },
                                                     onPreroll: { _ in }) {
                guard !cursor.obsolete else { throw CancellationError() }
                if frame.pts < pts { continue }
                guard frame.pts == pts, let image = cursor.thumbnail(for: frame, width: width) else {
                    throw DirectorMedia.Failure.pictureUnavailable
                }
                let picture = GridPreviewSample(image: image, pts: pts, seconds: index.seconds(forPTS: pts))
                guard picture.bytes <= remainingBytes else { throw DirectorMedia.Failure.pictureUnavailable }
                remainingBytes -= picture.bytes
                if first { source.imagePool?.set(image, pts: pts, widthPixels: width, use: .review) }
                previous = picture
                return picture
            }
            if cursor.obsolete { throw CancellationError() }
            throw DirectorMedia.Failure.pictureUnavailable
        }
    }

    /// Keep a larger upright SDR image in the shared pool, but charge only a
    /// poster-sized copy to the visible page. No rotation or crop is applied twice.
    private static func fittedPoster(_ image: CGImage, width: Int, maximumBytes: Int) -> CGImage? {
        let side = max(image.width, image.height)
        guard side > width else { return image.bytesPerRow * image.height <= maximumBytes ? image : nil }
        let scale = Double(width) / Double(side)
        let w = max(1, Int((Double(image.width) * scale).rounded()))
        let h = max(1, Int((Double(image.height) * scale).rounded()))
        guard w * h * 4 <= maximumBytes, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let poster = context.makeImage(), poster.bytesPerRow * poster.height <= maximumBytes else { return nil }
        return poster
    }

    private func admittedDecoder() throws -> VideoDecoder {
        let settle = source.readCache.previewInterval(fallback: source.policy.previewSettle, foregroundBusy: source.shouldYield)
        guard !obsolete, cancellation.wait(for: throttle.delay(at: ProcessInfo.processInfo.systemUptime, interval: settle)),
              !obsolete else { throw CancellationError() }
        throttle.started(at: ProcessInfo.processInfo.systemUptime)
        return try openDecoder()
    }

    private func openDecoder() throws -> VideoDecoder {
        if let decoder { return decoder }
        let cache = try PreviewByteSource.makeCache(sharing: source.readCache) {
            [cancellation, shouldYield = source.shouldYield] in
            cancellation.isCancelled || shouldYield()
        }
        let media = try MediaSource(url: source.url, readCache: cache, readAhead: false, hlsSession: nil, videoWorker: true)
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
