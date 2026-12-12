import Foundation

/// A pair of pictures that cover the same instant, in CameraGroup order. A missing
/// picture denotes an uncovered time, never a repeated last frame from a shorter recording.
public struct CameraMosaicFrame: Sendable {
    public let time: Double
    public let samples: [GridPreviewSample?]
    public let pixelAspects: [Double]
}

/// Worker-owned, one decoder per angle for the entire viewport. The worker discards the
/// prepared alternate after the batch. It never adopts a second player's clocks or audio.
public final class CameraMosaicMedia {
    public let version: String
    private let decoders: [GridPreviewDecoder]
    private let aspects: [Double]
    private let durations: [Double]
    private let current: Int
    private let cancellation: GridPreviewCancellation

    public init(primary: GridPreviewSource, identity: MediaFileIdentity, duration: Double,
                current: Int, alternate: PreparedOpen, expectedVersion: String?,
                cancellation: GridPreviewCancellation) throws {
        guard !cancellation.isCancelled else { throw CancellationError() }
        guard current == 0 || current == 1, primary.index.isExact, identity.isCurrent,
              identity.path == primary.url.standardizedFileURL.path, let other = alternate.identity,
              (other.device, other.inode) != (identity.device, identity.inode),
              let cache = alternate.readCache else { throw DirectorMedia.Failure.changed }
        cache.cancelReadAhead()
        cache.budgetBytes = min(cache.budgetBytes, 4 * ReadCache.blockSize) // Same bound as DirectorMedia.
        let (version, verified) = try DirectorMedia.verifiedSource(alternate, identity: other, cache: cache,
            expectedVersion: expectedVersion, obsolete: { cancellation.isCancelled || primary.foregroundIsBusy })
        guard other.isCurrent else { throw DirectorMedia.Failure.changed }
        let secondary = GridPreviewSource(url: verified.url, index: verified.index, rotationClockwise: verified.rotation,
            sampleAspect: alternate.source.sampleAspect, readCache: cache, policy: alternate.policy,
            imagePool: nil, frameCache: nil, shouldYield: primary.shouldYield)
        let sources = current == 0 ? [primary, secondary] : [secondary, primary]
        let otherDuration = alternate.source.durationSeconds
        durations = current == 0 ? [duration, otherDuration] : [otherDuration, duration]
        aspects = sources.map { $0.rotationClockwise % 180 == 0 ? $0.sampleAspect : 1 / $0.sampleAspect }
        decoders = sources.map { GridPreviewDecoder(source: $0, cancellation: cancellation) }
        self.current = current
        self.version = version
        self.cancellation = cancellation
    }

    public func column(at start: Double, animated: Bool,
                       onPoster: (CameraMosaicFrame) -> Void) throws -> [CameraMosaicFrame] {
        guard !cancellation.isCancelled else { throw CancellationError() }
        // Reuse the measured living-grid 2 s / 6 Hz sequence and its 3 MiB detail ceiling per row.
        // Keep uncovered secondary cells empty even when motion reaches that camera's end.
        let times = (0..<(animated ? 12 : 1)).map { start + Double($0) / 6 }
            .prefix { $0 < durations[current] }
        let requests = Array(times)
        guard !requests.isEmpty else { throw DirectorMedia.Failure.noCoverage }
        let width = animated ? 208 : 176
        let limit = animated ? 3 << 20 : 160 << 10
        var cursors = decoders.indices.map { row in
            GridPreviewDecoder.MosaicCursor(owner: decoders[row], duration: durations[row],
                                            width: width, single: requests.count == 1, remainingBytes: limit)
        }
        var frames: [CameraMosaicFrame] = []
        for time in requests {
            let samples = try cursors.indices.map { row in
                try autoreleasepool { try cursors[row].sample(at: time) }
            }
            let frame = CameraMosaicFrame(time: time, samples: samples, pixelAspects: aspects)
            if frames.isEmpty, requests.count > 1 { onPoster(frame) }
            frames.append(frame)
        }
        return frames
    }
}
