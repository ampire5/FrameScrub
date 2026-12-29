import CFFmpeg
import Foundation
import QuartzCore

public enum FillMode: Sendable { case playing, paused, reversing }

/// Keeps a FrameCache filled around the focus frame with two background decoders, each with
/// its own demuxer:
/// - forward: decodes sequentially from the focus upward (this also feeds playback);
/// - backward (paused and reversing): decodes chunks that end just below the cached run containing the
///   focus, starting from the chunk's keyframe, so stepping backwards never waits on a decode. While playing backward
///   (reverse playback spec §4) the chunks follow one another down the file and may skip frames (§5).
// Safety: runtime state is guarded by condition and FrameCache's lock; each decoder stays on its own worker.
// Callback configuration and fixedReverseLevel are set before start and remain unchanged until stop completes.
// Replace the unchecked conformance when this configuration can be captured in an immutable worker plan.
public final class CacheFiller: @unchecked Sendable {
    public let cache: FrameCache
    /// Called on a worker thread after a frame has been inserted into the cache.
    public var onInsert: (@Sendable (Int) -> Void)?
    /// One picture from an active long local preroll, paired with its exact target. It does not enter the cache.
    var onPrerollPreview: (@Sendable (DecodedFrame, Int) -> Void)?
    /// Worker-thread notification when a previously unresolved focus is now known to have no decodable frame.
    public var onFocusUnavailable: (@Sendable (Int) -> Void)?
    /// Called on a worker thread with the first decoding error (later ones only update `lastError`).
    public var onError: (@Sendable (Error) -> Void)?
    /// A worker left the active playback window undecodable after an error.
    var onPlaybackFailure: (@Sendable () -> Void)?
    /// Called on the forward worker's thread with a `requestKeyframe` id and the frame it landed on
    /// (the request's `from` when it failed).
    public var onLanded: (@Sendable (_ id: Int, _ frame: Int) -> Void)?

    private let url: URL
    private let readCache: ReadCache?
    private let hlsSession: HLSMediaSession?
    // Guarded by condition. Reads for the old focus must end before the worker seeks again.
    private var hlsForwardRead: HLSReadInterrupt?
    private var hlsForwardTarget: Int?
    private var hlsBackwardRead: HLSReadInterrupt?
    private var forwardSeekTarget: Int?
    private var forwardSeekGeneration = 0
    private var hardwarePreferred: Bool
    private let estimatedFrameBytes: Int
    private let policy: NetworkPolicy
    /// Frames kept above and below the playhead when not playing (`NetworkPolicy`), nil = what the budget allows.
    private let windowCap: (ahead: Int, behind: Int)?
    private let playbackLookahead: Int
    private let prefersPackedOutput: Bool
    private let condition = NSCondition()
    private let finished = DispatchGroup()
    private var index: FrameIndex
    private var indexVersion = 0
    private var focus = 0
    /// The ranges worth caching, sorted (an A–B loop, locked segments; see `setRegions`), and how playback goes on at
    /// the end of one.
    private var regions: [ClosedRange<Int>] = []
    private var advance = SegmentAdvance.repeating
    private var mode = FillMode.paused
    private var direction = 0
    /// Paused: the direction the window leans toward (`backShareLocked`), and where a move against it began. It turns
    /// only once the focus has gone `turnFrames` the other way: rocking a frame or two back and forth tilted the whole
    /// window on every step, evicting half of it to decode it again.
    private var lean = 0
    private var turnStart: Int?
    /// The last relative forward move, kept through the turn hysteresis so history survives the first backward steps.
    private var pausedForwardStep = 0
    private var pausedReverseInputAt: Double?
    private var pausedReverseLead = 0
    private var pausedReversePreroll: Double?
    private var running = false
    private var backend: DecoderBackendKind?
    private var codec = ""
    private var error: Error?
    private var playbackFailureVersion: Int?
    private var creationAttempts = 0
    private var forwardSeekCount = 0
    private var poolReleaseCount = 0
    var onColdPreviewMayResume: (@Sendable () -> Void)?
    private var previewWaitingForChunk = false
    /// The chunk the backward worker is decoding: the forward worker leaves its frames alone.
    private var backwardChunk: ClosedRange<Int>?
    private var keyframeRequest: (id: Int, target: Int, from: Int, direction: Int)?
    /// Reversing: the last frame of the next chunk (the one below the chunk planned last).
    private var reverseNext: Int?
    private var reverseSpeed = 1.0
    private var reverseFrameRate = 30.0
    private var level: ReverseLevel?
    /// Per level, frames of video a chunk got through per second of decoding (exponential average over chunks) and
    /// when it was last measured: a level not measured for `measurementLifetime` is tried again for a new speed.
    private var coverage: [ReverseLevel: (value: Double, at: Double)] = [:]
    static let measurementLifetime = 10.0
    /// Reversing jumps (a seek, the loop, a turn, a new index): a chunk given up for one is not a slow chunk.
    private var reverseJumps = 0
    /// Seconds a reversing chunk takes (exponential average): how far playback moves while one decodes.
    private var chunkSeconds: Double?
    /// Tests: a level that never changes.
    var fixedReverseLevel: ReverseLevel?
    private let now: @Sendable () -> Double
    /// The last jump: a focus move onto a frame not in the cache, other than a short step backward.
    private var jumpedAt = -Double.infinity
    private var jumpFocus: Int?
    private var previewFocus: Int?
    private var currentLanding: ClosedRange<Int>?
    private var previousLanding: ClosedRange<Int>?

    /// Gaps up to this many frames are decoded through instead of seeking.
    private static let sequentialGap = 48
    /// Windows are filled to this fraction of the budget so eviction never fights the fillers.
    private static let fillRatio = 0.9
    /// Largest backward chunk, as a fraction of the budget.
    private static let chunkRatio = 0.4
    // Long-GOP 4K60 at 256 MiB: a larger paused backward chunk covered 134–136
    // of 288 requests, versus about 89. Cap the extension at a sequential gap.
    private static let pausedBackwardChunkRatio = 0.75
    // Local 4K60 with long GOPs and a 256 MiB cache: more runway let reverse
    // preroll finish before the focus moved past it. See docs/bench/live-scrub-cache.md.
    private static let pausedLocalBackwardShare = 0.88
    // Keep up to 16 frames behind single-frame forward scrubbing. At 256 MiB
    // this kept the start of each 4K direction change in cache. Larger windows
    // already keep this much history with the ordinary forward bias.
    private static let pausedForwardHistory = 16
    /// 4K H.264, 250-frame GOP, 256 MiB on M4 Max: retaining three frames still required
    /// another GOP pass within eight backward steps. Retaining eight covered the sweep.
    /// See docs/bench/live-scrub-cache.md.
    private static let localSeekHistory = 8
    /// A hardware decoder whose pool keeps more unused buffers than this share of the budget (at least
    /// `minPoolSurplus` frames) is replaced where that costs nothing: before a seek and while its worker waits.
    /// Otherwise each worker's pool keeps as many frames as it ever held in the cache: playing 4K and then stepping
    /// back, VTDecoderXPCService held 2.4× the budget (1.2× with this).
    private static let poolSurplusRatio = 0.1
    private static let minPoolSurplus = 8
    /// After this many consecutive failures to create a decoder, a worker stops trying (and
    /// marks what it was asked for undecodable) until the index changes.
    static let maxCreationFailures = 3
    /// Spec §3.3: after a jump the backward worker waits this long (and for the focus frame), so the file is
    /// read for the frame the user wants first.
    static let jumpSettle = 0.25
    /// How far the focus goes against `lean` before the window turns. Rocking ±1–2 frames in the middle of
    /// h264_cfr_gop250.mp4 (300 MiB, M4 Max): 1400–2800 frames decoded and 100 seeks in 200 steps before, 1 after.
    static let turnFrames = 8
    /// Reversing: frames kept decoded above the focus, so pausing and stepping forward do not wait.
    public static let reverseAhead = 8

    public init(url: URL, index: FrameIndex, cache: FrameCache, estimatedFrameBytes: Int,
                playbackLookahead: Int, preferHardware: Bool = true, readCache: ReadCache? = nil,
                policy: NetworkPolicy = .local, frameRate: Double = 30, prefersPackedOutput: Bool = false,
                hlsSession: HLSMediaSession? = nil, now: @escaping @Sendable () -> Double = CACurrentMediaTime) {
        self.url = url
        self.now = now
        self.readCache = readCache
        self.hlsSession = hlsSession
        self.index = index
        self.cache = cache
        self.estimatedFrameBytes = estimatedFrameBytes
        self.playbackLookahead = playbackLookahead
        self.prefersPackedOutput = prefersPackedOutput
        self.policy = policy
        windowCap = policy.frameAheadSeconds.map {
            (max(2, Int($0 * frameRate)), max(0, Int((policy.frameBehindSeconds ?? $0) * frameRate)))
        }
        hardwarePreferred = preferHardware
    }

    public var decoderStatus: (codec: String, backend: DecoderBackendKind)? {
        condition.withLock { backend.map { (codec, $0) } }
    }

    public var lastError: Error? { condition.withLock { error } }

    /// VideoToolbox or software (`hwdec`). A worker replaces its decoder where that costs nothing: before a seek or
    /// at a keyframe.
    public var preferHardware: Bool {
        get { condition.withLock { hardwarePreferred } }
        set { condition.withLock { hardwarePreferred = newValue } }
    }

    /// True while the workers run and the focus frame is neither cached nor known to be undecodable
    /// (the index scan yields meanwhile, spec §2.2).
    public var hasUnresolvedFocus: Bool {
        condition.withLock {
            let n = clampedFocusLocked()
            return running && !cache.hasReadyFrame(n) && !cache.isUndecodable(n)
        }
    }

    /// The local filmstrip shares VideoToolbox with the backward worker. Once a preview
    /// observes its chunk, arrange one wake-up even if the focus is already on screen.
    var shouldYieldColdPreview: Bool {
        condition.withLock {
            guard running else { return false }
            if mode == .paused, direction < 0, !policy.isNetwork, hlsSession == nil, backwardChunk != nil {
                previewWaitingForChunk = true
                return true
            }
            let n = clampedFocusLocked()
            return !cache.hasReadyFrame(n) && !cache.isUndecodable(n)
        }
    }

    /// Decoder creations attempted by both workers (for tests).
    var decoderCreationAttempts: Int { condition.withLock { creationAttempts } }

    /// Seeks by the forward worker (for tests).
    var forwardSeeks: Int { condition.withLock { forwardSeekCount } }

    /// Decoders given up for the buffers their pools kept (for tests).
    var poolReleases: Int { condition.withLock { poolReleaseCount } }

    public func start() {
        condition.withLock {
            running = true
            cache.setPackingClipFrameCount(index.isExact ? index.frameCount : nil, fillRatio: Self.fillRatio)
            cache.observeTierChanges(budgetChanged: { [weak self] in self?.cacheBudgetChanged() }) { [weak self] number, ready in
                guard let self else { return }
                let isRunning = condition.withLock {
                    condition.broadcast()
                    return running
                }
                if isRunning, ready { onInsert?(number) }
            }
        }
        let loops: [@Sendable () -> Void] = [{ self.forwardLoop() }, { self.backwardLoop() }]
        for body in loops {
            finished.enter()
            let thread = Thread { [finished] in
                body()
                finished.leave()
            }
            thread.qualityOfService = .userInitiated
            thread.start()
        }
    }

    private func wakeWorkers() { condition.withLock { condition.broadcast() } }

    private func resetReversePredictionLocked() {
        pausedReverseInputAt = nil
        guard pausedReverseLead != 0 else { return }
        pausedReverseLead = 0
        cache.setFocus(focus, backShare: backShareLocked())
    }

    private func cacheBudgetChanged() {
        condition.withLock {
            clearSeekLandingsLocked()
            resetReversePredictionLocked()
            condition.broadcast()
        }
    }

    /// Stops the workers. With `waitForExit: false` it returns at once; bumping `indexVersion`
    /// makes any in-flight result be discarded, so the shared cache can be cleared right away.
    public func stop(waitForExit: Bool = true) {
        condition.withLock {
            running = false
            clearSeekLandingsLocked()
            hlsForwardRead?.cancel()
            hlsBackwardRead?.cancel()
            cache.observeTierChanges(nil)
            indexVersion += 1
            condition.broadcast()
        }
        if waitForExit { finished.wait() }
    }

    public func setFocus(_ n: Int, mode: FillMode, direction: Int = 0, supersedesRead: Bool = false,
                         previewFrom: Int? = nil) {
        condition.withLock {
            if mode != self.mode || (supersedesRead && n != focus) {
                playbackFailureVersion = nil
            }
            cancelObsoleteHLSReadsLocked(target: n, mode: mode, supersedesRead: supersedesRead)
            if n != focus || mode != .paused {
                if mode == .paused, supersedesRead, !policy.isNetwork, hlsSession == nil, let previewFrom,
                   n - previewFrom > Self.sequentialGap, !cache.isResolved(n) {
                    previewFocus = n
                } else {
                    previewFocus = nil
                }
            }
            if supersedesRead, n != focus, let work = forwardSeekTarget,
               !cache.isResolved(n), abs(n - work) > Self.sequentialGap {
                let leavesGOP = !index.isExact || index.keyframe(atOrBefore: n) != index.keyframe(atOrBefore: work)
                // The current preroll may already have skipped this earlier picture.
                let earlierLocalTarget = n < work && mode == .paused && direction == 0 && regions.isEmpty
                    && !policy.isNetwork && hlsSession == nil && index.isExact
                if leavesGOP || earlierLocalTarget { forwardSeekGeneration += 1 }
            }
            // Reversing restarts at the new focus after a jump (a seek, the loop, starting to play backward). When the
            // focus only passed below the next chunk, decoding fell behind: the next chunk starts below the focus by the
            // frames playback passes while it decodes, and the frames on the way are skipped.
            if self.mode == .reversing && mode != .reversing { reverseJumps += 1 }   // a turn or a pause
            if mode == .reversing {
                let maxChunk = max(1, Int(Double(framesInBudgetLocked()) * Self.chunkRatio))
                if self.mode != .reversing || reverseNext.map({ n > focus + Self.reverseAhead || $0 - n > maxChunk }) ?? true {
                    reverseNext = n
                    reverseJumps += 1
                } else if let next = reverseNext, n < next {
                    // At most what leaves a whole chunk inside the window below the focus.
                    let room = Int(Double(framesInBudgetLocked()) * Self.fillRatio) - Self.reverseAhead - maxChunk
                    let lead = min(Int((chunkSeconds ?? 0) * reverseSpeed * reverseFrameRate), max(0, room))
                    reverseNext = max(0, Self.reverseChunkEnd(cursor: next, focus: n, leadFrames: lead))
                }
            }
            // Stepping back a few frames is what the backward worker is for: it must not wait then, even
            // right after a jump.
            if direction < 0 && (1...Self.sequentialGap).contains(focus - n) {
                jumpedAt = -.infinity
            } else if !cache.isResolved(n) && !(direction < 0 && n == focus) {
                jumpedAt = now()
                jumpFocus = n
            }
            if mode != .paused || direction == 0 {
                pausedForwardStep = 0
            } else if direction > 0, n != focus {
                pausedForwardStep = supersedesRead ? 0 : max(0, n - focus)
            }
            if mode == .paused, direction < 0, !supersedesRead, url.isFileURL, !policy.isNetwork, hlsSession == nil,
               index.isExact, regions.isEmpty, (1...Self.sequentialGap).contains(focus - n) {
                let at = now()
                if let previous = pausedReverseInputAt, let preroll = pausedReversePreroll, at > previous,
                   at - previous <= Self.jumpSettle {
                    let detents = (preroll / (at - previous)).rounded(.down)
                    pausedReverseLead = Int(min(Double(Self.sequentialGap), detents * Double(focus - n)))
                } else {
                    pausedReverseLead = 0
                }
                pausedReverseInputAt = at
            } else {
                pausedReverseInputAt = nil
                pausedReverseLead = 0
            }
            if mode != .paused || direction == 0 || lean == 0 || direction == lean {
                lean = direction
                turnStart = nil
            } else {
                let start = turnStart ?? focus
                if abs(n - start) >= Self.turnFrames {
                    lean = direction
                    turnStart = nil
                } else {
                    turnStart = start
                }
            }
            updateSeekLandingsLocked(target: n, mode: mode, supersedesRead: supersedesRead)
            focus = n
            self.mode = mode
            self.direction = direction
            // Eviction must follow the same lean as the projected window. Otherwise
            // the far edge can evict itself and keep a paused worker decoding it again.
            let share = backShareLocked()
            var retention = share
            if lean < 0, pausedReverseLead > 0 {
                let room = roomLocked()
                let shifted = min(pausedReverseLead, forwardAllowance(room: room, share: share))
                retention = min(0.95, share + Double(shifted) / Double(max(1, room)))
            }
            cache.setFocus(n, backShare: retention,
                           keepsForwardFramesReady: !policy.isNetwork && hlsSession == nil && index.isExact
                               && mode == .paused && direction > 0 && pausedForwardStep > 1)
            // A server can recover after FFmpeg exhausts its segment retries.
            // An explicit seek makes the requested neighborhood eligible again.
            if hlsSession != nil, supersedesRead { cache.retryUndecodable(in: windowLocked()) }
            condition.broadcast()
        }
    }

    private func updateSeekLandingsLocked(target: Int, mode: FillMode, supersedesRead: Bool) {
        guard mode == .paused, regions.isEmpty, hlsSession == nil, !policy.isNetwork, index.isExact else {
            clearSeekLandingsLocked()
            return
        }
        if currentLanding?.contains(target) == true { return }
        let history = Self.localSeekHistory
        // Two landings, their existing preroll and two spare frames for foreground fill.
        // Use decoded frame size even when compressed entries lower the cache average.
        if supersedesRead, abs(target - focus) > Self.sequentialGap,
           target - index.keyframe(atOrBefore: target) > Self.sequentialGap,
           cache.budgetBytes / max(1, estimatedFrameBytes, cache.averageFrameBytes ?? 0) >= 2 * (history + 1) + 2 {
            previousLanding = currentLanding.flatMap { cache.contains($0.upperBound) ? $0 : nil }
            currentLanding = (target - history)...target
            cache.keepSeekLandings([previousLanding, currentLanding].compactMap { $0 })
        } else {
            clearSeekLandingsLocked()
        }
    }

    private func clearSeekLandingsLocked() {
        guard currentLanding != nil else { return }
        previousLanding = nil
        currentLanding = nil
        cache.keepSeekLandings([])
    }

    private func cancelObsoleteHLSReadsLocked(target: Int, mode: FillMode, supersedesRead: Bool) {
        guard hlsSession != nil else { return }
        let coldSeek = supersedesRead && target != focus && !cache.isResolved(target)
        let forward = hlsForwardTarget.map { work in
            work != target && (coldSeek || abs(target - work) > Self.sequentialGap)
        } ?? false
        let backward = backwardChunk.map { chunk in
            mode != .reversing || (coldSeek && !chunk.contains(target))
        } ?? false
        if forward { hlsForwardRead?.cancel() }
        if backward { hlsBackwardRead?.cancel() }
        if forward || backward { indexVersion += 1 }
    }

    /// Confines decoding to `regions` (segment lock spec §3): an A–B loop, or the locked segments; empty: none. Each
    /// region reaches down to the keyframe at or before its start, which decoding the start needs. When all of them fit
    /// in the window's room they are all cached: the window first, then the rest of the focus region, then the other
    /// regions in play order. Otherwise the window stays inside the focus region, and with `advance` `.next` the start
    /// of the next region is decoded too. In flight, a frame or a chunk finishes; nothing outside the regions is started
    /// afterwards. A focus in no region (a seek away from the loop) gets the normal window, so the regions never
    /// starve the frame on screen.
    public func setRegions(_ regions: [ClosedRange<Int>], advance: SegmentAdvance) {
        let sorted = regions.sorted { $0.lowerBound < $1.lowerBound }
        condition.withLock {
            guard self.regions != sorted || self.advance != advance else { return }
            clearSeekLandingsLocked()
            self.regions = sorted
            self.advance = advance
            resetReversePredictionLocked()
            condition.broadcast()
        }
    }

    /// Reversing: the speed (magnitude) and the file's frame rate, so the backward worker can choose how many frames to
    /// decode (spec §5). The level restarts from the measured decode rate, or from the speed when there is none.
    public func setReverseDemand(speed: Double, framesPerSecond: Double) {
        condition.withLock {
            reverseSpeed = speed
            reverseFrameRate = framesPerSecond
            level = ReverseLevel.best(coverage: coverageLocked, needed: speed * framesPerSecond, speedMagnitude: speed)
            if mode == .reversing { condition.broadcast() }
        }
    }

    /// The level reverse playback decodes at; nil when not playing backward.
    public var reverseLevel: ReverseLevel? {
        condition.withLock { mode == .reversing ? reverseLevelLocked() : nil }
    }

    /// Spec §2.3: the forward worker seeks the demuxer to a keyframe beyond `current` in `direction`, near
    /// `target`, decodes it and reports it through `onLanded`. A newer request replaces a pending one.
    public func requestKeyframe(id: Int, toward target: Int, from current: Int, direction: Int) {
        condition.withLock {
            if hlsSession != nil, hlsForwardTarget != nil {
                hlsForwardRead?.cancel()
                indexVersion += 1
            }
            if forwardSeekTarget != nil { forwardSeekGeneration += 1 }
            clearSeekLandingsLocked()
            resetReversePredictionLocked()
            keyframeRequest = (id, target, current, direction)
            condition.broadcast()
        }
    }

    /// Switches to a new index. VFR video renumbers frames, so the caller clears the cache then.
    public func updateIndex(_ newIndex: FrameIndex, clearCache: Bool) {
        condition.withLock {
            clearSeekLandingsLocked()
            index = newIndex
            indexVersion += 1
            resetReversePredictionLocked()
            pausedReversePreroll = nil
            if mode == .reversing {   // the chunk in flight is dropped: start again at the focus, leaving no hole
                reverseNext = nil
                reverseJumps += 1
            }
            if clearCache { cache.removeAll() }
            cache.setPackingClipFrameCount(newIndex.isExact ? newIndex.frameCount : nil, fillRatio: Self.fillRatio)
            condition.broadcast()
        }
    }

    // MARK: Planning (callers hold `condition`)

    private func backShareLocked(room: Int? = nil) -> Double {
        if mode == .playing { return 0.5 }
        if mode == .reversing { return 0.95 }
        if lean < 0 {
            if mode == .paused, !policy.isNetwork, hlsSession == nil, index.isExact, regions.isEmpty {
                return Self.pausedLocalBackwardShare
            }
            return 0.75
        }
        if lean == 0 { return 0.6 }
        if !policy.isNetwork, hlsSession == nil, index.isExact, pausedForwardStep == 1 {
            let available = Double(max(1, room ?? roomLocked()))
            return max(0.25, min(0.6, Double(Self.pausedForwardHistory) / available))
        }
        return 0.25
    }

    private func clampedFocusLocked() -> Int { min(max(focus, 0), max(index.frameCount - 1, 0)) }

    private func framesInBudgetLocked() -> Int {
        cache.budgetBytes / max(1, cache.averageFrameBytes ?? estimatedFrameBytes)
    }

    /// Frames the cache holds besides the focus frame.
    private func capacityLocked() -> Int { max(1, framesInBudgetLocked() - 1) }

    /// Frames of the window besides the focus frame. The whole window (behind + focus + ahead) must fit in the budget,
    /// or eviction would discard window-edge frames and the fillers would re-decode them forever.
    private func roomLocked() -> Int {
        let room = min(max(4, Int(Double(framesInBudgetLocked()) * Self.fillRatio)), capacityLocked()) - 1
        return max(0, room - (previousLanding?.count ?? 0))
    }

    /// The region containing the focus.
    private func focusRegionLocked() -> Int? {
        let f = clampedFocusLocked()
        return regions.firstIndex { $0.contains(f) }
    }

    /// `region` down to the keyframe at or before its start, inside the file.
    private func extendedLocked(_ region: ClosedRange<Int>) -> ClosedRange<Int> {
        let upper = min(region.upperBound, max(index.frameCount - 1, 0))
        return min(index.keyframe(atOrBefore: min(region.lowerBound, upper)), upper)...upper
    }

    private func forwardAllowance(room: Int, share: Double) -> Int {
        min(room, max(2, Int(Double(room) * (1 - share))))
    }

    private func windowLocked() -> ClosedRange<Int> {
        let room = roomLocked()
        let share = backShareLocked(room: room)
        var ahead = forwardAllowance(room: room, share: share)
        if mode == .playing { ahead = min(ahead, playbackLookahead) }
        if mode == .reversing { ahead = min(room, Self.reverseAhead) }
        var behind = mode == .playing ? 0 : mode == .reversing ? room - ahead : min(room - ahead, Int(Double(room) * share))
        // The last measured preroll predicts how far the current detents will move us.
        // Lend only the existing forward allowance to the reverse window.
        if lean < 0, pausedReverseLead > 0 {
            let shifted = min(ahead, pausedReverseLead)
            ahead -= shifted
            behind += shifted
        }
        if let currentLanding, room >= currentLanding.count - 1 {
            // Move the window just enough to include the landing and its preroll
            // when the user steps back through them.
            ahead = min(max(ahead, currentLanding.upperBound - focus), room - (focus - currentLanding.lowerBound))
            behind = min(max(behind, focus - currentLanding.lowerBound), room - ahead)
        }
        if hlsSession != nil, mode == .paused { behind = 0 }
        if let cap = windowCap, mode != .reversing {
            ahead = min(ahead, max(cap.ahead, playbackLookahead))
            behind = min(behind, cap.behind)
        }
        let f = clampedFocusLocked()
        var lower = max(0, f - behind)
        var upper = min(max(index.frameCount - 1, 0), f + ahead)
        // A region wider than the budget is cut the same way: the window around the focus, inside the region's bounds.
        if let i = focusRegionLocked() {
            let region = extendedLocked(regions[i])
            lower = max(lower, region.lowerBound)
            upper = min(upper, region.upperBound)
        }
        return lower...upper
    }

    /// What the forward worker fills, in order (segment lock spec §3): the window, then, when every region fits in the
    /// window's room, the rest of the focus region (above the window first) and the other regions in play order; when
    /// they do not and playback goes on to the next region, its start. Playing, that start waits until the window
    /// reaches the region's end: until then each new frame of the window would cost a seek back from it. The start is
    /// cut to what the cache holds besides the window.
    private func fillOrderLocked() -> [ClosedRange<Int>] {
        let window = windowLocked()
        guard mode != .reversing, let i = focusRegionLocked() else { return [window] }
        let extended = regions.map(extendedLocked)
        // Ordinary viewing only needs its playback window. Eagerly filling distant scrub regions
        // competed with visible thumbnails: H.264 fixture/1 GiB/M4 Max, 212 cached frames + 3 seeks
        // before this change (see viewing timeline bench). Pausing still fills the scrub regions.
        if mode != .playing, extended.reduce(0, { $0 + $1.count }) <= roomLocked() {
            let own = extended[i]
            var order = [window]
            if window.upperBound < own.upperBound { order.append(window.upperBound + 1...own.upperBound) }
            if own.lowerBound < window.lowerBound { order.append(own.lowerBound...window.lowerBound - 1) }
            for k in 1..<extended.count { order.append(extended[(i + k) % extended.count]) }
            return order
        }
        guard advance == .next, mode != .playing || window.upperBound >= regions[i].upperBound else { return [window] }
        let spare = capacityLocked() - window.count
        guard spare > 0 else { return [window] }
        let next = extended[(i + 1) % extended.count]
        return [window, next.lowerBound...min(next.upperBound, next.lowerBound + playbackLookahead, next.lowerBound + spare - 1)]
    }

    /// Spec §3.3: after a jump the backward worker waits, so the file is read for the focus frame first.
    private func backwardSettledLocked() -> Bool {
        if mode == .reversing { return true }   // the first chunk is the frame on screen
        return now() - jumpedAt >= Self.jumpSettle && (clampedFocusLocked() != jumpFocus || cache.isResolved(clampedFocusLocked()))
    }

    /// Scrubbing backward past the cached run, the backward worker decodes the focus with the frames below it,
    /// together with the frames the steps passed over up to the run: the forward worker would seek to the same GOP
    /// and pre-roll it a second time. Returns those frames, or nil.
    private func backwardOwnedGapLocked() -> ClosedRange<Int>? {
        guard hlsSession == nil, mode == .paused, direction < 0, backwardSettledLocked() else { return nil }
        let f = clampedFocusLocked()
        guard !cache.isResolved(f) else { return nil }
        let limit = min(windowLocked().upperBound, f + Self.sequentialGap)
        var end = f
        while end < limit && !cache.isResolved(end + 1) { end += 1 }
        return f...end
    }

    private func nextForwardFrameLocked() -> Int? {
        let order = fillOrderLocked()
        let window = order[0]
        var n = clampedFocusLocked()
        if let gap = backwardOwnedGapLocked() { n = gap.upperBound + 1 }
        if mode == .reversing {
            // The focus comes with the backward worker's chunk. Above it only every frame is worth filling: while
            // frames are skipped each would cost the forward worker a seek and a keyframe pre-roll.
            guard reverseLevelLocked() == .all else { return nil }
            n += 1
        }
        while n <= window.upperBound {
            if !cache.isResolved(n) && backwardChunk?.contains(n) != true { return n }
            n += 1
        }
        for range in order.dropFirst() {
            guard let target = range.first(where: { !cache.isResolved($0) && backwardChunk?.contains($0) != true }) else {
                continue
            }
            // Over budget the cache evicts the frames farthest from the focus, which a far region's are: frames outside
            // the fill order (cached before the regions) make way, or it would be decoded again forever.
            let frameBytes = cache.averageFrameBytes ?? estimatedFrameBytes
            return cache.makeRoom(forBytes: frameBytes, keeping: order) ? target : nil
        }
        return nil
    }

    private func nextBackwardChunkLocked() -> (range: ClosedRange<Int>, level: ReverseLevel?)? {
        if mode == .reversing { return nextReverseChunkLocked() }
        guard hlsSession == nil, mode == .paused else { return nil }
        let f = clampedFocusLocked()
        guard backwardSettledLocked() else { return nil }
        let window = windowLocked()
        let end = backwardOwnedGapLocked()?.upperBound ?? (cache.resolvedRun(around: f)?.lowerBound ?? f) - 1
        guard end >= window.lowerBound else { return nil }
        let capacity = Double(framesInBudgetLocked())
        var maxChunk = max(1, Int(capacity * Self.chunkRatio))
        if direction < 0, lean < 0, !policy.isNetwork, index.isExact {
            maxChunk = max(maxChunk, min(Self.sequentialGap, Int(capacity * Self.pausedBackwardChunkRatio)))
        }
        let gopStart = index.isExact ? index.keyframe(atOrBefore: end) : end - maxChunk + 1
        return (max(gopStart, end - maxChunk + 1, window.lowerBound)...end, nil)
    }

    /// Reversing (spec §4): the chunk ending at the cursor, started only once all of it fits in the window below the
    /// focus, so a chunk is never cut short and its keyframe pre-roll paid for a few frames. Keyframes level: from the
    /// keyframe at or before the cursor, of which only the keyframe is kept.
    private func nextReverseChunkLocked() -> (range: ClosedRange<Int>, level: ReverseLevel?)? {
        let window = windowLocked()
        let maxChunk = max(1, Int(Double(framesInBudgetLocked()) * Self.chunkRatio))
        var end = min(reverseNext ?? clampedFocusLocked(), clampedFocusLocked())
        while end >= window.lowerBound && cache.isResolved(end) { end -= 1 }
        guard end >= window.lowerBound else { return nil }
        var level = reverseLevelLocked()
        if level == .keyframes && !index.isExact { level = .references }   // keyframes are not known yet
        let lower: Int
        if level == .keyframes {
            lower = index.keyframe(atOrBefore: end)
        } else {
            let gopStart = index.isExact ? index.keyframe(atOrBefore: end) : end - maxChunk + 1
            lower = max(gopStart, end - maxChunk + 1)
            guard lower >= window.lowerBound || window.lowerBound == 0 else { return nil }
        }
        reverseNext = lower - 1
        return (max(lower, 0)...end, level)
    }

    /// Where the next reversing chunk ends: at the cursor, unless decoding fell behind the focus; then `leadFrames`
    /// below the focus, the frames playback passes while the chunk decodes, so it is not behind again when it is done.
    static func reverseChunkEnd(cursor: Int?, focus: Int, leadFrames: Int) -> Int {
        min(cursor ?? focus, focus - leadFrames)
    }

    private func reverseLevelLocked() -> ReverseLevel {
        // A cold reverse position must get its exact frame before the clock can start.
        if hlsSession != nil { return .all }
        return fixedReverseLevel ?? level ?? ReverseLevel.initial(speedMagnitude: reverseSpeed)
    }

    /// After a reversing chunk, also one given up before its end: `covered` frames of video in `seconds`. The
    /// level's coverage and the chunk time are updated and the level chosen again; a chunk that got through nothing
    /// counts as a coverage of 0.
    /// `afterJump`: the chunk was given up for a jump, a turn or a new index; it says nothing about speed.
    func measured(_ chunk: ClosedRange<Int>, level: ReverseLevel, covered: Int, seconds: Double, afterJump: Bool = false) {
        guard seconds > 0, !afterJump else { return }
        condition.withLock {
            let sample = Double(covered) / seconds
            let previous = coverageLocked(level)
            coverage[level] = (previous.map { ($0 + sample) / 2 } ?? sample, now())
            chunkSeconds = chunkSeconds.map { ($0 + seconds) / 2 } ?? seconds
            guard mode == .reversing, fixedReverseLevel == nil else { return }
            self.level = ReverseLevel.next(current: reverseLevelLocked(), coverage: coverageLocked,
                                           needed: reverseSpeed * reverseFrameRate)
        }
    }

    private func coverageLocked(_ level: ReverseLevel) -> Double? {
        coverage[level].flatMap { now() - $0.at <= Self.measurementLifetime ? $0.value : nil }
    }

    /// The jump count, for telling a chunk given up for a jump from a slow one.
    private var reverseJumpsNow: Int { condition.withLock { reverseJumps } }

    private func chunkStillWanted(_ chunk: ClosedRange<Int>, version: Int) -> Bool {
        condition.withLock {
            running && (mode == .paused || mode == .reversing) && version == indexVersion && chunk.overlaps(windowLocked())
        }
    }

    private func recordPausedReversePreroll(_ seconds: Double, version: Int) {
        condition.withLock {
            guard running, version == indexVersion, pausedReverseInputAt != nil else { return }
            pausedReversePreroll = pausedReversePreroll.map { ($0 + seconds) / 2 } ?? seconds
        }
    }

    // MARK: Results

    private func store(_ frame: DecodedFrame, version: Int) {
        let stored = condition.withLock { () -> Bool in
            guard version == indexVersion else { return false }
            if !cache.contains(frame.number) {
                cache.insert(frame)
                if frame.number == clampedFocusLocked() { condition.broadcast() }
            }
            return true
        }
        if stored { onInsert?(frame.number) }
    }

    private func markUndecodable<S: Sequence>(_ numbers: S, version: Int) where S.Element == Int {
        let unavailable: Int? = condition.withLock {
            guard version == indexVersion else { return nil }
            let target = clampedFocusLocked()
            let wasUnresolved = !cache.isResolved(target)
            for n in numbers { cache.markUndecodable(n) }
            guard wasUnresolved && cache.isUndecodable(target) else { return nil }
            condition.broadcast()
            return target
        }
        if let unavailable { onFocusUnavailable?(unavailable) }
    }

    private func record(_ decoder: VideoDecoder) {
        condition.withLock {
            backend = decoder.backendKind
            codec = decoder.codecName
        }
    }

    private func record(_ failure: Error) {
        let first = condition.withLock { () -> Bool in
            defer { error = failure }
            return error == nil
        }
        if first { onError?(failure) }
    }

    private func reportPlaybackFailure(_ failure: Error, frames: ClosedRange<Int>, mode expectedMode: FillMode,
                                       version: Int) {
        guard let onPlaybackFailure, !(failure is CancellationError),
              (failure as? POSIXError)?.code != .ECANCELED,
              (failure as? FFmpegError)?.code != cff_error_eof() else { return }
        let notify = condition.withLock {
            guard running, version == indexVersion, mode == expectedMode,
                  playbackFailureVersion == nil, frames.overlaps(windowLocked()) else { return false }
            playbackFailureVersion = version
            return true
        }
        if notify { onPlaybackFailure() }
    }

    /// The main actor can receive the notification after a pause, seek or new index.
    func takePlaybackFailure() -> Bool {
        condition.withLock {
            defer { playbackFailureVersion = nil }
            return running && playbackFailureVersion == indexVersion && mode != .paused
        }
    }

    /// A worker's decoder and how it was made.
    private struct DecoderSlot {
        var decoder: VideoDecoder?
        var forward = true          // the forward worker's (always reads ahead) or the backward one's
        var version = -1            // index version the decoder uses
        var hardware = true         // made with this `preferHardware`
        var failures = 0            // consecutive creation failures…
        var failuresVersion = -1    // …counted for this index version
    }

    /// Returns a decoder that uses `index`, creating or re-indexing it as needed, or nil while
    /// creation keeps failing (retried after the next index change). A decoder of the other kind than
    /// `hardware` is replaced only when `mayReplace` (a replaced decoder starts over with a seek).
    private func prepare(_ slot: inout DecoderSlot, index currentIndex: FrameIndex, currentVersion: Int,
                         hardware: Bool, mayReplace: Bool = true) throws -> (VideoDecoder, reset: Bool)? {
        if slot.failuresVersion != currentVersion {
            slot.failures = 0
            slot.failuresVersion = currentVersion
        }
        if let existing = slot.decoder, mayReplace {
            if slot.hardware != hardware {
                slot.decoder = nil
                slot.failures = 0
            } else if existing.poolSurplus > condition.withLock({ poolSurplusLimitLocked() }) {
                slot.decoder = nil
                condition.withLock { poolReleaseCount += 1 }
            }
        }
        if condition.withLock({ (slot.forward ? hlsForwardRead : hlsBackwardRead)?.isCancelled == true }) {
            slot.decoder = nil
            slot.failures = 0
        }
        if let existing = slot.decoder, slot.version == currentVersion { return (existing, false) }
        if let existing = slot.decoder {
            existing.index = currentIndex
        } else {
            guard slot.failures < Self.maxCreationFailures else { return nil }
            condition.withLock { creationAttempts += 1 }
            do {
                let hlsRead: HLSReadInterrupt?
                if hlsSession != nil {
                    hlsRead = try condition.withLock {
                        guard running, currentVersion == indexVersion else { throw POSIXError(.ECANCELED) }
                        let flag = HLSReadInterrupt()
                        if slot.forward { hlsForwardRead = flag }
                        else { hlsBackwardRead = flag }
                        return flag
                    }
                } else {
                    hlsRead = nil
                }
                slot.decoder = try VideoDecoder(source: MediaSource(url: url, readCache: readCache,
                                                        readAhead: slot.forward || policy.sideReadAhead,
                                                        hlsSession: hlsSession, hlsRead: hlsRead, videoWorker: true),
                                                index: currentIndex,
                                                preferHardware: hardware, prefersPackedOutput: prefersPackedOutput)
                slot.decoder?.diagnosticRole = slot.forward ? "forward" : "reverse"
                slot.decoder?.reportsHTTPReadFailures = onPlaybackFailure != nil
                slot.hardware = hardware
                slot.failures = 0
            } catch {
                slot.failures += 1
                throw error
            }
        }
        slot.version = currentVersion
        return (slot.decoder!, true)
    }

    private func poolSurplusLimitLocked() -> Int {
        max(Self.minPoolSurplus, Int(Double(framesInBudgetLocked()) * Self.poolSurplusRatio))
    }

    /// The caller holds the condition. This method returns with it unlocked.
    private func rest(_ slot: inout DecoderSlot, until deadline: Date? = nil) {
        if slot.decoder?.watchPoolSurplus(over: poolSurplusLimitLocked(), notify: { [weak self] in self?.wakeWorkers() }) == true {
            poolReleaseCount += 1
            condition.unlock()
            slot.decoder = nil
            return
        }
        if let deadline { condition.wait(until: deadline) }
        else { condition.wait() }
        slot.decoder?.stopWatchingPoolSurplus()
        condition.unlock()
    }

    // MARK: Workers

    private func forwardLoop() {
        var slot = DecoderSlot()
        var lastDecoded: Int?
        var filledSinceWait = false
        while true {
            condition.lock()
            guard running else { condition.unlock(); return }
            if let request = keyframeRequest {
                keyframeRequest = nil
                filledSinceWait = true
                let currentIndex = index
                let version = indexVersion
                if hlsSession != nil { hlsForwardTarget = request.target }
                condition.unlock()
                lastDecoded = autoreleasepool { land(request, slot: &slot, index: currentIndex, version: version) }
                if hlsSession != nil { condition.withLock { hlsForwardTarget = nil } }
                continue
            }
            guard let target = nextForwardFrameLocked() else {
                if filledSinceWait { condition.broadcast() }
                filledSinceWait = false
                rest(&slot)
                continue
            }
            filledSinceWait = true
            let currentIndex = index
            let version = indexVersion
            let hardware = hardwarePreferred
            let local = !policy.isNetwork && hlsSession == nil
            let resetsLocalCursor = local && (slot.decoder == nil || slot.version != version)
            let gapRequiresSeek = lastDecoded.map { target <= $0 || target - $0 > Self.sequentialGap } ?? true
            let continuesGOP = gapRequiresSeek && local && !resetsLocalCursor && slot.hardware == hardware
                && mode == .paused && direction == 0 && regions.isEmpty && target == focus && currentIndex.isExact
                && lastDecoded.map {
                    $0 < target && currentIndex.keyframe(atOrBefore: $0) == currentIndex.keyframe(atOrBefore: target)
                } == true
            let wouldSeek = gapRequiresSeek && !continuesGOP
            // Keep a few already traversed frames on a cold paused landing, then publish
            // the target first. Never seek farther back to populate the neighborhood.
            var history = 0
            if mode == .paused, target == focus {
                if hlsSession != nil {
                    history = min(3, roomLocked() / 2)
                } else if local, index.isExact, gapRequiresSeek || resetsLocalCursor {
                    let wanted = currentLanding.map { max(0, target - $0.lowerBound) } ?? (roomLocked() / 2)
                    history = min(Self.localSeekHistory, wanted, target - windowLocked().lowerBound)
                }
            }
            let previewPreroll: ClosedRange<Int>?
            let previewStart = target - Self.sequentialGap
            if local, index.isExact, previewFocus == target, onPrerollPreview != nil,
               previewStart - index.keyframe(atOrBefore: target) >= Self.sequentialGap {
                // Four consecutive output pictures let normal decoder reordering release
                // one near the target while the remaining reference packets are decoded.
                previewPreroll = previewStart...previewStart + 3
                previewFocus = nil
            } else {
                previewPreroll = nil
            }
            if hlsSession != nil { hlsForwardTarget = target }
            let watchSeek = hlsSession == nil && (gapRequiresSeek || resetsLocalCursor)
            if watchSeek { forwardSeekTarget = target }
            let seekGeneration = forwardSeekGeneration
            condition.unlock()
            defer {
                if hlsSession != nil || watchSeek {
                    condition.withLock { hlsForwardTarget = nil; forwardSeekTarget = nil }
                }
            }

            // One autorelease pool per frame: objects the decoder leaves autoreleased hold its frames (IOSurfaces
            // of VTDecoderXPCService) until the pool drains, and this loop runs as long as the file is open.
            autoreleasepool {
                do {
                    // Switching decoders mid-GOP would decode it again from its keyframe: wait for a seek or a keyframe.
                    let mayReplace = wouldSeek || (currentIndex.isExact && currentIndex.isKeyframe(target))
                    guard let (d, reset) = try prepare(&slot, index: currentIndex, currentVersion: version,
                                                       hardware: hardware, mayReplace: mayReplace) else {
                        markUndecodable([target], version: version)   // no decoder: nothing to wait for
                        return
                    }
                    if reset { lastDecoded = nil }
                    let needsSeek = reset || wouldSeek
                    if needsSeek {
                        condition.withLock { forwardSeekCount += 1 }
                        try d.seek(toFrame: target)
                    } else if continuesGOP, PlaybackDiagnostics.enabled {
                        PlaybackDiagnostics.shared.record("continued_gop", 1, group: "decoder.forward.local")
                    }
                    let exactLanding = needsSeek || continuesGOP
                    // Catching up with a focus that moved ahead (fast scrubbing): frames it passed are not needed.
                    d.skipNonReference(before: exactLanding || hlsSession != nil ? nil : target)
                    record(d)
                    var preroll: [DecodedFrame] = []
                    let keepFrom = exactLanding && history > 0 ? max(0, target - history) : nil
                    // Let a shared range finish, then leave obsolete pre-roll at the next packet boundary.
                    let isObsolete: (() -> Bool)? = watchSeek ? {
                        self.condition.withLock {
                            !self.running || self.forwardSeekGeneration != seekGeneration || (local && self.indexVersion != version)
                        }
                    } : nil
                    var publishedPreview = false
                    guard let frame = try d.nextFrame(keepingPrerollFrom: keepFrom, previewPreroll: exactLanding ? previewPreroll : nil,
                                                      continuingTo: continuesGOP && !needsSeek ? target : nil,
                                                      isObsolete: isObsolete, onPreroll: { candidate in
                        if let keepFrom, candidate.number >= keepFrom {
                            if !preroll.contains(where: { $0.number == candidate.number }) { preroll.append(candidate) }
                        } else if !publishedPreview, self.condition.withLock({
                            self.running && self.indexVersion == version && self.mode == .paused && self.focus == target
                        }) {
                            publishedPreview = true
                            self.onPrerollPreview?(candidate, target)
                        }
                    }) else {
                        markUndecodable([target], version: version)   // past the real end of the stream
                        lastDecoded = nil
                        return
                    }
                    let expected = needsSeek ? target : max(lastDecoded! + 1, target)   // skipped frames are not missing
                    if frame.number > expected { markUndecodable(expected..<frame.number, version: version) }
                    store(frame, version: version)
                    if frame.number == target {
                        for candidate in preroll.reversed() { store(candidate, version: version) }
                    }
                    StartupTrace.markOnce("first frame decoded")
                    lastDecoded = frame.number
                } catch is CancellationError where watchSeek {
                    // The demuxer still owns a valid context. The next target starts with a seek and flush.
                    if PlaybackDiagnostics.enabled {
                        PlaybackDiagnostics.shared.record("superseded_preroll", 1, group: policy.isNetwork ? "decoder.forward.network" : "decoder.forward.local")
                    }
                    lastDecoded = nil
                } catch {
                    if condition.withLock({ running && version == indexVersion }) {
                        record(error)
                        if condition.withLock({ !watchSeek || forwardSeekGeneration == seekGeneration }) {
                            reportPlaybackFailure(error, frames: target...target, mode: .playing, version: version)
                        }
                        markUndecodable([target], version: version)
                    }
                    slot.decoder = nil
                    lastDecoded = nil
                }
            }
        }
    }

    /// Serves a keyframe request; returns the frame decoded (the forward worker continues from it).
    private func land(_ request: (id: Int, target: Int, from: Int, direction: Int), slot: inout DecoderSlot,
                      index currentIndex: FrameIndex, version: Int) -> Int? {
        var landed: Int?
        do {
            let hardware = condition.withLock { hardwarePreferred }
            if let (d, _) = try prepare(&slot, index: currentIndex, currentVersion: version, hardware: hardware) {
                try d.seekToKeyframe(toward: request.target, from: request.from, direction: request.direction)
                record(d)
                var frame = try d.nextFrame()
                if hlsSession != nil, request.direction < 0, let number = frame?.number, number >= request.from {
                    frame = try d.previousHLSKeyframe(before: request.from)
                }
                if let frame {
                    store(frame, version: version)
                    landed = frame.number
                }
            }
        } catch {
            if condition.withLock({ running && version == indexVersion }) { record(error) }
            slot.decoder = nil
        }
        if let landed { moveFocusToLanding(landed, from: request.target, version: version) }
        onLanded?(request.id, landed ?? request.from)
        return landed
    }

    /// The player moves the focus to the landing too, but only once the main thread gets to it; until then the
    /// forward worker would decode from the stale target, seeking a whole GOP away (spec §2.3). A newer request
    /// or focus wins.
    private func moveFocusToLanding(_ landed: Int, from target: Int, version: Int) {
        condition.withLock {
            guard running, version == indexVersion, keyframeRequest == nil, focus == target else { return }
            focus = landed
            jumpFocus = landed
            cache.setFocus(landed, backShare: backShareLocked())
            condition.broadcast()
        }
    }

    private func backwardLoop() {
        var slot = DecoderSlot(forward: false)
        while true {
            condition.lock()
            guard running else { condition.unlock(); return }
            guard let (chunk, level) = nextBackwardChunkLocked() else {
                let remaining = Self.jumpSettle - (now() - jumpedAt)
                let deadline = hlsSession == nil && mode == .paused && remaining > 0
                    ? Date().addingTimeInterval(remaining) : nil
                rest(&slot, until: deadline)
                continue
            }
            let currentIndex = index
            let version = indexVersion
            let hardware = hardwarePreferred   // every chunk starts with a seek
            let jumps = reverseJumps
            let watchPreroll = !policy.isNetwork && hlsSession == nil
            let measuresPreroll = watchPreroll && level == nil && pausedReverseInputAt != nil
            backwardChunk = chunk
            condition.unlock()
            let isObsolete: (() -> Bool)? = watchPreroll ? {
                !self.chunkStillWanted(chunk, version: version)
            } : nil
            defer {
                let resumePreview = condition.withLock {
                    backwardChunk = nil
                    condition.broadcast()
                    defer { previewWaitingForChunk = false }
                    return running && previewWaitingForChunk
                }
                if resumePreview { onColdPreviewMayResume?() }
            }

            autoreleasepool {   // per chunk and per frame, as in `forwardLoop`
                let started = now()
                var covered = 0
                do {
                    guard let (d, _) = try prepare(&slot, index: currentIndex, currentVersion: version, hardware: hardware) else {
                        markUndecodable(chunk, version: version)
                        return
                    }
                    if level == .keyframes {
                        // Only the keyframe; the frames above it are skipped, not missing.
                        d.skipNonReference(before: nil)
                        try d.seek(toFrame: chunk.lowerBound)
                        record(d)
                        if let frame = try autoreleasepool(invoking: {
                            try d.nextFrame(keepingPrerollFrom: nil, isObsolete: isObsolete) { _ in }
                        }), frame.number == chunk.lowerBound {
                            store(frame, version: version)
                            covered = chunk.count
                        } else {
                            markUndecodable([chunk.lowerBound], version: version)
                        }
                    } else {
                        // References level: frames nothing refers to are not decoded and not missing either.
                        let skipping = level == .references
                        d.skipNonReference(before: skipping ? chunk.upperBound + 1 : nil)
                        try d.seek(toFrame: chunk.lowerBound)
                        record(d)
                        var expected = chunk.lowerBound
                        var completed = true
                        while expected <= chunk.upperBound {
                            guard let frame = try autoreleasepool(invoking: {
                                try d.nextFrame(keepingPrerollFrom: nil, isObsolete: isObsolete) { _ in }
                            }),
                                  frame.number <= chunk.upperBound else { break }
                            if measuresPreroll, covered == 0 { recordPausedReversePreroll(now() - started, version: version) }
                            if frame.number > expected && !skipping { markUndecodable(expected..<frame.number, version: version) }
                            store(frame, version: version)
                            expected = max(expected, frame.number + 1)
                            covered = expected - chunk.lowerBound
                            if !chunkStillWanted(chunk, version: version) {
                                completed = false
                                break
                            }
                        }
                        if completed && expected <= chunk.upperBound && !skipping {
                            markUndecodable(expected...chunk.upperBound, version: version)
                        }
                        if completed { covered = chunk.count }
                    }
                    if let level {
                        measured(chunk, level: level, covered: covered, seconds: now() - started,
                                 afterJump: reverseJumpsNow != jumps)
                    }
                } catch is CancellationError where watchPreroll {
                    if let level, condition.withLock({
                        running && mode == .reversing && indexVersion == version && reverseJumps == jumps
                    }) {
                        // A chunk outrun at the same speed is a coverage sample, even when its first frame was late.
                        measured(chunk, level: level, covered: covered, seconds: now() - started)
                    }
                    if PlaybackDiagnostics.enabled {
                        PlaybackDiagnostics.shared.record("superseded_preroll", 1, group: "decoder.reverse.local")
                    }
                } catch {
                    if condition.withLock({ running && version == indexVersion }) {
                        record(error)
                        reportPlaybackFailure(error, frames: chunk, mode: .reversing, version: version)
                        markUndecodable([chunk.upperBound], version: version)
                    }
                    slot.decoder = nil
                }
            }
        }
    }
}
