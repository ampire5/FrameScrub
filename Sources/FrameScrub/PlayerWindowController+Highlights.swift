import AppKit
import FrameScrubCore
import HomeScreenKit

extension PlayerWindowController {
    // MARK: Highlights

    var highlightsUnavailable: String? {
        guard !showsHome, hasOriginalHighlightsSource, !core.isWebStream, !videoView.vrActive,
              core.sourceIdentity != nil, core.readCache != nil, core.info?.url.isFileURL == true else {
            return "Highlights requires an open 2D video file"
        }
        guard !core.segmentsLocked, !core.playMarksOnly, core.loopSeconds == nil, !core.isExporting else {
            return "Highlights is unavailable while a playback range or export is active"
        }
        guard core.index?.isExact == true, lastFrame != nil else {
            return "Wait for the exact frame index"
        }
        return nil
    }

    func startHighlightsVisit() -> HighlightsSession? {
        if let message = highlightsUnavailable { showMessage(message); return nil }
        if let highlights { return highlights }
        guard highlightsLanding == nil, let source = core.sourceIdentity, let index = core.index,
              let window, let lastFrame else { return nil }
        parkHighlightsInput()
        let visit = HighlightsSession(source: source, index: index, picture: lastFrame,
            seconds: index.seconds(forPTS: lastFrame.pts), transport: core.reviewTransport,
            responder: window.firstResponder)
        reviews.begin(visit)
        core.isHighlightReview = true
        core.pause()
        return visit
    }

    func openHighlightsControls() {
        guard !showsHome, let host = window?.contentView else { return }
        if highlightsPopover?.isShown == true {
            highlightsPopover?.performClose(nil)
            return
        }
        let panel = highlightsControls ?? HighlightsControls()
        let popover = highlightsPopover ?? NSPopover()
        if highlightsPopover == nil {
            popover.behavior = .transient
            popover.contentViewController = panel
            panel.onDraftChanged = { [weak self] draft in
                self?.highlightsDraft = draft
                self?.updateHighlightsControls()
            }
            panel.onAction = { [weak self] action in self?.runHighlightsAction(action) }
            highlightsControls = panel
            highlightsPopover = popover
        }
        // Restore measured windows for Flow even when the activity rail is hidden.
        if highlightsUnavailable == nil { _ = prepareActivity() }
        updateHighlightsControls()
        let anchor = seekBar.transport.highlightsAnchor
        if seekBar.playbackVisible, seekBar.alphaValue > 0.1, livingGrid?.isHidden != false, !anchor.isHidden {
            popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
        } else {
            let top = NSRect(x: host.bounds.midX - 10, y: host.bounds.maxY - 43, width: 20, height: 20)
            popover.show(relativeTo: top, of: host, preferredEdge: .minY)
        }
    }

    private var highlightsRange: Range<Double> {
        highlights?.review?.range ?? livingGrid?.visibleSourceRange ?? 0..<max(0, core.durationSeconds)
    }

    private func proposedHighlights(_ draft: HighlightsControls.Configuration, range: Range<Double>) throws -> HighlightPlan {
        guard let identity = core.sourceIdentity, let index = core.index else { throw PulsePlanner.Failure.noPictures }
        let source = VirtualCutSource(kind: .file, locator: identity.path,
            version: "\(identity.device):\(identity.inode):\(identity.size):\(identity.modifiedSeconds):\(identity.modifiedNanoseconds)")
        let duration = core.durationSeconds
        if draft.program == .pulse, draft.sampling == .interval {
            return try PulsePlanner.interval(source: source, duration: duration, spacing: draft.spacing,
                                             length: draft.length, range: range, index: index)
        }
        let activity = activitySource == identity ? activityAnalysis?.map : nil
        guard draft.program == .flow, let activity, !activity.peaks.isEmpty else {
            return try PulsePlanner.budget(source: source, duration: duration, target: draft.budgetSeconds,
                                           preferredLength: draft.length, range: range, index: index)
        }
        let baseline = try PulsePlanner.budget(source: source, duration: duration, target: draft.budgetSeconds,
                                              preferredLength: draft.length, range: range)
        let plan = FlowPlanner.plan(baseline: baseline, activity: activity, within: range)
        guard let snapped = plan.snapped(to: index, within: range) else { throw PulsePlanner.Failure.noPictures }
        return snapped
    }

    func updateHighlightsControls() {
        guard let panel = highlightsControls else { return }
        var status = HighlightsControls.Status()
        let range = highlightsRange
        status.problem = highlightsUnavailable
        if status.problem == nil {
            status.sourceDuration = core.durationSeconds
            status.selectedDuration = range.upperBound - range.lowerBound
            do {
                let plan = try proposedHighlights(highlightsDraft, range: range)
                status.estimate = .init(count: plan.spans.count, duration: plan.duration)
            } catch {
                status.problem = error.localizedDescription
            }
        }
        status.heatmapEnabled = showsActivity
        status.autoAnalyze = activityAnalysis?.automaticallyExpands == true
        status.analysisCoverage = activitySource == nil ? nil : activityAnalysis?.map.coverage(in: range)
        status.canAnalyzeMore = highlightsUnavailable == nil
        status.isReviewing = highlights?.review != nil
        status.canReplay = highlights == nil && director?.hasManualPreparation != true
        if directorChecking {
            status.director = .checking
        } else if let director {
            let selection: HighlightsControls.CameraSelection = switch director.mode {
            case .off: .off
            case .automatic: .automatic
            case let .pinned(camera): .camera(camera)
            }
            status.director = .ready(cameras: director.group.cameras.map(\.name), selection: selection)
        } else if highlightsUnavailable == nil, permitsDirectorDiscovery {
            status.director = .discoverable
        }
        panel.update(configuration: highlightsDraft, status: status)
    }

    func runHighlightsAction(_ action: HighlightsControls.Action) {
        switch action {
        case let .start(draft):
            highlightsPopover?.performClose(nil)
            startHighlightsProgram(draft)
        case .openGrid:
            highlightsPopover?.performClose(nil)
            if let review = highlights?.review { setHighlightsPresentation(.grid, review: review) }
            else if livingGrid?.isHidden != false { openLivingGrid() }
        case let .choosePresentation(presentation):
            if let review = highlights?.review { setHighlightsPresentation(presentation, review: review) }
        case let .setHeatmap(enabled):
            setActivityVisible(enabled)
        case .analyzeMore:
            prepareActivity()?.expand()
            updateHighlightsControls()
        case let .autoAnalyze(enabled):
            prepareActivity()?.automaticallyExpands = enabled
            updateHighlightsControls()
        case .instantReplay: instantReplay()
        case .openAtlas: openSceneAtlas()
        case .openMosaic: openCameraMosaic()
        case .discoverCameras: discoverCameras()
        case let .chooseCamera(selection): selectCamera(selection)
        }
    }

    func startHighlightsProgram(_ draft: HighlightsControls.Configuration) {
        let area = highlightsRange
        guard let visit = startHighlightsVisit() else { return }
        do {
            var plan = try proposedHighlights(draft, range: area)
            var startTime = 0.0
            var plays = true
            if let previous = visit.review, let active = previous.playback.activeSpan, !previous.finished {
                let prefix = Array(previous.plan.spans.prefix(active + 1))
                let end = prefix[active].end
                var extended = prefix
                if end < area.upperBound, prefix.count < VirtualCutTimeline.maximumRanges {
                    let suffix = try proposedHighlights(draft, range: end..<area.upperBound)
                    for span in suffix.spans.prefix(VirtualCutTimeline.maximumRanges - prefix.count) {
                        if let appended = HighlightSpan(id: (prefix.last?.id ?? 0) + extended.count - prefix.count + 1,
                                                       start: span.start, end: span.end, eventTime: span.eventTime) {
                            extended.append(appended)
                        }
                    }
                }
                if let replacement = HighlightPlan(source: plan.source, duration: plan.sourceDuration, spans: extended) {
                    plan = replacement
                    startTime = replacement.programTime(spanIndex: active, sourceTime: previous.lastPictureTime) ?? 0
                    plays = previous.playback.wantsPlayback
                }
            }
            let review = HighlightsSession.Review(plan: plan, range: area, presentation: draft.presentation)
            visit.review = review
            core.pause()
            core.setReviewTransport(nil, forwardAtNormalSpeed: true)
            activityAnalysis?.suspend()
            if draft.presentation != .grid { closeLivingGrid(); focusVideo() }
            if let request = review.playback.seek(startTime, playing: plays) { moveHighlights(review, request: request) }
            updateHighlightsControls()
        } catch {
            showMessage(error.localizedDescription)
            if visit.review == nil, livingGrid?.isHidden != false { leaveHighlights() }
        }
    }

    func setHighlightsPresentation(_ presentation: HighlightsControls.Presentation, review: HighlightsSession.Review) {
        guard review.presentation != presentation else { return }
        review.presentation = presentation
        if presentation == .grid {
            core.pause()
            highlightsPopover?.performClose(nil)
            openLivingGrid()
        } else {
            closeLivingGrid()
            if review.playback.wantsPlayback, review.playback.activeSpan != nil,
               review.playback.pending == nil, !review.finished, core.isPaused {
                core.playAfterReviewLanding()
            }
        }
        updateHighlightsStatus()
        updateConveyor()
    }

    func updateHighlightsStatus() {
        guard let review = highlights?.review, review.presentation != .grid, let host = window?.contentView else {
            highlightsStatusBar?.isHidden = true
            return
        }
        let bar: HighlightsStatusBar
        if let highlightsStatusBar {
            bar = highlightsStatusBar
        } else {
            bar = HighlightsStatusBar(frame: .zero)
            bar.translatesAutoresizingMaskIntoConstraints = false
            insertReviewOverlay(bar, in: host)
            let center = bar.centerXAnchor.constraint(equalTo: visibleArea.centerXAnchor)
            center.priority = .defaultHigh
            NSLayoutConstraint.activate([
                center, bar.topAnchor.constraint(equalTo: visibleArea.topAnchor, constant: 39),
                bar.leadingAnchor.constraint(greaterThanOrEqualTo: visibleArea.leadingAnchor, constant: 8),
                bar.trailingAnchor.constraint(lessThanOrEqualTo: visibleArea.trailingAnchor, constant: -8)
            ])
            bar.onSettings = { [weak self] in self?.openHighlightsControls() }
            bar.onWatch = { [weak self] in self?.watchFromHighlights() }
            bar.onClose = { [weak self] in self?.leaveHighlights() }
            highlightsStatusBar = bar
        }
        bar.isHidden = false
        let progress = review.finished ? review.plan.duration : review.playback.position
        let span = review.playback.activeSpan.map { $0 + 1 } ?? 0
        let note: String? = highlights?.instantReplay == .returning ? "Returning" :
            review.finished ? "Complete" : review.playback.failure != nil ? "Unavailable"
            : reviewLanding != nil ? "Preparing" : core.isPaused ? "Paused" : nil
        bar.update(seconds: review.lastPictureTime, remaining: review.plan.duration - progress,
                   span: span, count: review.plan.spans.count, note: note,
                   replayCamera: highlights?.instantReplay == nil ? nil : highlights?.replayCamera)
    }

    func watchFromHighlights(seconds: Double? = nil, withContext: Bool = true) {
        guard let visit = highlights, let index = core.index else { return }
        let time = seconds ?? visit.review?.lastPictureTime ?? visit.seconds
        let frame = index.frameNumber(forSeconds: max(0, time - (withContext ? 2 : 0)))
        leaveHighlights(frame: frame, watchesOriginal: true)
    }

    func makeHighlightsPreviewSource() -> GridPreviewSource? {
        guard let index = core.index, let cache = core.readCache, let info = core.info else { return nil }
        return GridPreviewSource(url: info.url, index: index, rotationClockwise: info.rotationClockwise,
            sampleAspect: info.sampleAspect, readCache: cache, policy: core.networkPolicy,
            imagePool: seekPreviewPool, frameCache: core.cache, shouldYield: core.previewShouldYield)
    }

    func updateConveyor() {
        guard let review = highlights?.review, review.presentation == .conveyor,
              let host = window?.contentView, let source = makeHighlightsPreviewSource() else {
            if let conveyorView, !conveyorView.isHidden {
                conveyorView.close()
                if let slotVideoRect, let visibleVideoRect { slotsLaidOut(video: slotVideoRect, visible: visibleVideoRect) }
            }
            return
        }
        let view: ConveyorView
        if let conveyorView {
            view = conveyorView
        } else {
            view = ConveyorView(frame: .zero)
            view.centerControlsVisible = false
            view.translatesAutoresizingMaskIntoConstraints = false
            host.addSubview(view, positioned: .below, relativeTo: seekBar)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: visibleArea.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: visibleArea.trailingAnchor),
                view.topAnchor.constraint(equalTo: visibleArea.topAnchor),
                view.bottomAnchor.constraint(equalTo: visibleArea.bottomAnchor)
            ])
            view.onStep = { [weak self] direction in
                guard let self, let review = highlights?.review else { return }
                advanceHighlights(review, direction: direction)
            }
            view.onChoose = { [weak self] span in
                guard let self, let review = highlights?.review, review.plan.spans.indices.contains(span),
                      let request = review.playback.seek(review.plan.timeline.spans[span].cutStart,
                                                        playing: review.playback.wantsPlayback) else { return }
                moveHighlights(review, request: request)
            }
            view.onWatch = { [weak self] in self?.watchFromHighlights() }
            reviews.conveyor = view
        }
        let wasHidden = view.isHidden
        view.open(source: source)
        if wasHidden, let slotVideoRect, let visibleVideoRect { slotsLaidOut(video: slotVideoRect, visible: visibleVideoRect) }
        refreshConveyorWork()
        if let state = review.conveyor {
            view.show(state: state, programSeconds: review.finished ? review.plan.duration : review.playback.position)
        }
    }

    func refreshConveyorWork() {
        guard let conveyorView, !conveyorView.isHidden else { return }
        let visible = allowsHighlightsPictures
        conveyorView.setWorkAllowed(visible && core.allowsBackgroundPreview)
        if visible { conveyorView.resumeWorkIfNeeded() }
    }

    func prepareLivingGrid() -> LivingGridView? {
        if let livingGrid { return livingGrid }
        guard let host = window?.contentView else { return nil }
        let grid = LivingGridView(frame: .zero)
        grid.acceptsPointerPreview = !measuresHighlightsInVisibleWindow
        grid.isHidden = true
        mountBrowser(grid, in: host)
        grid.onSelect = { [weak self, weak grid] sample in
            guard let self else { return }
            if sheetReturnTab != nil, let rect = grid?.selectedPictureRect {
                flyPicture(sample.image, card: rect, opening: true)
            }
            selectHighlightPicture(pts: sample.pts)
        }
        grid.onCancel = { [weak self] in
            guard let self else { return }
            if let tab = sheetReturnTab { showHome(tab: tab) }
            else { leaveHighlights() }
        }
        grid.onRootPinch = { [weak self] in
            if self?.sheetReturnTab != nil { self?.returnFromSheet() }
        }
        grid.onHighlights = { [weak self] in self?.openHighlightsControls() }
        reviews.grid = grid
        return grid
    }

    func openLivingGrid() {
        guard let visit = startHighlightsVisit(), let grid = prepareLivingGrid(), let source = makeHighlightsPreviewSource() else {
            if let message = highlightsUnavailable { showMessage(message) }
            return
        }
        let review = visit.review
        let planned = review?.plan.spans.map { LivingGridLayout.Span(id: $0.id, range: $0.range) }
        let time = review?.playback.pending?.location.sourceTime ?? review?.lastPictureTime ?? visit.seconds
        let visible = allowsHighlightsPictures
        placeTopOverlays()
        grid.open(source: source, duration: core.durationSeconds, at: time, spans: planned,
                  allowWork: visible)
        focusBrowser(grid)
    }

    func refreshHighlightsWork() {
        reviews.refreshBrowser(visible: allowsHighlightsPictures, switchingCamera: director?.hasManualPreparation == true)
    }

    var allowsHighlightsPictures: Bool {
        guard let window, window.isVisible, !window.isMiniaturized,
              window.occlusionState.contains(.visible) else { return false }
        return window.isKeyWindow || measuresHighlightsInVisibleWindow
    }

    func prepareActivity() -> ActivityAnalysis? {
        guard let source = core.sourceIdentity, let info = core.info, let readCache = core.readCache,
              info.url.isFileURL, hasOriginalHighlightsSource, !videoView.vrActive else { return nil }
        if let activityAnalysis, activitySource == source { return activityAnalysis }
        let analysis = activityAnalysis ?? ActivityAnalysis()
        analysis.canWork = { [weak self] in
            guard let self else { return false }
            return !isTerminating && !showsHome && core.isPaused && !core.isExporting
                && core.allowsBackgroundPreview && reviewLanding == nil && highlightsLanding == nil && !reviews.browsing && highlights?.instantReplay == nil
                && window?.isMiniaturized == false && window?.occlusionState.contains(.visible) == true
        }
        analysis.onUpdate = { [weak self] map in
            guard let self else { return }
            activityRail?.map = map
            if highlightsPopover?.isShown == true { updateHighlightsControls() }
        }
        analysis.onFailure = { [weak self] in self?.showMessage("Some activity samples were unavailable") }
        analysis.configure(url: info.url, cache: readCache, duration: core.durationSeconds, identity: source,
                           policy: core.networkPolicy, shouldYield: core.previewShouldYield)
        activityAnalysis = analysis
        activitySource = source
        return analysis
    }

    func setActivityVisible(_ enabled: Bool) {
        guard enabled != showsActivity else { return }
        if enabled {
            guard let analysis = prepareActivity() else {
                showMessage("Activity requires an open 2D video file")
                return
            }
            let rail = activityRail ?? ActivityRailView(frame: .zero)
            if activityRail == nil {
                rail.onSelect = { [weak self] peak in self?.seekActivity(peak.time) }
                rail.onPrevious = { [weak self] in self?.moveToActivity(inDirection: -1) }
                rail.onNext = { [weak self] in self?.moveToActivity(inDirection: 1) }
                rail.previewImage = { [weak self] time in self?.activityAnalysis?.preview(at: time) }
                activityRail = rail
            }
            rail.map = analysis.map
            rail.isHidden = false
            seekBar.setActivityRail(rail)
            showTimelineControls(animated: false)
            analysis.sample(near: core.currentSeconds)
        } else {
            closeActivity(keepingAutoAnalysis: true)
            refreshRestingPlaybackControls()
        }
        showsActivity = enabled
        updateHighlightsControls()
    }

    func closeActivity(keepingAutoAnalysis: Bool = false) {
        if showsActivity {
            activityRail?.closePreview()
            activityRail?.isHidden = true
            activityRail?.map = nil
            seekBar.setActivityRail(nil)
        }
        showsActivity = false
        if keepingAutoAnalysis && activityAnalysis?.automaticallyExpands == true { return }
        if activitySource != nil {
            activityAnalysis?.stop()
            activitySource = nil
        }
    }

    func seekActivity(_ seconds: Double) {
        if highlights != nil {
            watchFromHighlights(seconds: seconds, withContext: false)
        } else if let index = core.index {
            positionWillMove()
            core.seek(toFrame: index.frameNumber(forSeconds: seconds))
            revealSeekBar()
        }
    }

    private func moveToActivity(inDirection direction: Int) {
        let time = highlights?.review?.lastPictureTime ?? core.currentSeconds
        let peak = direction > 0 ? activityAnalysis?.map.nextPeak(after: time) : activityAnalysis?.map.previousPeak(before: time)
        if let peak { seekActivity(peak.time) }
        else { showMessage(direction > 0 ? "No later measured activity" : "No earlier measured activity") }
    }

    func closeLivingGrid() {
        sheetReturnTab = nil
        guard let grid = livingGrid, !grid.isHidden else { return }
        grid.close()
        grid.isHidden = true
    }

    func discardHighlights(forHome: Bool = false) {
        highlightsPopover?.performClose(nil)
        guard highlights != nil || highlightsLanding != nil else { return }
        let visit = highlights
        if let visit { clearReplayNotice(visit) }
        closeCameraMosaic()
        closeSceneAtlas()
        reviews.reset()
        core.pause()
        core.setReviewBounds(nil)
        updateHighlightsStatus()
        updateConveyor()
        closeLivingGrid()
        if forHome, let visit, let index = core.index {
            if visit.source == core.sourceIdentity {
                core.setReviewTransport(visit.transport)
                core.seekReviewFrame(index.nearestFrameNumber(forPTS: visit.picture.pts))
            } else {
                core.close()
                lastFrame = nil
                videoView.clear()
            }
        }
        setPendingTimelinePicture(nil)
    }

    func handleHighlightsKey(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if modifiers.isEmpty, event.keyCode == 53, highlightsPopover?.isShown == true {
            highlightsPopover?.performClose(nil)
            return true
        }
        guard let visit = highlights else { return false }
        if let sceneAtlas {
            if sceneAtlas.handleKey(event) { return true }
            return keyCommand(for: event) == .cyclePause
        }
        if modifiers.isEmpty, event.keyCode == 53 {
            if let tab = sheetReturnTab, livingGrid?.isHidden == false { showHome(tab: tab) }
            else { leaveHighlights() }
            return true
        }
        if let cameraMosaic, cameraMosaic.handleKey(event) { return true }
        if let grid = livingGrid, !grid.isHidden {
            if sheetReturnTab != nil, modifiers == .option, [123, 124].contains(event.keyCode) {
                if !event.isARepeat { stepHomeSheet(event.keyCode == 124 ? 1 : -1) }
                return true
            }
            if keyCommand(for: event) == .livingGrid {
                if !event.isARepeat { _ = runHighlightsCommand(.livingGrid) }
                return true
            }
            if grid.handleKey(event) { return true }
        }
        if let command = keyCommand(for: event), command == .cyclePause {
            if let phase = visit.instantReplay, phase != .playing { return true }
            if !event.isARepeat {
                if let cameraMosaic { cameraMosaic.setComparing(!cameraMosaic.comparing) }
                else { toggleHighlightsPlayback() }
            }
            return true
        }
        if let review = visit.review, review.presentation != .grid, modifiers.isEmpty {
            switch event.keyCode {
            case 36, 76: watchFromHighlights(); return true
            case 123, 124: advanceHighlights(review, direction: event.keyCode == 123 ? -1 : 1); return true
            default: break
            }
        }
        return false
    }

    func runHighlightsCommand(_ command: Command) -> Bool {
        if sceneAtlas != nil {
            switch command {
            case .sceneAtlas, .highlights: leaveHighlights()
            case .cycleMute, .addVolume, .closeFile, .quit, .cycleFullscreen, .setFullscreen: return false
            default: break
            }
            return true
        }
        if let phase = highlights?.instantReplay {
            switch command {
            case .instantReplay: leaveHighlights()
            case .cyclePause where phase == .playing: toggleHighlightsPlayback()
            case .cycleMute, .addVolume, .closeFile, .quit, .cycleFullscreen, .setFullscreen: return false
            default: break
            }
            return true
        }
        if let cameraMosaic {
            switch command {
            case .cameraMosaic, .highlights: leaveHighlights()
            case .cyclePause: cameraMosaic.setComparing(!cameraMosaic.comparing)
            case .switchCamera: cameraMosaic.select(camera: 1 - cameraMosaic.selectedCamera)
            case .cycleMute, .addVolume, .closeFile, .quit, .cycleFullscreen, .setFullscreen: return false
            default: break
            }
            return true
        }
        switch command {
        case .instantReplay:
            instantReplay()
            return true
        case .sceneAtlas:
            openSceneAtlas()
            return true
        case .cameraMosaic:
            openCameraMosaic()
            return true
        case .highlights:
            openHighlightsControls()
            return true
        case .livingGrid:
            if let review = highlights?.review {
                setHighlightsPresentation(review.presentation == .grid ? .video : .grid, review: review)
            } else if livingGrid?.isHidden == false { leaveHighlights() }
            else { openLivingGrid() }
            return true
        case .activityMap:
            setActivityVisible(!showsActivity)
            return true
        case .switchCamera:
            switchCamera()
            return true
        case .nextActivity, .previousActivity:
            moveToActivity(inDirection: command == .nextActivity ? 1 : -1)
            return true
        default: break
        }
        guard core.isHighlightReview else { return false }
        switch command {
        case .cyclePause:
            toggleHighlightsPlayback()
            return true
        case let .seek(seconds, _) where highlights?.review != nil:
            if let review = highlights?.review, let request = review.playback.seek(review.playback.position + seconds,
                                                                                    playing: review.playback.wantsPlayback) {
                moveHighlights(review, request: request)
            }
            return true
        case .cycleMute, .addVolume:
            return false
        case .showInFolder, .closeFile, .playlistPrev, .playlistNext, .showKeys, .quit, .cycleFullscreen, .setFullscreen:
            return false
        default:
            return true
        }
    }
}
