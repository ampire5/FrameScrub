import AppKit
import FrameScrubCore
import Synchronization

/// A per-window utility slot stays bounded even if an old mounted-file read is still unwinding.
@MainActor
final class ActivityAnalysis {
    private final class Token: Sendable {
        private let invalid = Mutex(false)
        var isCancelled: Bool { invalid.withLock { $0 } }
        func cancel() { invalid.withLock { $0 = true } }
    }

    private struct Source: Sendable {
        let url: URL
        let cache: ReadCache
        let shouldYield: @Sendable () -> Bool
    }

    private struct Request: Sendable {
        let source: Source
        let range: Range<Double>
        let token: Token
    }

    private static let windowLength = 6.0
    private static let windowsPerExpansion = 8
    // At most the same number of comparison points as the review engine can retain spans.
    private static let maximumWindows = VirtualCutTimeline.maximumRanges / 12
    // One small preview allocation can be retained per measured event within a bounded budget.
    private let pictureBudget = 4 << 20
    private var pictures: [ActivityMediaAnalysis.PeakImage] = []
    private var pictureBytes = 0
    private var source: Source?
    private var examined: [Range<Double>] = []
    private var pending: [Range<Double>] = []
    private var active: Token?
    private lazy var worker = LatestOnlyWorker<Request>(label: "framescrub.highlights.activity", qos: .utility) { [weak self] request in
        guard !request.token.isCancelled else { return }
        let interruption = Token()
        let shouldCancel: @Sendable () -> Bool = {
            if request.token.isCancelled || request.source.shouldYield() { interruption.cancel() }
            return interruption.isCancelled
        }
        let result = try? ActivityMediaAnalysis.collect(in: request.range, url: request.source.url,
                                                        sharedCache: request.source.cache, isCancelled: shouldCancel)
        let yielded = shouldCancel()
        DispatchQueue.main.async { [weak self] in self?.finished(request, result: result, yielded: yielded) }
    }

    private(set) var map = ActivityMap(duration: 0, samples: [])
    var canWork: (() -> Bool)?
    var onUpdate: ((ActivityMap) -> Void)?
    var onFailure: (() -> Void)?

    func configure(url: URL, cache: ReadCache, duration: Double, shouldYield: @escaping @Sendable () -> Bool) {
        stop()
        source = Source(url: url, cache: cache, shouldYield: shouldYield)
        map = ActivityMap(duration: duration, samples: [])
    }

    func sample(near time: Double) {
        guard examined.count + pending.count < Self.maximumWindows, time.isFinite,
              map.duration > 0 else { return }
        let length = min(Self.windowLength, map.duration)
        let start = min(map.duration - length, max(0, time - length / 2))
        let range = start..<(start + length)
        guard !(examined + pending).contains(where: { $0.contains(min(time, map.duration.nextDown)) }) else { return }
        if active == nil { pending.insert(range, at: 0) }
        else { pending.insert(range, at: 1) }
        resumeIfPossible()
    }

    func expand() {
        let limit = min(Self.windowsPerExpansion, Self.maximumWindows - examined.count - pending.count)
        guard limit > 0 else { return }
        for _ in 0..<limit {
            guard let gap = widestUnexaminedRange(), gap.upperBound - gap.lowerBound >= 0.5 else { break }
            let length = min(Self.windowLength, gap.upperBound - gap.lowerBound)
            let start = gap.lowerBound + (gap.upperBound - gap.lowerBound - length) / 2
            pending.append(start..<min(gap.upperBound, start + length))
        }
        resumeIfPossible()
    }

    private func widestUnexaminedRange() -> Range<Double>? {
        var start = 0.0
        var widest: Range<Double>?
        for range in (examined + pending + [map.duration..<map.duration]).sorted(by: { $0.lowerBound < $1.lowerBound }) {
            let widestLength = widest.map { $0.upperBound - $0.lowerBound } ?? 0
            if range.lowerBound > start,
               range.lowerBound - start > widestLength {
                widest = start..<range.lowerBound
            }
            start = max(start, range.upperBound)
        }
        return widest
    }

    func resumeIfPossible() {
        guard active == nil, let source, let range = pending.first,
              canWork?() != false, !source.shouldYield() else { return }
        let token = Token()
        active = token
        worker.submit(Request(source: source, range: range, token: token))
    }

    func suspend() {
        active?.cancel()
        active = nil
    }

    func stop() {
        suspend()
        source = nil
        examined.removeAll()
        pending.removeAll()
        pictures.removeAll()
        pictureBytes = 0
        map = ActivityMap(duration: 0, samples: [])
    }

    func preview(at time: Double) -> CGImage? { pictures.last { $0.time == time }?.image }

    private func finished(_ request: Request, result: ActivityMediaAnalysis.Result?, yielded: Bool) {
        guard active === request.token, !request.token.isCancelled else { return }
        active = nil
        // The window wakes pending work on foreground readiness. Recheck after a yield in
        // case it arrived while this job was still unwinding and still owned the slot.
        if yielded {
            resumeIfPossible()
            return
        }
        pending.removeFirst()
        guard let result else {
            pending.removeAll()
            onFailure?()
            return
        }
        examined.append(request.range)
        map = ActivityMap(duration: map.duration, samples: map.samples + result.samples)
        let peakTimes = Set(map.peaks.map(\.time))
        pictures.removeAll { picture in
            guard !peakTimes.contains(picture.time) else { return false }
            pictureBytes -= picture.image.bytesPerRow * picture.image.height
            return true
        }
        var storedTimes = Set(pictures.map(\.time))
        for picture in result.pictures where peakTimes.contains(picture.time) && storedTimes.insert(picture.time).inserted {
            let bytes = picture.image.bytesPerRow * picture.image.height
            pictures.append(picture)
            pictureBytes += bytes
        }
        while pictureBytes > pictureBudget, !pictures.isEmpty {
            let removed = pictures.removeFirst()
            pictureBytes -= removed.image.bytesPerRow * removed.image.height
        }
        onUpdate?(map)
        resumeIfPossible()
    }
}
