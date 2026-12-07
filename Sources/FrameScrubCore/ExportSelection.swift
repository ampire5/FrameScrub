import Foundation

/// Which frames of an A–B range an export saves.
public enum ExportSelection: Equatable, Sendable {
    case all
    case every(Int)
    case perSecond(Double)

    public init(config: Config) {
        switch config.exportMode {
        case .all: self = .all
        case .every: self = .every(config.exportEvery)
        case .fps: self = .perSecond(config.exportFPS)
        }
    }

    /// Frame numbers to save, ascending. `perSecond(F)` takes, for each instant t(A) + k/F up to t(B),
    /// the first frame that starts at or after it, which stays correct for variable frame rate.
    public func frames(in range: ClosedRange<Int>, index: FrameIndex) -> [Int] {
        switch self {
        case .all:
            return Array(range)
        case let .every(step):
            return Array(stride(from: range.lowerBound, through: range.upperBound, by: max(1, step)))
        case let .perSecond(fps):
            var result: [Int] = []
            forEachSample(fps, in: range, index: index) { result.append($0) }
            return result
        }
    }

    /// The file count before content filters, using the exporter's sampling. Discard the result if cancelled.
    public func fileCount(in range: ClosedRange<Int>, index: FrameIndex, isCancelled: () -> Bool = { false }) -> Int {
        switch self {
        case .all: return range.count
        case let .every(step): return (range.upperBound - range.lowerBound) / max(1, step) + 1
        case let .perSecond(fps):
            var count = 0
            forEachSample(fps, in: range, index: index, isCancelled: isCancelled) { _ in count += 1 }
            return count
        }
    }

    private func forEachSample(_ fps: Double, in range: ClosedRange<Int>, index: FrameIndex,
                               isCancelled: () -> Bool = { false }, visit: (Int) -> Void) {
        guard fps > 0, fps.isFinite else { return }
        let start = index.seconds(forFrame: range.lowerBound)
        let end = index.seconds(forFrame: range.upperBound)
        let epsilon = 1e-9
        var previous: Int?
        var k = 0
        while true {
            if k.isMultiple(of: 256), isCancelled() { return }
            let time = start + Double(k) / fps
            if time > end + epsilon { return }
            var frame = max(index.frameNumber(forSeconds: time), range.lowerBound)
            if index.seconds(forFrame: frame) < time - epsilon { frame += 1 }
            if frame > range.upperBound { return }
            if previous != frame {
                visit(frame)
                previous = frame
            }
            k += 1
        }
    }

    /// The windows of a sharp-frames export (sharp export spec §3.1): one per selected frame, from it up to the
    /// frame before the next selected one; the last ends at the range's end. With `.all` each is a single frame.
    public func windows(in range: ClosedRange<Int>, index: FrameIndex) -> [ClosedRange<Int>] {
        let starts = frames(in: range, index: index)
        return starts.indices.map { i in starts[i]...(i + 1 < starts.count ? starts[i + 1] - 1 : range.upperBound) }
    }
}
