import AppKit
import FrameScrubCore

extension PlayerWindowController {
    /// A Mosaic browses the two original files. A published review keeps its own time axis.
    func openCameraMosaic() {
        highlightsPopover?.performClose(nil)
        if let message = highlightsUnavailable { showMessage(message); return }
        guard permitsDirectorDiscovery else { showMessage("Open a camera file directly to compare angles"); return }
        guard highlights?.review == nil else { showMessage("Exit the review to compare cameras"); return }
        guard !directorChecking, !directorReturning, highlightsLanding == nil, cameraMosaic == nil else { return }
        guard let director else { discoverCameras(.mosaic); return }
        guard !director.hasManualPreparation, let url = core.url, let host = window?.contentView,
              let current = director.group.index(of: url), let primary = makeHighlightsPreviewSource(),
              let visit = startHighlightsVisit() else { return }
        closeLivingGrid()
        activityAnalysis?.suspend()
        let other = 1 - current
        let alternate = director.group.cameras[other].url
        let source = CameraMosaicSource(group: director.group, current: current, duration: core.durationSeconds,
            identity: visit.source, primary: primary, expectedVersion: director.knownVersion(of: other),
            open: { [core] cancellation in core.preparation(for: alternate, cancellation: cancellation) })
        let view = reviews.mosaic ?? CameraMosaicView(frame: visibleArea.frame)
        if reviews.mosaic == nil {
            reviews.mosaic = view
            mountBrowser(view, in: host)
        }
        view.onCancel = { [weak self] in self?.leaveHighlights() }
        view.onAlternateVersion = { [weak director] in director?.rememberMosaicVersion($0, camera: other) }
        view.onSelect = { [weak self, weak view] camera, sample in
            guard let self, let view, cameraMosaic === view, highlights === visit else { return }
            if camera == current {
                selectHighlightPicture(pts: sample.pts)
            } else {
                commitMosaicAngle(camera, sample: sample, visit: visit, view: view)
            }
        }
        view.open(source: source, at: visit.seconds, allowWork: allowsHighlightsPictures)
        focusBrowser(view)
    }

    /// Keep the original open until the *pictured* timestamp has been verified in the other file.
    /// A failed or cancelled comparison must not change the director's automatic/manual selection.
    private func commitMosaicAngle(_ camera: Int, sample: GridPreviewSample,
                                   visit: HighlightsSession, view: CameraMosaicView) {
        guard let director, !director.hasManualPreparation, director.knownVersion(of: camera) != nil else { return }
        visit.previousCameraMode = director.mode
        view.setWorkAllowed(false)
        view.setIssue("Opening \(director.group.cameras[camera].name)…")
        director.prepareManual(camera: camera, at: sample.seconds, player: core) { [weak self, weak view, weak director] result in
            guard let self, let view, let director, self.director === director, cameraMosaic === view,
                  highlights === visit, core.sourceIdentity == visit.source, !showsHome else {
                (try? result.get())?.prepared.discard()
                return
            }
            switch result {
            case let .success(angle) where angle.frame.pts == sample.pts:
                visit.previousCameraMode = nil
                closeCameraMosaic()
                installCamera(angle, bounds: 0..<angle.duration)
                leaveHighlights(frame: angle.frame.number)
                return
            case let .success(angle):
                angle.prepared.discard()
                cancelMosaicLanding()
                view.setIssue("The pictured frame is no longer available")
            case let .failure(error):
                cancelMosaicLanding()
                view.setIssue(error.localizedDescription)
            }
        }
    }

    func cancelMosaicLanding() {
        guard let visit = highlights, let mode = visit.previousCameraMode else { return }
        visit.previousCameraMode = nil
        director?.cancelPending()
        director?.setMode(mode)
        cameraMosaic?.setWorkAllowed(allowsHighlightsPictures)
    }

    func closeCameraMosaic() {
        guard let view = cameraMosaic else { return }
        view.close()
        view.onSelect = nil
        view.onCancel = nil
        view.onAlternateVersion = nil
        cancelMosaicLanding()
    }
}
