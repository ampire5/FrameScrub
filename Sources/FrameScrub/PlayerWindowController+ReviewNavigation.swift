import AppKit
import FrameScrubCore

extension PlayerWindowController {
    func moveHighlights(_ review: HighlightsSession.Review, request: VirtualCutPlayback.Request,
                                angle: DirectorSession.Destination? = nil) {
        guard highlights?.review === review, review.playback.pending == request, let index = angle?.index ?? core.index else {
            angle?.prepared.discard()
            return
        }
        review.finished = false
        let slot = request.location.spanIndex
        let span = review.plan.spans[slot]
        let next = review.plan.spans.indices.contains(slot + 1) ? review.plan.spans[slot + 1].range : nil
        let last = index.frameNumber(before: span.end)
        let floor = index.frameNumber(forSeconds: span.start)
        let first = index.seconds(forFrame: floor) < span.start ? min(last, floor + 1) : floor
        let frame = angle?.frame.number
            ?? max(first, min(last, index.frameNumber(forSeconds: request.location.sourceTime)))
        _ = review.conveyor?.request(spanIndex: slot, sourceSeconds: index.seconds(forFrame: frame))
        reviews.cancelMove()
        core.pause()
        director?.cancelPending()
        if let angle { installCamera(angle, bounds: span.range) }
        core.setReviewBounds(span.range, next: next)
        reviews.awaitPicture(request, frame: frame)
        setPendingTimelinePicture(nil)
        setPendingTimelinePicture(frame)
        core.seekReviewFrame(frame)
        if core.cache.isUndecodable(frame) {
            setPendingTimelinePicture(nil)
            finishReviewMove(review, request: request, shown: false)
        } else if core.displayedFrame == frame, let lastFrame, lastFrame.number == frame {
            videoView.show(lastFrame, playing: false)
        }
        if review.presentation == .grid { openLivingGrid() }
        updateHighlightsStatus()
    }

    func finishReviewMove(_ review: HighlightsSession.Review, request: VirtualCutPlayback.Request, shown: Bool) {
        guard highlights?.review === review, reviewLanding?.request == request else { return }
        reviews.cancelMove()
        if shown {
            guard review.playback.opened(request) else { return }
            if let lastFrame, let index = core.index {
                review.lastPictureTime = index.seconds(forPTS: lastFrame.pts)
                review.playback.update(sourceTime: review.lastPictureTime)
            }
            let span = request.location.spanIndex
            if let target = review.conveyor?.pending {
                if review.conveyor?.confirm(target, shownSeconds: review.lastPictureTime) != true {
                    review.conveyor?.cancel()
                }
            }
            if review.conveyor == nil {
                review.conveyor = ConveyorState(plan: review.plan, spanIndex: span, sourceSeconds: review.lastPictureTime)
            }
            if review.playback.wantsPlayback, review.presentation != .grid,
               window?.occlusionState.contains(.visible) == true {
                core.playAfterReviewLanding()
            }
        } else {
            guard review.playback.failed(request) else { return }
            review.conveyor?.cancel()
            if highlights?.instantReplay != nil {
                showMessage("Replay frame unavailable")
                leaveHighlights()
                return
            }
            showMessage("Fragment unavailable. Press Space to retry or → to skip.", duration: 5)
        }
        updateHighlightsStatus()
        updateConveyor()
        prepareNextCamera()
    }

    func advanceHighlights(_ review: HighlightsSession.Review, direction: Int, boundary: Bool = false) {
        if highlights?.instantReplay != nil {
            if boundary { leaveHighlights() }
            return
        }
        let current = review.playback.pending?.location.spanIndex ?? review.playback.failure?.location.spanIndex
            ?? review.playback.activeSpan ?? 0
        let next = current + direction
        if review.plan.spans.indices.contains(next),
           let request = review.playback.seek(review.plan.timeline.spans[next].cutStart,
                                              playing: review.playback.wantsPlayback) {
            let angle = boundary ? core.sourceIdentity.flatMap {
                director?.takeBoundary(review.plan.spans[next].range, source: $0)
            } : nil
            moveHighlights(review, request: request, angle: angle)
        } else if boundary {
            review.playback.wantsPlayback = false
            review.finished = true
            updateHighlightsStatus()
        }
    }

    func toggleHighlightsPlayback() {
        guard let visit = highlights else { return }
        guard let review = visit.review, review.presentation != .grid else {
            visit.gridMotionPaused.toggle()
            if visit.gridMotionPaused { livingGrid?.setWorkAllowed(false) }
            else { refreshHighlightsWork(); livingGrid?.replayWave() }
            return
        }
        if review.finished, let request = review.playback.seek(0, playing: true) {
            moveHighlights(review, request: request)
        } else if review.playback.failure != nil {
            review.playback.wantsPlayback = true
            if let request = review.playback.retry() { moveHighlights(review, request: request) }
        } else {
            review.playback.wantsPlayback.toggle()
            if review.playback.wantsPlayback {
                if review.playback.pending == nil { core.playAfterReviewLanding() }
            } else {
                core.pause()
            }
            updateHighlightsStatus()
        }
    }

    func selectHighlightPicture(pts: Int64) {
        guard let index = core.index else { return }
        let frame = index.frameNumber(forPTS: pts)
        guard index.pts(forFrame: frame) == pts else {
            showMessage("The preview frame is no longer in the source index")
            return
        }
        leaveHighlights(frame: frame)
    }

    func leaveHighlights(frame chosen: Int? = nil, watchesOriginal: Bool = false) {
        guard let visit = highlights, let index = core.index else {
            discardHighlights()
            return
        }
        // A transport click during a temporary replay also returns to entry.
        let chosen = visit.instantReplay == nil ? chosen : nil
        let watchesOriginal = visit.instantReplay == nil && watchesOriginal
        if visit.instantReplay != nil {
            clearReplayNotice(visit)
            if directorReturning { return }
            if directorChecking { closeDirector() }
            if let mode = visit.previousCameraMode {
                director?.setMode(mode)
            }
            visit.instantReplay = .returning
            visit.review?.playback.wantsPlayback = false
            updateHighlightsStatus()
        }
        if chosen == nil, visit.source != core.sourceIdentity {
            restoreEntryCamera(visit)
            return
        }
        if directorChecking { closeDirector() }
        else { cameras.cancelPreparation() }
        let frame = chosen ?? index.nearestFrameNumber(forPTS: visit.picture.pts)
        closeCameraMosaic()
        closeSceneAtlas()
        reviews.returnToPlayer(frame: frame, plays: watchesOriginal || !visit.transport.wasPaused)
        core.pause()
        core.setReviewBounds(nil)
        highlightsPopover?.performClose(nil)
        updateHighlightsStatus()
        updateConveyor()
        closeLivingGrid()
        core.setReviewTransport(visit.transport, forwardAtNormalSpeed: watchesOriginal)
        if chosen != nil, visit.source != core.sourceIdentity { commitReviewCamera() }
        if window?.makeFirstResponder(visit.responder) != true || visit.responder == nil { focusVideo() }
        updatePrecisionWheel()
        if visit.instantReplay != nil, core.sourceIdentity == visit.source {
            if visit.restoreActivityRail { setActivityVisible(true) }
            if visit.restoreActivityAnalysis { prepareActivity()?.automaticallyExpands = true }
        }
        setPendingTimelinePicture(nil)
        setPendingTimelinePicture(frame)
        core.seekReviewFrame(frame)
        if core.displayedFrame == frame, let lastFrame, lastFrame.number == frame {
            videoView.show(lastFrame, playing: false)
        }
    }

    func completeHighlightsLanding(shown: Bool, reportsFailure: Bool = true) {
        guard let landing = highlightsLanding else { return }
        reviews.reset()
        if !shown, let lastFrame, let index = core.index {
            core.seekReviewFrame(index.nearestFrameNumber(forPTS: lastFrame.pts))
        }
        core.isHighlightReview = false
        if shown {
            if landing.plays, window?.occlusionState.contains(.visible) == true { core.playAfterReviewLanding() }
        } else if reportsFailure {
            showMessage("The review frame could not be displayed")
        }
        activityAnalysis?.resumeIfPossible()
        refreshRestingPlaybackControls()
        updateTransport()
    }

    func reviewDidDisplay(_ frame: DecodedFrame) {
        if let review = highlights?.review, review.playback.pending == nil, !review.finished, let index = core.index,
           let span = review.playback.activeSpan {
            let seconds = index.seconds(forPTS: frame.pts)
            if review.plan.spans[span].range.contains(seconds) {
                review.lastPictureTime = seconds
                review.playback.update(sourceTime: seconds)
                updateHighlightsStatus()
                if let conveyorView, !conveyorView.isHidden,
                   review.conveyor?.show(spanIndex: span, sourceSeconds: seconds) == true,
                   let state = review.conveyor {
                    conveyorView.show(state: state, programSeconds: review.playback.position)
                }
            }
        }
        if director?.mode == .automatic { prepareNextCamera() }
        if highlights != nil { refreshHighlightsWork(); refreshConveyorWork() }
        activityAnalysis?.resumeIfPossible()
    }
}
