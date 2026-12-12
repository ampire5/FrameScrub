import CoreImage
import Foundation

/// Worker-only verification and picture preparation for a member of an explicitly chosen pair.
public enum DirectorMedia {
    public struct Source: Sendable {
        public let identity: MediaFileIdentity
        let index: FrameIndex
        let cache: ReadCache
        let rotation: Int
        public var url: URL { cache.url }

        public init(identity: MediaFileIdentity, index: FrameIndex, cache: ReadCache, rotation: Int) {
            self.identity = identity
            self.index = index
            self.cache = cache
            self.rotation = rotation
        }
    }

    public struct Destination: Sendable {
        public let cameraIndex: Int
        public let identity: MediaFileIdentity
        public let version: String
        public let prepared: PreparedOpen
        public let index: FrameIndex
        public let frame: DecodedFrame
        public let departureVersion: String?
        public var seconds: Double { index.seconds(forPTS: frame.pts) }
        public var duration: Double { prepared.source.durationSeconds }
    }

    /// Reopen only the entry file. Its index may have come from a full scan,
    /// and the temporary camera may have disappeared during the visit.
    public static func restore(camera: Int, identity: MediaFileIdentity, version: String,
                               index: FrameIndex, picture: DecodedFrame, cancellation: OpenCancellation,
                               open: @Sendable () throws -> PreparedOpen) throws -> Destination {
        guard !cancellation.isCancelled else { throw CancellationError() }
        guard index.isExact, (0..<index.frameCount).contains(picture.number),
              index.pts(forFrame: picture.number) == picture.pts else { throw Failure.pictureUnavailable }
        guard identity.isCurrent else { throw Failure.changed }
        guard !cancellation.isCancelled else { throw CancellationError() }
        let prepared = try open()
        var accepted = false
        defer { if !accepted { prepared.discard() } }
        guard !cancellation.isCancelled else { throw CancellationError() }
        guard prepared.identity == identity, let cache = prepared.readCache,
              prepared.source.timeBase == index.timeBase, prepared.source.startPTS == index.zeroPTS,
              try VirtualCutMediaVersion.read(from: cache) == version else { throw Failure.changed }
        guard !cancellation.isCancelled else { throw CancellationError() }
        guard identity.isCurrent else { throw Failure.changed }
        accepted = true
        return Destination(cameraIndex: camera, identity: identity, version: version, prepared: prepared,
                           index: index, frame: picture, departureVersion: nil)
    }

    public enum Failure: LocalizedError {
        case changed, noCoverage, exactIndexUnavailable, pictureUnavailable

        public var errorDescription: String? {
            switch self {
            case .changed: "The camera file changed or is no longer available."
            case .noCoverage: "The other camera does not cover this part of the recording."
            case .exactIndexUnavailable: "The camera needs an exact index available from its container."
            case .pictureUnavailable: "The matching camera frame could not be prepared."
            }
        }
    }

    public static func prepare(camera: Int, url: URL, seconds: Double, bounds: Range<Double>?,
                               requiredCoverageEnd: Double?, expectedVersion: String?, current: Source, automatic: Bool,
                               cancellation: OpenCancellation, shouldYield: @escaping @Sendable () -> Bool,
                               recordDeparture: Bool = false,
                               open: @Sendable () throws -> PreparedOpen) throws -> Destination? {
        let obsolete: @Sendable () -> Bool = { cancellation.isCancelled || (automatic && shouldYield()) }
        guard !obsolete() else { throw CancellationError() }
        guard let identity = MediaFileIdentity.read(url),
              (identity.device, identity.inode) != (current.identity.device, current.identity.inode) else {
            throw Failure.changed
        }
        guard !obsolete() else { throw CancellationError() }
        guard current.identity.isCurrent else { throw Failure.changed }
        guard !obsolete() else { throw CancellationError() }
        let prepared = try open()
        var keepPrepared = false
        defer { if !keepPrepared { prepared.discard() } }
        guard prepared.identity == identity, let cache = prepared.readCache else { throw Failure.changed }
        guard !obsolete() else { throw CancellationError() }
        let playbackBudget = cache.budgetBytes
        // The extra decoder only uses a short sample. Allow one small set of blocks while it reads,
        // then hand the normal cache policy back to the player when it adopts the ready angle.
        cache.cancelReadAhead()
        cache.budgetBytes = min(playbackBudget, 4 * ReadCache.blockSize)
        defer { if keepPrepared { cache.budgetBytes = playbackBudget } }

        let duration = prepared.source.durationSeconds
        guard seconds >= 0, seconds < duration, bounds.map({ $0.upperBound <= duration }) ?? true,
              requiredCoverageEnd.map({ $0 <= duration }) ?? true else {
            throw Failure.noCoverage
        }
        let (version, alternate) = try verifiedSource(prepared, identity: identity, cache: cache,
                                                      expectedVersion: expectedVersion, obsolete: obsolete)
        let sampleEnd = automatic ? min(bounds?.upperBound ?? duration, seconds + 0.8) : nil
        if automatic, sampleEnd.map({ $0 - seconds < 0.6 }) ?? true { return nil }
        let result = try inspect(alternate, at: seconds, bounds: bounds, sampleEnd: sampleEnd, obsolete: obsolete)
        if automatic {
            let existing = try inspect(current, at: seconds, bounds: bounds, sampleEnd: sampleEnd, obsolete: obsolete)
            guard CameraDecisionPolicy.prefers(result.quality, over: existing.quality) else { return nil }
        }
        guard !obsolete() else { throw CancellationError() }
        let departureVersion = recordDeparture ? try VirtualCutMediaVersion.read(from: current.cache) : nil
        guard !obsolete() else { throw CancellationError() }
        guard identity.isCurrent else { throw Failure.changed }
        guard !obsolete() else { throw CancellationError() }
        guard current.identity.isCurrent else { throw Failure.changed }
        guard !obsolete() else { throw CancellationError() }
        keepPrepared = true
        return Destination(cameraIndex: camera, identity: identity, version: version, prepared: prepared,
                           index: alternate.index, frame: result.frame, departureVersion: departureVersion)
    }

    /// The Mosaic preview and the final handoff must agree on media version and the PTS origin.
    static func verifiedSource(_ prepared: PreparedOpen, identity: MediaFileIdentity, cache: ReadCache,
                               expectedVersion: String?, obsolete: @escaping @Sendable () -> Bool) throws -> (String, Source) {
        let version = try VirtualCutMediaVersion.read(from: cache)
        guard expectedVersion.map({ $0 == version }) ?? true else { throw Failure.changed }
        guard !obsolete() else { throw CancellationError() }

        // Keep only one exact angle index. Use header-only extraction and the existing 8 MiB cut-index limit.
        let maxFrames = (8 << 20) / MemoryLayout<Int64>.stride
        let indexCache = try PreviewByteSource.makeCache(sharing: cache, isCancelled: obsolete)
        guard prepared.source.approximateIndex().frameCount <= maxFrames,
              let index = try MediaSource.containerIndex(url: prepared.url, readCache: indexCache, isCancelled: obsolete),
              index.isExact, index.frameCount > 0, index.frameCount <= maxFrames,
              index.timeBase == prepared.source.timeBase, index.zeroPTS == prepared.source.startPTS else {
            throw Failure.exactIndexUnavailable
        }
        guard !obsolete() else { throw CancellationError() }
        let alternate = Source(identity: identity, index: index, cache: cache, rotation: prepared.source.rotationClockwise)
        return (version, alternate)
    }

    private struct Sample {
        let signature: SceneSignature
        let detail: Double
        let clipped: Double

        init?(frame: DecodedFrame, rotation: Int, renderer: FrameImageRenderer) {
            guard let image = renderer.thumbnail(for: frame, rotationClockwise: rotation, width: 160) else { return nil }
            let reduced = CIImage(cgImage: image)
            signature = SceneSignature.of(reduced)
            let sharpness = max(0, SharpnessMeter.score(reduced) ?? 0)
            detail = sharpness / (sharpness + 255)
            let luma = Self.luma(signature)
            let clippedPixels = luma.reduce(0) { count, pixel in count + (pixel <= 8 || pixel >= 247 ? 1 : 0) }
            clipped = Double(clippedPixels) / Double(luma.count)
        }

        func quality(after earlier: Sample) -> CameraDecisionPolicy.Quality {
            let change = signature.changedShare(earlier.signature, noise: 16)
            let delta = zip(Self.luma(signature), Self.luma(earlier.signature)).map { $0 - $1 }
            var signal = 0
            var isolated = 0
            let width = SceneSignature.width
            for position in width..<delta.count where position % width != 0 {
                let center = delta[position]
                signal += abs(center)
                isolated += abs(center * 2 - delta[position - 1] - delta[position - width])
            }
            let instability = change * min(1, Double(isolated) / Double(max(1, signal * 2)))
            return CameraDecisionPolicy.Quality(detail: (detail + earlier.detail) / 2,
                                                change: change, clipped: max(clipped, earlier.clipped),
                                                instability: instability)
        }

        private static func luma(_ signature: SceneSignature) -> [Int] {
            stride(from: 0, to: signature.rgb.count, by: 3).map { offset in
                (54 * Int(signature.rgb[offset]) + 183 * Int(signature.rgb[offset + 1])
                    + 19 * Int(signature.rgb[offset + 2])) >> 8
            }
        }
    }

    private static func inspect(_ source: Source, at seconds: Double, bounds: Range<Double>?, sampleEnd: Double?,
                                obsolete: @escaping @Sendable () -> Bool) throws -> (frame: DecodedFrame, quality: [CameraDecisionPolicy.Quality]) {
        let index = source.index
        guard let target = landingFrame(at: seconds, bounds: bounds, index: index) else { throw Failure.noCoverage }
        let cache = try PreviewByteSource.makeCache(sharing: source.cache, isCancelled: obsolete)
        let media = try MediaSource(url: source.url, readCache: cache, readAhead: false)
        let decoder = try VideoDecoder(source: media, index: index, preferHardware: true,
                                       allowVideoToolboxBackend: true, softwareThreads: 1)
        decoder.diagnosticRole = "highlights-director"
        try decoder.seek(toFrame: target)
        decoder.skipNonReference(before: target)
        guard let landing = try decoder.nextFrame(keepingPrerollFrom: nil, isObsolete: obsolete, onPreroll: { _ in }),
              landing.pts == index.pts(forFrame: target), landing.number == target,
              landing.byteSize <= 32 << 20 else { throw Failure.pictureUnavailable }
        decoder.skipNonReference(before: nil)
        guard let end = sampleEnd else { return (landing, []) }
        let renderer = FrameImageRenderer()
        var previous = Sample(frame: landing, rotation: source.rotation, renderer: renderer)
        var quality: [CameraDecisionPolicy.Quality] = []
        var next = seconds + (end - seconds) / 3
        // Two independent comparisons within the short upcoming excerpt. Only the landing frame survives the pass.
        while quality.count < 2, !obsolete() {
            let more = try autoreleasepool { () -> Bool in
                guard let frame = try decoder.nextFrame(keepingPrerollFrom: nil, isObsolete: obsolete, onPreroll: { _ in }) else {
                    return false
                }
                let time = index.seconds(forPTS: frame.pts)
                guard time < end else { return false }
                guard time >= next, let measured = Sample(frame: frame, rotation: source.rotation, renderer: renderer),
                      let earlier = previous else { return true }
                quality.append(measured.quality(after: earlier))
                previous = measured
                next += (end - seconds) / 3
                return true
            }
            if !more { break }
        }
        return (landing, quality)
    }

    static func landingFrame(at seconds: Double, bounds: Range<Double>?, index: FrameIndex) -> Int? {
        guard seconds.isFinite, seconds >= 0, index.isExact, index.frameCount > 0 else { return nil }
        let floor = index.frameNumber(before: seconds.nextUp)
        let candidates = [floor, floor + 1].filter { frame in
            frame < index.frameCount && (bounds?.contains(index.seconds(forFrame: frame)) ?? true)
        }
        return candidates.min { abs(index.seconds(forFrame: $0) - seconds) < abs(index.seconds(forFrame: $1) - seconds) }
    }
}
