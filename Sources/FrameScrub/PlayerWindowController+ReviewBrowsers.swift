import AppKit
import FrameScrubCore

extension PlayerWindowController {
    /// Browser surfaces share the same video area. Install constraints once per window.
    func mountBrowser(_ view: NSView, in host: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        insertReviewOverlay(view, in: host)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: visibleArea.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: visibleArea.trailingAnchor),
            view.topAnchor.constraint(equalTo: visibleArea.topAnchor),
            view.bottomAnchor.constraint(equalTo: visibleArea.bottomAnchor)
        ])
    }

    func focusBrowser(_ view: NSView) {
        window?.makeFirstResponder(view)
        refreshHighlightsWork()
        showCursorAfterScrub()
        stopViewingCursorHide()
        updatePrecisionWheel()
    }

    func openSceneAtlas() {
        highlightsPopover?.performClose(nil)
        if let message = highlightsUnavailable { showMessage(message); return }
        guard highlights?.review == nil else { showMessage("Exit the review to open Scene Atlas"); return }
        guard !directorChecking, !directorReturning, director?.hasManualPreparation != true,
              let host = window?.contentView, let source = makeHighlightsPreviewSource(),
              let visit = startHighlightsVisit() else { return }
        closeLivingGrid()
        activityAnalysis?.suspend()
        let atlas = reviews.atlas ?? SceneAtlasView(frame: visibleArea.frame)
        if reviews.atlas == nil {
            reviews.atlas = atlas
            mountBrowser(atlas, in: host)
            atlas.onSelect = { [weak self] sample in self?.selectHighlightPicture(pts: sample.pts) }
            atlas.onCancel = { [weak self] in self?.leaveHighlights() }
        }
        atlas.open(source: source, duration: core.durationSeconds, at: visit.seconds,
                   allowWork: allowsHighlightsPictures)
        focusBrowser(atlas)
    }

    func closeSceneAtlas() { sceneAtlas?.close() }
}
