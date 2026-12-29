import AppKit
import FrameScrubCore

extension PlayerWindowController {
    private static let replayNotice = "Preparing replay…"

    func clearReplayNotice(_ visit: HighlightsSession) {
        guard let task = visit.replayMessage else { return }
        task.cancel()
        visit.replayMessage = nil
        hideMessage(ifShowing: Self.replayNotice)
    }

    func instantReplay() {
        highlightsPopover?.performClose(nil)
        if let message = highlightsUnavailable { showMessage(message); return }
        guard permitsDirectorDiscovery else { showMessage("Open a camera file directly to replay another angle"); return }
        guard highlights == nil else { showMessage("Exit Highlights before starting a replay"); return }
        guard !directorChecking, !directorReturning, highlightsLanding == nil,
              director?.hasManualPreparation != true else { return }
        // Capture the picture before the folder read, even when playback is running.
        guard let visit = startHighlightsVisit() else { return }
        visit.restoreActivityRail = showsActivity
        visit.restoreActivityAnalysis = activityAnalysis?.automaticallyExpands == true
        visit.instantReplay = .preparing
        activityAnalysis?.suspend()
        guard InstantReplay(endingAt: visit.seconds) != nil else {
            showMessage("Move past the first frame to replay another angle")
            leaveHighlights()
            return
        }
        visit.replayMessage = Task { [weak self, weak visit] in
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            guard let self, let visit, visit === highlights, visit.instantReplay == .preparing else { return }
            showMessage(Self.replayNotice)
        }
        if director == nil { discoverCameras(.replay) }
        else { prepareInstantReplay() }
    }

    func prepareInstantReplay() {
        guard let visit = highlights, visit.instantReplay == .preparing else { return }
        guard let director, let url = core.url, let current = director.group.index(of: url),
              let replay = InstantReplay(endingAt: visit.seconds) else {
            leaveHighlights()
            return
        }
        let other = 1 - current
        visit.previousCameraMode = director.mode
        visit.replayCamera = director.group.cameras[other].name
        director.prepareManual(camera: other, at: replay.range.lowerBound, bounds: replay.range,
                               player: core) { [weak self, weak director] result in
            guard let self, let director, self.director === director, highlights === visit,
                  visit.instantReplay == .preparing, core.sourceIdentity == visit.source, !showsHome else {
                (try? result.get())?.prepared.discard()
                return
            }
            clearReplayNotice(visit)
            switch result {
            case let .failure(error):
                showMessage(error.localizedDescription)
                leaveHighlights()
            case let .success(angle):
                let source = VirtualCutSource(kind: .file, locator: angle.identity.path, version: angle.version)
                guard let plan = replay.plan(source: source, duration: angle.duration, firstPicture: angle.seconds) else {
                    angle.prepared.discard()
                    showMessage(DirectorMedia.Failure.noCoverage.localizedDescription)
                    leaveHighlights()
                    return
                }
                let review = HighlightsSession.Review(plan: plan, range: replay.range, presentation: .video)
                guard let request = review.playback.seek(0, playing: true) else {
                    angle.prepared.discard()
                    leaveHighlights()
                    return
                }
                visit.review = review
                visit.instantReplay = .playing
                core.setReviewTransport(nil, forwardAtNormalSpeed: true)
                moveHighlights(review, request: request, angle: angle)
            }
        }
    }

    // Cancel I/O when hidden. The return requires a visible, confirmed frame,
    // so finish it only when the window is available again.
    func suspendInstantReplay() {
        guard let visit = highlights, visit.instantReplay != nil else { return }
        clearReplayNotice(visit)
        visit.instantReplay = .suspended
        if directorChecking { closeDirector() }
        cameras.cancelPreparation()
        reviews.cancelMove()
    }

    func resumeInstantReplayIfNeeded() {
        if highlights?.instantReplay == .suspended { leaveHighlights() }
    }
}
