import CoreGraphics
import Foundation

public struct PreviewImage: @unchecked Sendable {
    public let image: CGImage
    public let requestedSeconds: Double
    public let frameSeconds: Double
    public let requestedAt: Double
    public let readyAt: Double
    public let sourceFrame: DecodedFrame?
}

/// Thumbnails for the seek bar (spec §7.3): a background decoder with its own demuxer returns the keyframe
/// at or before the requested time. Requests collapse to the latest. Ready images and matching playback
/// keyframes are reused before opening the decoder; thumbnail rendering stays on this provider's worker.
public final class PreviewProvider: @unchecked Sendable {
    public typealias ThumbnailRenderer = @Sendable (DecodedFrame, Double, Int) -> CGImage?
    public var onImage: ((PreviewImage) -> Void)?          // main queue
    /// Optional first picture from the same seek. Never completes or replaces the exact request.
    package var onApproximation: (@MainActor (PreviewImage) -> Void)?
    public var onUnavailable: (() -> Void)?                // main queue; the file cannot be previewed
    /// Main queue, after image delivery (or failure): a serial consumer may submit its next visible thumbnail.
    public var onRequestFinished: (() -> Void)?
    /// A cold request yielded to the main player. Called before onRequestFinished.
    public var onDeferred: (() -> Void)?
    public var decodeCount: Int { lock.withLock { decodes } }
    var isStopped: Bool { lock.withLock { stopped } }

    private let url: URL
    private let readCache: ReadCache?
    private let rotation: Int
    private let widthPixels: Int
    private let foregroundNeedsFrame: (@Sendable () -> Bool)?
    private var readThrottle: PreviewReadThrottle
    private let readAhead: Bool
    private let softwareThreads: Int32
    private let diagnosticGroup: String
    private lazy var renderer = FrameImageRenderer() // worker-only, including Core Image context creation
    private let imagePool: PreviewImagePool
    private let frameCache: FrameCache?
    private let shouldYield: (@Sendable () -> Bool)?
    private let lock = NSLock()
    private var index: FrameIndex
    private var decoder: VideoDecoder?
    private var skimCursor: (frame: Int, pts: Int64)? // serial decoder worker only
    private var requestedSkimKey: Int? // protected by lock
    private var failed = false
    private var stopped = false
    private var decodes = 0
    private var requestedGeneration = 0
    private var deliveredGeneration = 0
    private struct Request: Sendable {
        let seconds: Double
        let readyOnly: Bool
        let speculative: Bool
        let progressive: Bool
        let generation: Int
        let at: Double
    }
    private let owner = UUID()
    private let policy: NetworkPolicy
    private let priority: PreviewWorkQueue.Priority
    private var throttleWake: DispatchWorkItem?
    private var waitingForPlayback: Request?
    private let exactSample: Bool
    private let exactIndexedTimes: Bool
    private let retainsSourceFrame: Bool
    private let renderThumbnail: ThumbnailRenderer?
    private let canRenderReadyThumbnail: (@Sendable (Double) -> Bool)?
    private let renderReadyThumbnail: ThumbnailRenderer?

    /// Custom ready renderers and their readiness checks use only in-memory inputs.
    public init(url: URL, index: FrameIndex, rotationClockwise: Int, widthPixels: Int, readCache: ReadCache? = nil,
                policy: NetworkPolicy = .local, qos: DispatchQoS.QoSClass = .userInitiated,
                imagePool: PreviewImagePool? = nil, frameCache: FrameCache? = nil, exactSample: Bool = false,
                retainsSourceFrame: Bool = false, foregroundNeedsFrame: (@Sendable () -> Bool)? = nil,
                shouldYield: (@Sendable () -> Bool)? = nil, renderThumbnail: ThumbnailRenderer? = nil,
                canRenderReadyThumbnail: (@Sendable (Double) -> Bool)? = nil,
                renderReadyThumbnail: ThumbnailRenderer? = nil, exactIndexedTimes: Bool = false) {
        self.url = url
        self.readCache = readCache
        self.index = index
        self.imagePool = imagePool.flatMap { $0.matches(url: url, rotationClockwise: rotationClockwise) ? $0 : nil }
            ?? PreviewImagePool(url: url, rotationClockwise: rotationClockwise)
        self.frameCache = frameCache
        self.shouldYield = shouldYield
        self.exactSample = exactSample
        self.exactIndexedTimes = exactIndexedTimes
        self.retainsSourceFrame = retainsSourceFrame
        self.renderThumbnail = renderThumbnail
        self.canRenderReadyThumbnail = canRenderReadyThumbnail
        self.renderReadyThumbnail = renderReadyThumbnail
        rotation = rotationClockwise
        self.widthPixels = max(1, widthPixels)
        self.foregroundNeedsFrame = foregroundNeedsFrame
        readThrottle = PreviewReadThrottle(interval: policy.previewSettle)
        readAhead = policy.sideReadAhead
        // A filmstrip samples one keyframe at a time. Its software fallback stays within the serial utility budget.
        softwareThreads = qos == .utility || qos == .background ? 1 : 0
        diagnosticGroup = policy.isNetwork ? "preview.network" : "preview.local"
        self.policy = policy
        priority = qos == .utility || qos == .background ? .filmstrip : .hover
    }

    public func request(seconds: Double, readyOnly: Bool = false, speculative: Bool = false, progressive: Bool = false) {
        let (generation, current, skip) = lock.withLock { () -> (Int, FrameIndex, Bool) in
            requestedGeneration += 1
            requestedSkimKey = progressive && index.isExact
                ? index.keyframe(atOrBefore: index.frameNumber(forSeconds: seconds)) : nil
            waitingForPlayback = nil
            throttleWake?.cancel()
            throttleWake = nil
            return (requestedGeneration, index, stopped || failed)
        }
        guard !skip else { finishRequest(); return }
        let request = Request(seconds: seconds, readyOnly: readyOnly, speculative: speculative, progressive: progressive,
                              generation: generation, at: PlaybackDiagnostics.enabled ? PlaybackDiagnostics.now() : 0)
        // Shared ready images bypass a worker waiting on a cold-read deadline or decoding.
        if current.isExact || !HLSDemuxInput.matches(url) {
            let key = current.pts(forFrame: sampleFrame(seconds, index: current))
            if let image = imagePool.image(pts: key, widthPixels: widthPixels, use: request.speculative ? .warmup : .timeline) {
                if PlaybackDiagnostics.enabled { PlaybackDiagnostics.shared.record("cache_hit", 1, group: diagnosticGroup) }
                deliver(image, request: request, frameSeconds: current.seconds(forPTS: key))
                finishRequest()
                return
            }
        }
        enqueue(request)
    }

    private func enqueue(_ request: Request) {
        lock.withLock {
            guard !stopped, request.generation == requestedGeneration else { return }
            PreviewWorkQueue.shared.submit(owner: owner, cache: readCache, policy: policy,
                                           priority: request.speculative ? .prewarm : priority) { [weak self] interrupted in
                self?.handle(request, interrupted: interrupted)
            }
        }
    }

    /// Hover has no serial loader to resubmit a cold miss. Retain its latest
    /// request until playback signals readiness, or the pointer leaves.
    package func resumeAfterPlayback() {
        guard let request = lock.withLock({ waitingForPlayback }),
              foregroundNeedsFrame?() != true, shouldYield?() != true else { return }
        let resume = lock.withLock {
            guard waitingForPlayback?.generation == request.generation else { return false }
            waitingForPlayback = nil
            return true
        }
        if resume { enqueue(request) }
    }

    package func cancelPending() {
        lock.withLock {
            requestedGeneration += 1
            deliveredGeneration = requestedGeneration
            waitingForPlayback = nil
            throttleWake?.cancel()
            throttleWake = nil
            PreviewWorkQueue.shared.cancel(owner: owner)
        }
    }

    /// A serial film loader can replace an unstarted warm request immediately.
    /// If it already started the loader must still wait for its completion.
    package func withdrawQueuedRequest() -> Bool {
        PreviewWorkQueue.shared.cancel(owner: owner)
    }

    /// The exact index arrived: later requests use it.
    public func updateIndex(_ newIndex: FrameIndex) { lock.withLock { index = newIndex } }

    /// Cheap readiness check for the bounded film scheduler: no I/O, rendering or full-cache scan.
    public func canReuse(seconds: Double) -> Bool {
        let current = lock.withLock { index }
        if HLSDemuxInput.matches(url) {
            let number = current.frameNumber(forSeconds: seconds)
            guard renderThumbnail != nil else { return frameCache?.hasReadyFrame(number) == true }
            guard let frame = frameCache?.frame(number) else { return false }
            return imagePool.contains(pts: frame.pts, widthPixels: widthPixels) ||
                canRenderReadyThumbnail?(current.seconds(forPTS: frame.pts)) == true
        }
        let n = sampleFrame(seconds, index: current)
        let pts = current.pts(forFrame: n)
        if imagePool.contains(pts: pts, widthPixels: widthPixels) { return true }
        return frameCache?.frame(n)?.pts == pts &&
            (renderThumbnail == nil || canRenderReadyThumbnail?(current.seconds(forPTS: pts)) == true)
    }

    private func sampleFrame(_ seconds: Double, index: FrameIndex) -> Int {
        let frame = index.frameNumber(forSeconds: seconds)
        // The filmstrip submits exact frame timestamps only for detail tiles. Its other
        // samples arrive already bucketed to keyframes (or nominal time without an exact index).
        if exactSample || (exactIndexedTimes && index.isExact && index.seconds(forFrame: frame) == seconds) {
            return frame
        }
        return index.keyframe(atOrBefore: frame)
    }

    public func stop() {
        lock.withLock { stopped = true }
        cancelPending()
        onImage = nil
        onApproximation = nil
        onUnavailable = nil
        onRequestFinished = nil
        onDeferred = nil
    }

    private func handle(_ request: Request, interrupted: CancellationFlag) {
        let seconds = request.seconds
        var retrying = false
        defer { if !retrying { finishRequest() } }
        func yieldColdRead() {
            if priority == .hover, foregroundNeedsFrame != nil, !request.speculative {
                retrying = lock.withLock {
                    guard !stopped, request.generation == requestedGeneration else { return false }
                    waitingForPlayback = request
                    return true
                }
                // Readiness may have arrived between the decoder check and parking.
                if retrying { DispatchQueue.main.async { [weak self] in self?.resumeAfterPlayback() } }
            } else {
                deferToForeground()
            }
        }
        var activeSkimKey: Int?
        func obsolete() -> Bool {
            if shouldYield?() == true || foregroundNeedsFrame?() == true { interrupted.cancel() }
            return interrupted.isCancelled || lock.withLock {
                // Finish useful work within one GOP even when the pointer never stops moving.
                stopped || request.generation <= deliveredGeneration ||
                    (activeSkimKey != nil && request.generation != requestedGeneration && requestedSkimKey != activeSkimKey)
            }
        }
        let report = PlaybackDiagnostics.shared
        func measure(_ name: String, since start: Double) {
            if PlaybackDiagnostics.enabled { report.record(name, (PlaybackDiagnostics.now() - start) * 1000, group: diagnosticGroup) }
        }
        measure("request_queue_ms", since: request.at)
        let (current, skip) = lock.withLock { (index, stopped || failed || request.generation != requestedGeneration) }
        guard !skip else { return }
        let n = current.frameNumber(forSeconds: seconds)
        let sample = sampleFrame(seconds, index: current)
        let hls = HLSDemuxInput.matches(url)
        // Nominal indexes can still select an exact PTS hit. Verify actual decoded PTS before
        // reusing a playback frame, since the nominal frame number alone can match a different picture.
        let key: Int64? = hls && !current.isExact ? frameCache?.frame(sample)?.pts : current.pts(forFrame: sample)
        if let key, let hit = imagePool.image(pts: key, widthPixels: widthPixels, use: request.speculative ? .warmup : .timeline) {
            if PlaybackDiagnostics.enabled { report.record("cache_hit", 1, group: diagnosticGroup) }
            deliver(hit, request: request, frameSeconds: current.seconds(forPTS: key))
            return
        }
        if let key, let frame = frameCache?.frame(sample), frame.pts == key {
            let frameSeconds = current.seconds(forPTS: frame.pts)
            if !request.readyOnly, renderThumbnail != nil, canRenderReadyThumbnail?(frameSeconds) != true,
               obsolete() {
                yieldColdRead()
                return
            }
            if let image = thumbnail(frame, seconds: frameSeconds, readyOnly: request.readyOnly) {
                imagePool.set(image, pts: frame.pts, widthPixels: widthPixels, use: request.speculative ? .warmup : .timeline)
                deliver(image, request: request, frameSeconds: frameSeconds,
                        sourceFrame: retainsSourceFrame ? frame : nil)
                return
            }
            // A custom renderer can be waiting for metadata. Re-decoding the same picture cannot make it ready.
            if renderThumbnail != nil { return }
        }
        // A speculative reuse may lose its source frame to eviction before this worker runs. Never turn it
        // into a new read/decode.
        guard !request.readyOnly, !hls else { return }
        // Limit cold reads without starving a moving pointer; ready-only work never reaches this path.
        let interval = readCache?.previewInterval(fallback: readThrottle.interval) { foregroundNeedsFrame?() == true }
        let delay = readThrottle.delay(at: ProcessInfo.processInfo.systemUptime, interval: interval)
        if delay > 0 {
            let start = PlaybackDiagnostics.now()
            // Return the decode slot while rate limited. New input still uses
            // the previous cold read's deadline, never a new dwell per event.
            let wake = DispatchWorkItem { [weak self] in
                guard let self else { return }
                if PlaybackDiagnostics.enabled {
                    PlaybackDiagnostics.shared.record("read_throttle_ms", (PlaybackDiagnostics.now() - start) * 1000,
                                                      group: self.diagnosticGroup)
                }
                self.enqueue(request)
            }
            retrying = lock.withLock {
                guard !stopped, request.generation == requestedGeneration else { return false }
                throttleWake = wake
                DispatchQueue.global(qos: priority == .hover ? .userInitiated : .utility)
                    .asyncAfter(deadline: .now() + delay, execute: wake)
                return true
            }
            return
        }
        guard lock.withLock({ !stopped && request.generation == requestedGeneration }) else { return }
        if obsolete() { yieldColdRead(); return }
        readThrottle.started(at: ProcessInfo.processInfo.systemUptime)
        if decoder == nil {
            let start = PlaybackDiagnostics.now()
            defer { measure("decoder_open_ms", since: start) }
            do {
                decoder = try VideoDecoder(source: MediaSource(url: url, readCache: readCache, readAhead: readAhead, hlsSession: nil, videoWorker: true),
                                           index: current, preferHardware: true, allowVideoToolboxBackend: true,
                                           softwareThreads: softwareThreads)
            } catch {
                if obsolete() { yieldColdRead(); return }
                // A folded filmstrip may hit a temporary read failure before the user asks for previews.
                guard !request.speculative else { return }
                lock.withLock { failed = true }
                DispatchQueue.main.async { [weak self] in
                    guard let self, !self.lock.withLock({ self.stopped }) else { return }
                    self.onUnavailable?()
                }
                return
            }
        }
        do {
            let decoder = decoder!
            decoder.diagnosticRole = "preview"
            decoder.index = current
            if obsolete() { yieldColdRead(); return }
            let seekStart = PlaybackDiagnostics.now()
            let keyframe = current.keyframe(atOrBefore: sample)
            let progressive = request.progressive && current.isExact && sample > keyframe && priority == .hover
            var continuingTo: Int?
            let cursor = skimCursor
            skimCursor = nil
            if progressive, let cursor, cursor.frame >= keyframe, cursor.frame < sample,
               current.pts(forFrame: cursor.frame) == cursor.pts {
                activeSkimKey = keyframe
                continuingTo = sample
            } else if progressive {
                // Read one ordinary output first. Suppressing preroll output here would leave
                // VideoToolbox's reorder queue waiting for the end of a long GOP.
                try decoder.seekToKeyframe(near: keyframe)
                if let first = try decoder.nextFrame(keepingPrerollFrom: nil, isObsolete: obsolete, onPreroll: { _ in }),
                   first.number == keyframe {
                    continuingTo = sample
                    let time = current.seconds(forPTS: first.pts)
                    let cached = imagePool.image(pts: first.pts, widthPixels: widthPixels, use: .timeline)
                    if let image = cached ?? thumbnail(first, seconds: time) {
                        if cached == nil { imagePool.set(image, pts: first.pts, widthPixels: widthPixels, use: .timeline) }
                        activeSkimKey = keyframe
                        deliver(image, request: request, frameSeconds: time, sourceFrame: retainsSourceFrame ? first : nil,
                                approximation: true)
                    }
                }
            }
            if continuingTo == nil {
                if exactSample || sample != current.keyframe(atOrBefore: n) { try decoder.seek(toFrame: sample) }
                else { try decoder.seekToKeyframe(near: n) }
            }
            guard let frame = try decoder.nextFrame(keepingPrerollFrom: nil, continuingTo: continuingTo,
                isObsolete: obsolete, onPreroll: { _ in }) else {
                if obsolete() { yieldColdRead() }
                return
            }
            if request.progressive && current.isExact && frame.number == sample {
                skimCursor = (sample, frame.pts)
            }
            measure("seek_decode_ms", since: seekStart)
            if obsolete() { yieldColdRead(); return }
            let renderStart = PlaybackDiagnostics.now()
            guard let image = thumbnail(frame, seconds: current.seconds(forPTS: frame.pts)) else { return }
            measure("thumbnail_render_ms", since: renderStart)
            lock.withLock { decodes += 1 }
            imagePool.set(image, pts: frame.pts, widthPixels: widthPixels, use: request.speculative ? .warmup : .timeline)
            deliver(image, request: request, frameSeconds: current.seconds(forPTS: frame.pts),
                    sourceFrame: retainsSourceFrame ? frame : nil)
        } catch is CancellationError {
            yieldColdRead()
        } catch {
            decoder = nil      // a transient seek/decode error drops this request; the next one reopens the file
        }
    }

    private func thumbnail(_ frame: DecodedFrame, seconds: Double, readyOnly: Bool = false) -> CGImage? {
        if let renderThumbnail {
            // Only the explicitly cache-only renderer may run in a ready-only request.
            if readyOnly { return renderReadyThumbnail?(frame, seconds, widthPixels) }
            return renderThumbnail(frame, seconds, widthPixels)
        }
        return renderer.thumbnail(for: frame, rotationClockwise: rotation, width: widthPixels)
    }

    private func deferToForeground() {
        if PlaybackDiagnostics.enabled { PlaybackDiagnostics.shared.record("foreground_deferred", 1, group: diagnosticGroup) }
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.lock.withLock({ self.stopped }) else { return }
            self.onDeferred?()
        }
    }

    private func finishRequest() {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.lock.withLock({ self.stopped }) else { return }
            self.onRequestFinished?()
        }
    }

    private func deliver(_ image: CGImage, request: Request, frameSeconds: Double, sourceFrame: DecodedFrame? = nil,
                         approximation: Bool = false) {
        let ready = PlaybackDiagnostics.enabled ? PlaybackDiagnostics.now() : 0
        let result = PreviewImage(image: image, requestedSeconds: request.seconds, frameSeconds: frameSeconds,
                                  requestedAt: request.at, readyAt: ready, sourceFrame: sourceFrame)
        let group = diagnosticGroup
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let deliverable = self.lock.withLock { () -> Bool in
                // A slow cold result is useful until a newer ready image has actually been delivered.
                guard !self.stopped, request.generation > self.deliveredGeneration else { return false }
                if !approximation { self.deliveredGeneration = request.generation }
                return true
            }
            guard deliverable else { return }
            if approximation { self.onApproximation?(result); return }
            if PlaybackDiagnostics.enabled {
                PlaybackDiagnostics.shared.record("ready_to_callback_ms", (PlaybackDiagnostics.now() - ready) * 1000, group: group)
                PlaybackDiagnostics.shared.record("request_to_callback_ms", (PlaybackDiagnostics.now() - request.at) * 1000, group: group)
            }
            self.onImage?(result)
        }
    }
}
