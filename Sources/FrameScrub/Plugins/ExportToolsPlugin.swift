#if !FRAMESCRUB_NO_EXPORT_TOOLS
import AppKit
import FrameScrubCore
import SwiftUI

/// The timeline prompt is reusable. Only one modal draft may own a window
/// at a time. Invalidate the draft before ending its sheet, so a delayed
/// SwiftUI action or AppKit completion cannot affect a subsequent draft.
@MainActor final class ExportToolsPlugin: ExportTools {
    private enum Draft {
        case frames(ExportSheetView.Review)
        case clips(ClipSheetView.Choice)
    }

    private unowned let player: any ExportToolsHost
    private let preferences: PreferencesStore
    private var core: PlayerCore { player.core }
    private var sheet: (panel: NSWindow, draft: Draft)?
    private var promptView: ExportRangePrompt?
    private var promptWidth: NSLayoutConstraint?

    init(player: any ExportToolsHost, preferences: PreferencesStore) {
        self.player = player
        self.preferences = preferences
    }

    func exportRange() {
        if core.isExporting {
            core.cancelRangeExport()
        } else if core.loopA == nil || core.loopB == nil {
            showRangePrompt()
        } else {
            showExportSheet()
        }
    }

    func saveClip() {
        // With a single mark and no inversion all choices produce the same file.
        guard let summary = core.clipSummary(), core.config.clipConfirm,
              summary.segments > 1 || core.config.clipMode == .inverted else {
            core.perform(.saveClip)
            return
        }
        showClipSheet(summary)
    }

    private func present(_ draft: Draft, content: some View, in window: NSWindow) {
        guard sheet == nil, window.attachedSheet == nil else { return }
        let panel = NSWindow(contentViewController: NSHostingController(rootView: content))
        panel.styleMask = [.titled]
        sheet = (panel, draft)
        window.beginSheet(panel) { [weak self, weak panel] _ in
            guard let self, let panel, sheet?.panel === panel else { return }
            invalidateDraft()
        }
    }

    private func invalidateDraft() {
        if case let .frames(review) = sheet?.draft { review.cancelCount() }
        sheet = nil
    }

    func closeSheet() {
        guard let panel = sheet?.panel else { return }
        invalidateDraft()
        panel.sheetParent?.endSheet(panel)
    }

    func closeClipSheet() {
        if case .clips = sheet?.draft { closeSheet() }
    }

    func dismiss() {
        dismissRangePrompt()
        closeSheet()
    }

    func deactivate() {
        dismiss()
        promptView?.removeFromSuperview()
        promptView = nil
        promptWidth = nil
    }

    func indexChanged() {
        switch sheet?.draft {
        case let .clips(choice):
            guard let summary = core.clipSummary() else { closeSheet(); return }
            choice.update(summary)
        case .frames: refreshExportSheet(indexChanged: true)
        case nil: break
        }
    }

    func rangeChanged() {
        refreshRangePrompt()
        if case let .frames(review) = sheet?.draft {
            let frames = review.summary.frames
            if core.loopA != frames.lowerBound || core.loopB != frames.upperBound { refreshExportSheet() }
        }
    }

    var promptFrame: NSRect? { visiblePrompt?.frame }

    private var visiblePrompt: ExportRangePrompt? {
        guard let promptView, !promptView.isHidden else { return nil }
        return promptView
    }

    /// The standard 336 pt prompt needs 88 pt and 8 pt of clearance on both sides.
    func layoutPrompt(heightAboveTimeline: CGFloat) -> Bool {
        let compact = visiblePrompt != nil && heightAboveTimeline < 104
        promptView?.setCompact(compact)
        let width: CGFloat = compact ? 208 : 336
        if promptWidth?.constant != width { promptWidth?.constant = width }
        return compact
    }

    func showRangePrompt() {
        guard let hud = player.exportPromptAnchor, let window = player.window, sheet == nil, window.attachedSheet == nil,
              let container = window.contentView else { return }
        guard core.index != nil else { player.showMessage("Open a video to export frames", duration: 1.5); return }
        if promptView == nil {
            let seekBar = player.seekBar, visibleArea = player.visibleArea
            let prompt = ExportRangePrompt(onSetPoint: { [weak self] in
                self?.player.setExportPoint()
            }, onReview: { [weak self] in self?.showExportSheet() },
               onDismiss: { [weak self] in self?.dismissRangePrompt() })
            prompt.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(prompt, positioned: .above, relativeTo: hud)
            let width = prompt.widthAnchor.constraint(equalToConstant: 336)
            width.priority = .defaultHigh
            promptWidth = width
            let timeline = prompt.bottomAnchor.constraint(equalTo: seekBar.topAnchor, constant: -8)
            timeline.priority = .defaultHigh
            NSLayoutConstraint.activate([
                prompt.leadingAnchor.constraint(equalTo: seekBar.leadingAnchor),
                prompt.trailingAnchor.constraint(lessThanOrEqualTo: seekBar.trailingAnchor),
                prompt.topAnchor.constraint(greaterThanOrEqualTo: visibleArea.topAnchor, constant: 8),
                prompt.bottomAnchor.constraint(lessThanOrEqualTo: visibleArea.bottomAnchor, constant: -8),
                width, timeline,
            ])
            promptView = prompt
        }
        promptView?.isHidden = false
        refreshRangePrompt()
        player.exportPromptVisibilityChanged(true)
    }

    private func refreshRangePrompt() {
        guard let promptView = visiblePrompt, let index = core.index else { return }
        if let start = core.loopA {
            promptView.update(core.loopB == nil ? .end(seconds: index.seconds(forFrame: start)) : .review)
        } else {
            promptView.update(.start)
        }
    }

    func dismissRangePrompt() {
        guard let promptView = visiblePrompt else { return }
        promptView.isHidden = true
        player.exportPromptVisibilityChanged(false)
        if let responder = player.window?.firstResponder as? NSView, responder.isDescendant(of: promptView) {
            player.focusVideo()
        }
    }

    func handleRangeKey(_ event: NSEvent) -> Bool {
        guard let promptView = visiblePrompt, let window = player.window, window.attachedSheet == nil,
              let responder = window.firstResponder as? NSView,
              responder === player.videoView || responder.isDescendant(of: player.seekBar) || responder.isDescendant(of: promptView),
              event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return false }
        switch event.keyCode {
        case 53:
            if !event.isARepeat { dismissRangePrompt() }
        case 36, 76:
            if let button = responder as? NSButton {
                guard button.isDescendant(of: promptView) else { return false }
                if !event.isARepeat { button.performClick(nil) }
            } else if !event.isARepeat {
                promptView.performPrimary()
            }
        default: return false
        }
        return true
    }

    private func exportSummary() -> ExportSheetView.Summary? {
        guard let a = core.loopA, let b = core.loopB, let index = core.index,
              let destination = core.frameExportDestination else { return nil }
        return .init(frames: a...b, index: index, destination: destination,
                     viewPixelSize: player.captureVRView(seconds: core.currentSeconds)?.pixelSize,
                     screenPixelSize: core.screenPixelSize)
    }

    private func showExportSheet() {
        guard let window = player.window, sheet == nil, window.attachedSheet == nil, let summary = exportSummary(),
              let source = player.uprightVideoSize else { return }
        dismissRangePrompt()
        let config = core.config
        let review = ExportSheetView.Review(summary)
        let view = ExportSheetView(
            review: review, source: source, screen: core.screenPixelSize,
            hdr: (player.lastFrame?.dynamicRange ?? .sdr) != .sdr && summary.destination.format != .jpeg,
            upscaler: config.saveUpscaler,
            onStart: { [weak self, weak review] selection, size, filters, sourcePicture in
                guard let self, let review, case let .frames(active) = sheet?.draft, active === review else { return }
                let view = player.captureVRView(seconds: core.currentSeconds)
                let orientation = player.exportCameraOrientation()
                closeSheet()
                do {
                    try preferences.update(["export-mode", "export-every", "export-fps", "export-scale", "export-sharp", "export-skip-blurry",
                                            "export-sharp-threshold", "export-skip-duplicates", "export-duplicate-change"]) {
                        switch selection {
                        case .all: $0.exportMode = .all
                        case let .every(n): $0.exportMode = .every; $0.exportEvery = n
                        case let .perSecond(f): $0.exportMode = .fps; $0.exportFPS = f
                        }
                        $0.exportScale = size
                        $0.exportSharp = filters.sharpest
                        $0.exportSkipBlurry = filters.skipBlurry
                        $0.exportSharpThreshold = filters.blurryThreshold
                        $0.exportSkipDuplicates = filters.skipDuplicates
                        $0.exportDuplicateChange = filters.duplicateChange
                    }
                } catch { player.showMessage("Cannot save settings: \(error)", duration: 4) }
                core.startExport(selection: selection, view: view, sourcePicture: sourcePicture,
                                 cameraOrientation: orientation)
            },
            onCancel: { [weak self, weak review] in
                guard let self, let review, case let .frames(active) = sheet?.draft, active === review else { return }
                closeSheet()
            },
            mode: { switch config.exportMode { case .all: return .all; case .every: return .every; case .fps: return .perSecond } }(),
            every: config.exportEvery, fps: config.exportFPS, size: config.exportScale,
            filters: .init(sharpest: config.exportSharp, skipBlurry: config.exportSkipBlurry, blurryThreshold: config.exportSharpThreshold,
                           skipDuplicates: config.exportSkipDuplicates, duplicateChange: config.exportDuplicateChange))
        present(.frames(review), content: view, in: window)
    }

    func refreshExportSheet(indexChanged: Bool = false) {
        guard case let .frames(review) = sheet?.draft else { return }
        guard let summary = exportSummary() else { closeSheet(); return }
        review.update(summary, indexChanged: indexChanged)
    }

    /// `c` with marks: how to save them (cut marks spec §4.1); the choice is remembered as `clip-mode`.
    private func showClipSheet(_ summary: ClipSummary) {
        guard let window = player.window, sheet == nil, window.attachedSheet == nil else { return }
        let choice = ClipSheetView.Choice(summary: summary, selected: core.config.clipMode)
        let view = ClipSheetView(choice: choice, onSave: { [weak self] mode in
            guard let self, case let .clips(active) = sheet?.draft, active === choice else { return }
            closeSheet()
            if mode != core.config.clipMode {
                do { try preferences.update(["clip-mode"]) { $0.clipMode = mode } } catch {
                    player.showMessage("Cannot save settings: \(error)", duration: 4)
                }
            }
            core.saveMarks(mode)
        }, onCancel: { [weak self] in
            guard let self, case let .clips(active) = sheet?.draft, active === choice else { return }
            closeSheet()
        })
        present(.clips(choice), content: view, in: window)
    }
}
#endif
