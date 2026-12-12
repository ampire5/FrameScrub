import Foundation
import FrameScrubCore

/// Owns the authored cut while the player owns at most one active media session.
@MainActor final class VirtualCutSession {
    final class Warm {
        let source: VirtualCutSource
        let span: Int
        let cancellation = OpenCancellation()
        var prepared: PreparedOpen?
        var preparationStarted = false
        var preview: PreviewProvider?
        var previewRequested = false
        var landingFrame: DecodedFrame?
        var url: URL?
        var origin: FileOrigin?

        init(source: VirtualCutSource, span: Int) {
            self.source = source
            self.span = span
        }
    }

    let key: String
    let cut: VirtualCut
    var playback: VirtualCutPlayback
    private(set) var openingSource: VirtualCutSource?
    private var openTicket: UUID?
    var loadedSource: VirtualCutSource?
    var direction = 1
    private var scrubOpen: DispatchWorkItem?
    private(set) var deferredScrub: VirtualCutPlayback.Request?
    var warm: Warm?
    var warmedForSpan: Int?
    var filmSamples: [Double: [Double]] = [:]
    var waitingForFirstPicture = false
    var awaitingPicture: VirtualCutPlayback.Request?
    var retryPictureAfterIndex: VirtualCutPlayback.Request?
    private var indexes: [(source: VirtualCutSource, index: FrameIndex)] = []

    /// Home pauses the debounce but keeps its destination for the return gesture.
    func suspend() {
        playback.wantsPlayback = false
        waitingForFirstPicture = false
        scrubOpen?.cancel()
        scrubOpen = nil
        stopWarming()
    }

    /// The editor may retain this session. Old opens must stay invalid even if
    /// that same instance later becomes active again.
    func stop() {
        resetMove()
        cancelOpen()
        stopWarming()
    }

    func resetMove() {
        scrubOpen?.cancel()
        scrubOpen = nil
        deferredScrub = nil
        awaitingPicture = nil
        retryPictureAfterIndex = nil
    }

    func deferScrub(_ request: VirtualCutPlayback.Request, flush: @escaping @MainActor () -> Void) {
        resetMove()
        deferredScrub = request
        let work = DispatchWorkItem { [weak self] in
            guard self?.deferredScrub == request else { return }
            flush()
        }
        scrubOpen = work
        // A 12 ms cross-join burst opened once per pulse on the 4K SMB bench.
        // Allow two 60 Hz frame periods. Pointer-up flushes immediately.
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(33), execute: work)
    }

    func beginOpen(_ source: VirtualCutSource) -> UUID {
        let ticket = UUID()
        openingSource = source
        openTicket = ticket
        return ticket
    }

    func target(for ticket: UUID) -> VirtualCutPlayback.Request? {
        guard openTicket == ticket, let target = playback.pending,
              playback.timeline.spans[target.location.spanIndex].source == openingSource else { return nil }
        return target
    }

    @discardableResult func cancelOpen() -> Bool {
        guard openingSource != nil else { return false }
        openingSource = nil
        openTicket = nil
        return true
    }

    func rememberIndex(_ index: FrameIndex, for source: VirtualCutSource) {
        guard index.isExact else { return }
        indexes.removeAll { $0.source == source }
        indexes.append((source, index))
        // At most four sources and about 8 MiB of timestamps and keyframe offsets per cut.
        while indexes.count > 4 ||
                indexes.reduce(0, { $0 + $1.index.frameCount + $1.index.keyframes.count }) > 1_048_576 {
            indexes.removeFirst()
        }
    }

    func reusedIndex(for source: VirtualCutSource) -> FrameIndex? {
        guard let offset = indexes.firstIndex(where: { $0.source == source }) else { return nil }
        let item = indexes.remove(at: offset)
        indexes.append(item)
        return item.index
    }

    func stopWarming() {
        warm?.preview?.stop()
        warm?.cancellation.cancel()
        warm?.prepared?.discard()
        warm = nil
    }

    init(key: String, cut: VirtualCut, timeline: VirtualCutTimeline) {
        self.key = key
        self.cut = cut
        playback = VirtualCutPlayback(timeline: timeline)
    }
}
