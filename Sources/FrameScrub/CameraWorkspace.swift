import AppKit
import FrameScrubCore

/// Camera discovery shares the window's folder read. A navigation request always runs first.
/// Closing the source invalidates both an outstanding callback and any prepared destination.
@MainActor final class CameraWorkspace {
    private enum Phase { case idle, discovering, ready, returning }
    private var phase: Phase = .idle
    private var waiting: (() -> Void)?
    private(set) var session: DirectorSession?
    var checking: Bool { phase == .discovering }
    var returning: Bool { phase == .returning }

    func discover(waitingForFolder: Bool, completion: @escaping () -> Void) {
        guard phase == .idle else { return }
        phase = .discovering
        if waitingForFolder { waiting = completion }
        else { completion() }
    }

    func folderReady() {
        let completion = waiting
        waiting = nil
        completion?()
    }

    func found(_ group: CameraGroup) -> DirectorSession {
        let pair = DirectorSession(group: group)
        session = pair
        return pair
    }

    func ready() { phase = session == nil ? .idle : .ready }
    func beginReturn() { phase = .returning }

    func cancelPreparation() {
        session?.cancelPending()
        if returning { ready() }
    }

    func close() {
        waiting = nil
        session?.cancelPending()
        session = nil
        phase = .idle
    }
}

extension PlayerWindowController {
    func switchCamera() {
        if let message = highlightsUnavailable { showMessage(message); return }
        guard permitsDirectorDiscovery else { showMessage("Open a camera file directly to switch cameras"); return }
        guard !directorChecking, !directorReturning, highlightsLanding == nil,
              highlights?.review?.playback.pending == nil else { return }
        if let director, let url = core.url, let current = director.group.index(of: url) {
            selectCamera(.camera(director.hasManualPreparation ? current : 1 - current))
        } else {
            discoverCameras(.switchAngle)
        }
    }

    enum CameraIntent { case verify, switchAngle, mosaic, replay }

    func discoverCameras(_ intent: CameraIntent = .verify) {
        guard director == nil, !directorChecking, permitsDirectorDiscovery, highlightsUnavailable == nil,
              let url = core.url, let identity = core.sourceIdentity else { return }
        if intent != .verify, intent != .replay { showMessage("Finding paired camera…") }
        whenDirectorFolderRead { [weak self] in
            guard let self, directorChecking else { return }
            guard core.sourceIdentity == identity, !showsHome else {
                cameras.close()
                return
            }
            guard let listing = folderListing, listing.folder == folder(of: url),
                  let group = CameraGroup(current: url, candidates: listing.entries.map(\.url)),
                  let current = group.index(of: url) else {
                cameras.ready()
                updateHighlightsControls()
                showMessage("No unambiguous pair in this folder")
                if intent == .replay { leaveHighlights() }
                return
            }
            let session = cameras.found(group)
            let other = 1 - current
            if intent != .verify {
                cameras.ready()
                if intent == .mosaic { openCameraMosaic() }
                else if intent == .replay { prepareInstantReplay() }
                else { selectCamera(.camera(other)) }
                return
            }
            session.prepareManual(camera: other, at: 0, player: core) { [weak self, weak session] result in
                guard let self, let session, director === session else {
                    (try? result.get())?.prepared.discard()
                    return
                }
                guard core.sourceIdentity == identity, !showsHome else {
                    (try? result.get())?.prepared.discard()
                    cameras.close()
                    return
                }
                cameras.ready()
                switch result {
                case let .success(angle):
                    angle.prepared.discard()
                    session.setMode(.off)
                case let .failure(error):
                    cameras.close()
                    showMessage(error.localizedDescription)
                }
                updateHighlightsControls()
            }
        }
        updateHighlightsControls()
    }

    func selectCamera(_ selection: HighlightsControls.CameraSelection) {
        guard let director, !directorChecking, !directorReturning, let identity = core.sourceIdentity,
              let url = core.url else { return }
        let interrupted = director.hasManualPreparation
        switch selection {
        case .off:
            director.setMode(.off)
            if interrupted { resumeAfterCameraCancellation() }
        case .automatic:
            director.setMode(.automatic)
            if interrupted { resumeAfterCameraCancellation() }
            prepareNextCamera()
        case let .camera(camera):
            director.setMode(.pinned(camera))
            if director.group.index(of: url) != camera { prepareManualCamera(camera, from: identity, director: director) }
            else if interrupted { resumeAfterCameraCancellation() }
        }
        updateHighlightsControls()
    }

    private func resumeAfterCameraCancellation() {
        guard let visit = highlights else { return }
        if let review = visit.review {
            if review.presentation != .grid, review.playback.wantsPlayback, review.playback.pending == nil,
               window?.occlusionState.contains(.visible) == true {
                core.playAfterReviewLanding()
            }
        } else if livingGrid?.isHidden != false {
            leaveHighlights()
        }
    }

    private func prepareManualCamera(_ camera: Int, from identity: MediaFileIdentity, director: DirectorSession) {
        highlightsPopover?.performClose(nil)
        guard let visit = startHighlightsVisit() else { return }
        let review = visit.review
        if review?.playback.pending != nil { return }
        let span = review?.playback.activeSpan.flatMap { review?.plan.spans[$0] }
        let time = review?.lastPictureTime ?? visit.seconds
        core.pause()
        director.prepareManual(camera: camera, at: time, bounds: span?.range,
                               requiredCoverageEnd: review?.plan.spans.last?.end, retainDeparture: review == nil && core.canRetainInactiveMedia,
                               player: core) { [weak self, weak director] result in
            guard let self, let director, self.director === director, highlights === visit,
                  core.sourceIdentity == identity, !showsHome else {
                (try? result.get())?.prepared.discard()
                return
            }
            switch result {
            case let .success(angle):
                if let review, let request = review.playback.seek(review.playback.position, playing: review.playback.wantsPlayback) {
                    moveHighlights(review, request: request, angle: angle)
                } else {
                    if review == nil, visit.source == identity, core.canRetainInactiveMedia { director.rememberDeparture(visit) }
                    installCamera(angle, bounds: 0..<angle.duration)
                    leaveHighlights(frame: angle.frame.number)
                }
                showMessage(director.group.cameras[camera].name)
            case let .failure(error):
                if let url = core.url, let current = director.group.index(of: url) {
                    director.setMode(.pinned(current))
                    updateHighlightsControls()
                }
                showMessage(error.localizedDescription)
                if review == nil { leaveHighlights() }
                else if review?.playback.wantsPlayback == true, review?.presentation != .grid,
                        window?.occlusionState.contains(.visible) == true {
                    core.playAfterReviewLanding()
                }
            }
        }
        showMessage("Preparing camera…")
    }

    func prepareNextCamera() {
        guard let director, director.mode == .automatic, let review = highlights?.review,
              review.playback.wantsPlayback, review.playback.pending == nil, !review.finished,
              review.presentation != .grid, window?.occlusionState.contains(.visible) == true,
              let span = review.playback.activeSpan, review.plan.spans.indices.contains(span + 1) else { return }
        director.prepareBoundary(review.plan.spans[span + 1].range,
                                 requiredCoverageEnd: review.plan.spans.last?.end, player: core)
    }

    func installCamera(_ angle: DirectorSession.Destination, bounds: Range<Double>) {
        let transport = core.reviewTransport
        core.pause()
        closeActivity()
        prepareReviewCameraOpen()
        let url = angle.prepared.url
        finishOpen(url, angle.prepared, facts: url, fallbackPosition: nil, landing: LinkTarget(time: angle.seconds, paused: true),
                   virtualBounds: bounds, virtualIndex: angle.index)
        core.isHighlightReview = true
        core.setReviewTransport(transport)
        core.cache.insert(angle.frame)
        videoView.geometry = core.displayGeometry
    }

    func restoreEntryCamera(_ visit: HighlightsSession) {
        guard !directorReturning, let director,
              let camera = director.group.index(of: URL(fileURLWithPath: visit.source.path)) else { return }
        cameras.beginReturn()
        core.pause()
        reviews.cancelMove()
        setPendingTimelinePicture(nil)
        director.prepareReturn(camera: camera, visit: visit, player: core) { [weak self, weak director] result in
            guard let self, let director, self.director === director, highlights === visit, !showsHome else {
                (try? result.get())?.prepared.discard()
                return
            }
            cameras.ready()
            switch result {
            case let .success(angle):
                installCamera(angle, bounds: 0..<angle.duration)
                leaveHighlights()
            case let .failure(error):
                if visit.instantReplay != nil { visit.instantReplay = nil; updateHighlightsStatus() }
                showMessage(error.localizedDescription + " Watch from Here to stay on this camera.", duration: 5)
            }
        }
    }

    func closeDirector() { cameras.close() }
}
