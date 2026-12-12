import CoreGraphics
import Foundation

/// A finite pass over a short region. All media and rendering state belongs to the utility worker.
public enum ActivityMediaAnalysis {
    public struct PeakImage: Sendable {
        public let time: Double
        public let image: CGImage
    }

    public struct Result: Sendable {
        public let samples: [ActivitySample]
        public let pictures: [PeakImage]
    }

    public static func collect(in range: Range<Double>, url: URL, sharedCache: ReadCache,
                               isCancelled: @escaping @Sendable () -> Bool) throws -> Result {
        guard !isCancelled() else { throw CancellationError() }
        let cache = try PreviewByteSource.makeCache(sharing: sharedCache, isCancelled: isCancelled)
        let media = try MediaSource(url: url, readCache: cache, readAhead: false)
        let index = media.approximateIndex()
        let decoder = try VideoDecoder(source: media, index: index, preferHardware: true,
                                       allowVideoToolboxBackend: true, softwareThreads: 1)
        decoder.diagnosticRole = "highlights-activity"
        let renderer = FrameImageRenderer()
        let start = range.lowerBound / media.timeBase + Double(media.startPTS)
        guard let startPTS = Int64(exactly: start.rounded(.down)), !isCancelled() else {
            throw CancellationError()
        }
        try decoder.seekToKeyframe(atOrBeforePTS: startPTS)

        var target = range.lowerBound
        var previous: ActivityFrame?
        var samples: [ActivitySample] = []
        var pictures: [PeakImage] = []
        // A half-second comparison captures short changes inside each requested window.
        // Short clips compare more often so they can still report a measured interval.
        // Unknown spans, including frames too widely spaced to compare, stay unmeasured.
        let sampleInterval = min(0.5, (range.upperBound - range.lowerBound) / 4)
        while let decoded = try decoder.nextFrame(keepingPrerollFrom: nil, isObsolete: isCancelled, onPreroll: { _ in }) {
            let seconds = (Double(decoded.pts) - Double(media.startPTS)) * media.timeBase
            if seconds >= range.upperBound { break }
            guard seconds >= target else { continue }
            guard !isCancelled() else { throw CancellationError() }
            let image = FrameImageRenderer.image(for: decoded, rotationClockwise: media.rotationClockwise, toneMapToSDR: true)
            let frame = ActivityFrame(time: seconds, signature: SceneSignature.of(image))
            if let previous, let sample = ActivitySample.compare(previous, frame, maximumGap: 1.5) {
                samples.append(sample)
                if sample.score >= 0.25, let preview = renderer.thumbnail(for: decoded,
                    rotationClockwise: media.rotationClockwise, width: 160) {
                    pictures.append(PeakImage(time: seconds, image: preview))
                }
            }
            previous = frame
            target = seconds + sampleInterval
        }
        guard !isCancelled() else { throw CancellationError() }
        return Result(samples: samples, pictures: pictures)
    }
}
