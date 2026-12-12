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
        let view = mosaicOverlay ?? CameraMosaicView(frame: visibleArea.frame)
        if mosaicOverlay == nil {
            mosaicOverlay = view
            view.translatesAutoresizingMaskIntoConstraints = false
            insertReviewOverlay(view, in: host)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: visibleArea.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: visibleArea.trailingAnchor),
                view.topAnchor.constraint(equalTo: visibleArea.topAnchor),
                view.bottomAnchor.constraint(equalTo: visibleArea.bottomAnchor)
            ])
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
        window?.makeFirstResponder(view)
        showCursorAfterScrub()
        stopViewingCursorHide()
        updatePrecisionWheel()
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

extension PlayerWindowController {
    func measureCameraMosaic(window: NSWindow) async {
        guard let entry = core.sourceIdentity, let index = core.index else { exit(EXIT_FAILURE) }
        let frame = index.frameNumber(forSeconds: 7.6)
        core.seekReviewFrame(frame)
        let settled = await HighlightsBench.wait { core.displayedFrame == frame }
        HighlightsBench.require(settled, "initial mosaic frame")
        focusVideo()
        let start = HighlightsBench.now
        pressHighlightsShortcut("M", keyCode: 46, in: window)
        let paired = await HighlightsBench.wait(15) { cameraMosaic?.selectedSample != nil }
        guard paired, let grid = cameraMosaic else {
            HighlightsBench.require(false, cameraMosaic?.benchState ?? "no paired mosaic")
            return
        }
        let first = HighlightsBench.now - start
        let current = grid.selectedCamera
        let other = 1 - current
        let initialTime = grid.selectedTime
        let ready = await HighlightsBench.wait(12) {
            grid.readyTileCount >= 4 && (grid.motionTransitions > 0 || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        }
        HighlightsBench.require(ready, grid.benchState)
        print(String(format: "mosaic first_ms=%.1f elapsed_ms=%.1f ", first * 1000, (HighlightsBench.now-start)*1000) + grid.benchState)
        await HighlightsBench.screenshot("mosaic", window: window)
        grid.select(camera: other)
        HighlightsBench.require(grid.selectedTime == initialTime && grid.selectedSample != nil, "camera selection changed column")
        grid.setComparing(true)
        await HighlightsBench.screenshot("mosaic-compare", window: window)
        grid.setComparing(false)
        grid.move(by: 1)
        grid.move(by: -1)
        grid.move(by: 1)
        let updated = await HighlightsBench.wait { grid.selectedSample != nil && grid.selectedTime > initialTime }
        HighlightsBench.require(updated, grid.benchState)
        window.setContentSize(NSSize(width: 520, height: 380))
        window.contentView?.layoutSubtreeIfNeeded()
        let narrow = await HighlightsBench.wait { grid.readyTileCount >= 6 }
        HighlightsBench.require(narrow, grid.benchState)
        await HighlightsBench.screenshot("mosaic-small", window: window)
        grid.confirmSelected()
        guard let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\u{1B}",
            charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53) else { exit(EXIT_FAILURE) }
        window.sendEvent(escape)
        let canceled = await HighlightsBench.wait { highlightsLanding == nil && highlights == nil }
        HighlightsBench.require(canceled && cameraMosaic == nil && core.sourceIdentity == entry &&
                                core.position == frame && core.isPaused, "cancel restored wrong source or frame")
        window.setContentSize(NSSize(width: 960, height: 640))
        let cpu = StartupTrace.threadCPU()
        openCameraMosaic()
        window.contentView?.layoutSubtreeIfNeeded()
        print(String(format: "mosaic return_cpu_ms=%.3f", StartupTrace.threadCPU() - cpu))
        guard let second = cameraMosaic, second === grid else { exit(EXIT_FAILURE) }
        second.select(camera: other)
        let loaded = await HighlightsBench.wait(12) { second.selectedSample != nil }
        guard loaded, let selected = second.selectedSample else {
            HighlightsBench.require(false, second.benchState)
            return
        }
        second.confirmSelected()
        let landed = await HighlightsBench.wait(12) {
            self.cameraMosaic == nil && self.highlightsLanding == nil && self.core.sourceIdentity != entry
        }
        HighlightsBench.require(landed && core.isPaused && lastFrame?.pts == selected.pts,
                                "selection did not land on the pictured PTS: \(second.benchState)")
        print("mosaic verified cancellation, short window and alternate PTS \(selected.pts)")
    }
}
