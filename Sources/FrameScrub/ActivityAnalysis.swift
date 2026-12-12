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
        let identity: MediaFileIdentity?
        let duration: Double
        let shouldYield: @Sendable () -> Bool
    }

    private struct Request: Sendable {
        let source: Source
        let range: Range<Double>
        let previous: [ActivitySample]
        let token: Token
    }

    private enum Job: Sendable {
        case restore(Source, Token)
        case measure(Request)
    }

    private static let windowLength = ActivityMapCache.windowLength
    private static let windowsPerExpansion = 8
    // At most the same number of comparison points as the review engine can retain spans.
    private static let maximumWindows = ActivityMapCache.maximumWindows
    // One small preview allocation can be retained per measured event within a bounded budget.
    private let pictureBudget = 4 << 20
    private var pictures: [ActivityMediaAnalysis.PeakImage] = []
    private var pictureBytes = 0
    private var source: Source?
    private var examined: [Range<Double>] = []
    private var pending: [Range<Double>] = []
    private var active: Token?
    private var restoring: Token?
    private var deferredSample: Double?
    private var deferredExpansion = false
    private var autoStart: Task<Void, Never>?
    private var autoWindow: Range<Double>?
    private(set) var restoredSampleCount = 0

    // A user opt-in lasts only for this analysis session. Schedule one window
    // per idle opportunity and stop at exactly the manual analysis budget.
    var automaticallyExpands = false {
        didSet {
            guard automaticallyExpands != oldValue else { return }
            if !automaticallyExpands { cancelAutoWindow() }
            resumeIfPossible()
        }
    }

    private lazy var worker = LatestOnlyWorker<Job>(label: "framescrub.highlights.activity", qos: .utility) {
        [weak self, cache = ActivityMapCache(catalog: CommandLine.arguments.contains("--bench-highlights") ? MediaCatalog(url: nil) : .shared)] job in
        let request: Request
        switch job {
        case let .restore(source, token):
            guard !token.isCancelled, let identity = source.identity else { return }
            let snapshot = cache.load(for: identity, duration: source.duration) { token.isCancelled }
            DispatchQueue.main.async { [weak self] in self?.restored(snapshot, token: token) }
            return
        case let .measure(measurement):
            request = measurement
        }
        guard !request.token.isCancelled else { return }
        let interruption = Token()
        let shouldCancel: @Sendable () -> Bool = {
            if request.token.isCancelled || request.source.shouldYield() { interruption.cancel() }
            return interruption.isCancelled
        }
        let result = try? ActivityMediaAnalysis.collect(in: request.range, url: request.source.url,
                                                        sharedCache: request.source.cache, isCancelled: shouldCancel)
        if let result, let identity = request.source.identity, !shouldCancel() {
            cache.store(result.samples, in: request.range, for: identity, duration: request.source.duration)
        }
        let updated = result.map { ActivityMap(duration: request.source.duration, samples: request.previous + $0.samples) }
        let yielded = shouldCancel()
        DispatchQueue.main.async { [weak self] in
            self?.finished(request, result: result, updated: updated, yielded: yielded)
        }
    }

    private(set) var map = ActivityMap(duration: 0, samples: [])
    var canWork: (() -> Bool)?
    var onUpdate: ((ActivityMap) -> Void)?
    var onFailure: (() -> Void)?

    func configure(url: URL, cache: ReadCache, duration: Double, identity: MediaFileIdentity? = nil,
                   shouldYield: @escaping @Sendable () -> Bool) {
        stop()
        let source = Source(url: url, cache: cache, identity: identity, duration: duration, shouldYield: shouldYield)
        self.source = source
        map = ActivityMap(duration: duration, samples: [])
        if identity != nil {
            let token = Token()
            restoring = token
            worker.submit(.restore(source, token))
        }
    }

    private func restored(_ snapshot: ActivityMapCache.Snapshot?, token: Token) {
        guard token === restoring, !token.isCancelled else { return }
        restoring = nil
        if let snapshot {
            map = snapshot.map
            examined = snapshot.examined
            restoredSampleCount = map.samples.count
            if examined.count >= Self.maximumWindows { automaticallyExpands = false }
            onUpdate?(map)
        }
        if let time = deferredSample { deferredSample = nil; sample(near: time) }
        if deferredExpansion { deferredExpansion = false; expand() }
        resumeIfPossible()
    }

    func sample(near time: Double) {
        if restoring != nil { deferredSample = time; return }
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
        if restoring != nil { deferredExpansion = true; return }
        enqueue(windows: Self.windowsPerExpansion)
        resumeIfPossible()
    }

    private func enqueue(windows: Int) {
        let limit = min(windows, Self.maximumWindows - examined.count - pending.count)
        guard limit > 0 else { return }
        for _ in 0..<limit {
            guard let gap = widestUnexaminedRange(), gap.upperBound - gap.lowerBound >= 0.5 else { break }
            let length = min(Self.windowLength, gap.upperBound - gap.lowerBound)
            let start = gap.lowerBound + (gap.upperBound - gap.lowerBound - length) / 2
            pending.append(start..<min(gap.upperBound, start + length))
        }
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
        guard restoring == nil, active == nil, let source, !pending.isEmpty || automaticallyExpands,
              canWork?() != false, !source.shouldYield() else { return }
        if let range = pending.first {
            autoStart?.cancel()
            autoStart = nil
            let token = Token()
            active = token
            worker.submit(.measure(Request(source: source, range: range, previous: map.samples, token: token)))
        } else if automaticallyExpands, autoStart == nil {
            // One opportunity per sampling interval. Never poll for visibility
            // or readiness: the window already wakes the worker for both.
            autoStart = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                autoStart = nil
                guard automaticallyExpands, canWork?() != false, !source.shouldYield() else { return }
                enqueue(windows: 1)
                guard let range = pending.first else {
                    automaticallyExpands = false
                    onUpdate?(map)
                    return
                }
                autoWindow = range
                resumeIfPossible()
            }
        }
    }

    private func cancelAutoWindow() {
        autoStart?.cancel()
        autoStart = nil
        if let autoWindow {
            if pending.first == autoWindow {
                active?.cancel()
                active = nil
            }
            pending.removeAll { $0 == autoWindow }
            self.autoWindow = nil
        }
    }

    func suspend() {
        cancelAutoWindow()
        active?.cancel()
        active = nil
    }

    func stop() {
        suspend()
        restoring?.cancel()
        restoring = nil
        deferredSample = nil
        deferredExpansion = false
        restoredSampleCount = 0
        source = nil
        automaticallyExpands = false
        examined.removeAll()
        pending.removeAll()
        pictures.removeAll()
        pictureBytes = 0
        map = ActivityMap(duration: 0, samples: [])
    }

    func preview(at time: Double) -> CGImage? { pictures.last { $0.time == time }?.image }

    private func finished(_ request: Request, result: ActivityMediaAnalysis.Result?, updated: ActivityMap?, yielded: Bool) {
        guard active === request.token, !request.token.isCancelled else { return }
        active = nil
        // The window wakes pending work on foreground readiness. Recheck after a yield in
        // case it arrived while this job was still unwinding and still owned the slot.
        if yielded {
            resumeIfPossible()
            return
        }
        if autoWindow == request.range { autoWindow = nil }
        pending.removeFirst()
        guard let result, let updated else {
            pending.removeAll()
            automaticallyExpands = false
            onUpdate?(map)
            onFailure?()
            return
        }
        examined.append(request.range)
        if examined.count == Self.maximumWindows { automaticallyExpands = false }
        map = updated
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
