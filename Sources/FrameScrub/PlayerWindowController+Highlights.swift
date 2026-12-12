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
        let visit = HighlightsSession(source: source, picture: lastFrame,
            seconds: index.seconds(forPTS: lastFrame.pts), transport: core.reviewTransport,
            responder: window.firstResponder)
        highlights = visit
        core.isHighlightReview = true
        core.pause()
        return visit
    }

    private func openHighlightsControls() {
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

    private func updateHighlightsControls() {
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

    private func runHighlightsAction(_ action: HighlightsControls.Action) {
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
        case .openMosaic: openCameraMosaic()
        case .discoverCameras: discoverCameras()
        case let .chooseCamera(selection): selectCamera(selection)
        }
    }

    private func startHighlightsProgram(_ draft: HighlightsControls.Configuration) {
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
        reviewLanding = nil
        core.pause()
        director?.cancelPending()
        if let angle { installCamera(angle, bounds: span.range) }
        core.setReviewBounds(span.range, next: next)
        reviewLanding = (request, frame)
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
        reviewLanding = nil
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
            showMessage("Fragment unavailable. Press Space to retry or → to skip.", duration: 5)
        }
        updateHighlightsStatus()
        updateConveyor()
        prepareNextCamera()
    }

    func advanceHighlights(_ review: HighlightsSession.Review, direction: Int, boundary: Bool = false) {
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

    private func toggleHighlightsPlayback() {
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

    private func setHighlightsPresentation(_ presentation: HighlightsControls.Presentation, review: HighlightsSession.Review) {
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
        let note: String? = review.finished ? "Complete" : review.playback.failure != nil ? "Unavailable"
            : reviewLanding != nil ? "Preparing" : core.isPaused ? "Paused" : nil
        bar.update(seconds: review.lastPictureTime, remaining: review.plan.duration - progress,
                   span: span, count: review.plan.spans.count, note: note)
    }

    func watchFromHighlights(seconds: Double? = nil, withContext: Bool = true) {
        guard let visit = highlights, let index = core.index else { return }
        let time = seconds ?? visit.review?.lastPictureTime ?? visit.seconds
        let frame = index.frameNumber(forSeconds: max(0, time - (withContext ? 2 : 0)))
        leaveHighlights(frame: frame, watchesOriginal: true)
    }

    private func switchCamera() {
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

    enum CameraIntent { case verify, switchAngle, mosaic }

    func discoverCameras(_ intent: CameraIntent = .verify) {
        guard director == nil, !directorChecking, permitsDirectorDiscovery, highlightsUnavailable == nil,
              let url = core.url, let identity = core.sourceIdentity else { return }
        directorChecking = true
        updateHighlightsControls()
        if intent != .verify { showMessage("Finding paired camera…") }
        whenDirectorFolderRead { [weak self] in
            guard let self, directorChecking, core.sourceIdentity == identity, !showsHome else { return }
            guard let listing = folderListing, listing.folder == folder(of: url),
                  let group = CameraGroup(current: url, candidates: listing.entries.map(\.url)),
                  let current = group.index(of: url) else {
                directorChecking = false
                updateHighlightsControls()
                showMessage("No unambiguous pair in this folder")
                return
            }
            let session = DirectorSession(group: group)
            director = session
            let other = 1 - current
            if intent != .verify {
                directorChecking = false
                if intent == .mosaic { openCameraMosaic() }
                else { selectCamera(.camera(other)) }
                return
            }
            session.prepareManual(camera: other, at: 0, player: core) { [weak self, weak session] result in
                guard let self, let session, director === session, core.sourceIdentity == identity else {
                    (try? result.get())?.prepared.discard()
                    return
                }
                directorChecking = false
                switch result {
                case let .success(angle):
                    angle.prepared.discard()
                    session.setMode(.off)
                case let .failure(error):
                    director = nil
                    showMessage(error.localizedDescription)
                }
                updateHighlightsControls()
            }
        }
    }

    private func selectCamera(_ selection: HighlightsControls.CameraSelection) {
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
                               requiredCoverageEnd: review?.plan.spans.last?.end, player: core) { [weak self, weak director] result in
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

    private func restoreEntryCamera(_ visit: HighlightsSession) {
        guard !directorReturning, let director,
              let camera = director.group.index(of: URL(fileURLWithPath: visit.source.path)) else { return }
        directorReturning = true
        let previousMode = director.mode
        core.pause()
        reviewLanding = nil
        setPendingTimelinePicture(nil)
        director.prepareManual(camera: camera, at: visit.seconds, player: core) { [weak self, weak director] result in
            guard let self, let director, self.director === director, highlights === visit, !showsHome else {
                (try? result.get())?.prepared.discard()
                return
            }
            directorReturning = false
            director.setMode(previousMode)
            switch result {
            case let .success(angle) where angle.identity == visit.source:
                installCamera(angle, bounds: 0..<angle.duration)
                leaveHighlights()
            case let .success(angle):
                angle.prepared.discard()
                showMessage("The first camera has changed. Watch from Here to stay on this camera.", duration: 5)
            case let .failure(error):
                showMessage(error.localizedDescription)
            }
        }
    }

    func closeDirector() {
        pendingDirectorFolderRead = nil
        director?.cancelPending()
        director = nil
        directorChecking = false
        directorReturning = false
    }

    func makeHighlightsPreviewSource() -> GridPreviewSource? {
        guard let index = core.index, let cache = core.readCache, let info = core.info else { return nil }
        return GridPreviewSource(url: info.url, index: index, rotationClockwise: info.rotationClockwise,
            sampleAspect: info.sampleAspect, readCache: cache, policy: core.networkPolicy,
            imagePool: seekPreviewPool, frameCache: core.cache, shouldYield: core.previewShouldYield)
    }

    private func updateConveyor() {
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
            conveyorView = view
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

    private func prepareLivingGrid() -> LivingGridView? {
        if let livingGrid { return livingGrid }
        guard let host = window?.contentView else { return nil }
        let grid = LivingGridView(frame: .zero)
        grid.acceptsPointerPreview = !measuresHighlightsInVisibleWindow
        grid.isHidden = true
        grid.translatesAutoresizingMaskIntoConstraints = false
        insertReviewOverlay(grid, in: host)
        NSLayoutConstraint.activate([
            grid.leadingAnchor.constraint(equalTo: visibleArea.leadingAnchor),
            grid.trailingAnchor.constraint(equalTo: visibleArea.trailingAnchor),
            grid.topAnchor.constraint(equalTo: visibleArea.topAnchor),
            grid.bottomAnchor.constraint(equalTo: visibleArea.bottomAnchor)
        ])
        grid.onSelect = { [weak self] sample in self?.selectHighlightPicture(pts: sample.pts) }
        grid.onCancel = { [weak self] in self?.leaveHighlights() }
        grid.onHighlights = { [weak self] in self?.openHighlightsControls() }
        livingGrid = grid
        return grid
    }

    private func openLivingGrid() {
        guard let visit = startHighlightsVisit(), let grid = prepareLivingGrid(), let source = makeHighlightsPreviewSource() else {
            if let message = highlightsUnavailable { showMessage(message) }
            return
        }
        let review = visit.review
        let planned = review?.plan.spans.map { LivingGridLayout.Span(id: $0.id, range: $0.range) }
        let time = review?.playback.pending?.location.sourceTime ?? review?.lastPictureTime ?? visit.seconds
        let visible = allowsHighlightsPictures
        grid.open(source: source, duration: core.durationSeconds, at: time, spans: planned,
                  allowWork: visible && !visit.gridMotionPaused)
        window?.makeFirstResponder(grid)
        refreshHighlightsWork()
        showCursorAfterScrub()
        stopViewingCursorHide()
        updatePrecisionWheel()
    }

    func refreshHighlightsWork() {
        if let cameraMosaic {
            cameraMosaic.setWorkAllowed(allowsHighlightsPictures && director?.hasManualPreparation != true)
            return
        }
        guard let grid = livingGrid, !grid.isHidden else { return }
        let visible = allowsHighlightsPictures
        grid.setWorkAllowed(visible && highlights?.gridMotionPaused != true)
        if visible { grid.resumeWorkIfNeeded() }
    }

    var allowsHighlightsPictures: Bool {
        guard let window, window.isVisible, !window.isMiniaturized,
              window.occlusionState.contains(.visible) else { return false }
        return window.isKeyWindow || measuresHighlightsInVisibleWindow
    }

    private func prepareActivity() -> ActivityAnalysis? {
        guard let source = core.sourceIdentity, let info = core.info, let readCache = core.readCache,
              info.url.isFileURL, hasOriginalHighlightsSource, !videoView.vrActive else { return nil }
        if let activityAnalysis, activitySource == source { return activityAnalysis }
        let analysis = activityAnalysis ?? ActivityAnalysis()
        analysis.canWork = { [weak self] in
            guard let self else { return false }
            return !isTerminating && !showsHome && core.isPaused && !core.isExporting
                && core.allowsBackgroundPreview && reviewLanding == nil && livingGrid?.isHidden != false && cameraMosaic == nil
                && window?.isMiniaturized == false && window?.occlusionState.contains(.visible) == true
        }
        analysis.onUpdate = { [weak self] map in
            guard let self else { return }
            activityRail?.map = map
            if highlightsPopover?.isShown == true { updateHighlightsControls() }
        }
        analysis.onFailure = { [weak self] in self?.showMessage("Some activity samples were unavailable") }
        analysis.configure(url: info.url, cache: readCache, duration: core.durationSeconds, identity: source,
                           shouldYield: core.previewShouldYield)
        activityAnalysis = analysis
        activitySource = source
        return analysis
    }

    private func setActivityVisible(_ enabled: Bool) {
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

    private func seekActivity(_ seconds: Double) {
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
        if chosen == nil, visit.source != core.sourceIdentity {
            restoreEntryCamera(visit)
            return
        }
        director?.cancelPending()
        directorReturning = false
        let frame = chosen ?? index.nearestFrameNumber(forPTS: visit.picture.pts)
        closeCameraMosaic()
        highlights = nil
        reviewLanding = nil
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
        highlightsLanding = (frame, watchesOriginal || !visit.transport.wasPaused)
        setPendingTimelinePicture(nil)
        setPendingTimelinePicture(frame)
        core.seekReviewFrame(frame)
        if core.displayedFrame == frame, let lastFrame, lastFrame.number == frame {
            videoView.show(lastFrame, playing: false)
        }
    }

    func completeHighlightsLanding(shown: Bool, reportsFailure: Bool = true) {
        guard let landing = highlightsLanding else { return }
        highlightsLanding = nil
        if !shown, let lastFrame, let index = core.index {
            core.seekReviewFrame(index.nearestFrameNumber(forPTS: lastFrame.pts))
        }
        core.isHighlightReview = false
        if shown {
            if landing.plays, window?.occlusionState.contains(.visible) == true { core.playAfterReviewLanding() }
        } else if reportsFailure {
            showMessage("The review frame could not be displayed")
        }
        refreshRestingPlaybackControls()
        updateTransport()
    }

    func closeLivingGrid() {
        guard let grid = livingGrid, !grid.isHidden else { return }
        grid.close()
        grid.isHidden = true
    }

    func discardHighlights(forHome: Bool = false) {
        highlightsPopover?.performClose(nil)
        guard highlights != nil || highlightsLanding != nil else { return }
        let visit = highlights
        closeCameraMosaic()
        highlights = nil
        highlightsLanding = nil
        reviewLanding = nil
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
        if modifiers.isEmpty, event.keyCode == 53 {
            leaveHighlights()
            return true
        }
        if let cameraMosaic, cameraMosaic.handleKey(event) { return true }
        if let grid = livingGrid, !grid.isHidden, grid.handleKey(event) { return true }
        if let command = keyCommand(for: event), command == .cyclePause {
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

extension PlayerWindowController {
    // MARK: Real-window verification

    static func runHighlightsBench() -> Never {
        setbuf(stdout, nil)
        let arguments = CommandLine.arguments
        guard let flag = arguments.firstIndex(of: "--bench-highlights"), arguments.indices.contains(flag + 1),
              let fixture = arguments.firstIndex(of: "--fixture"), arguments.indices.contains(fixture + 1) else {
            print("usage: FrameScrub --bench-highlights 01-grid-3 --fixture PATH")
            exit(EXIT_FAILURE)
        }
        let scenario = arguments[flag + 1]
        let url = URL(fileURLWithPath: arguments[fixture + 1])
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        app.finishLaunching()
        var config = Config()
        config.autoplay = false
        config.ontop = true
        if arguments.contains("--network") { config.networkMode = .yes }
        let state = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let preferences = PreferencesStore(config: config, url: state.appendingPathExtension("conf"))
        let controller = PlayerWindowController(config: config, inputMap: InputMap(), preferences: preferences,
            folderColors: FolderColors(url: nil), folderSorts: FolderSorts(url: nil),
            unreadable: UnreadableFiles(), resumeStore: ResumeStore(url: state))
        controller.measuresHighlightsInVisibleWindow = true
        guard let window = controller.window else { exit(EXIT_FAILURE) }
        window.setContentSize(NSSize(width: 960, height: 640))
        window.center()
        controller.showWindow(nil)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        app.activate()
        Task { @MainActor in
            NSRunningApplication.current.activate(options: [])
            window.makeKeyAndOrderFront(nil)
            controller.open(url)
            let loaded = await HighlightsBench.wait(12) {
                controller.highlightsUnavailable == nil && window.occlusionState.contains(.visible)
            }
            HighlightsBench.require(loaded, "exact file and visible window")
            window.setContentSize(NSSize(width: 960, height: 640))
            if let screen = window.screen {
                let area = screen.visibleFrame
                let pointer = NSEvent.mouseLocation
                let x = pointer.x < area.midX ? area.maxX - window.frame.width - 16 : area.minX + 16
                window.setFrameOrigin(NSPoint(x: x, y: area.midY - window.frame.height / 2))
            }
            window.contentView?.layoutSubtreeIfNeeded()
            print("highlights: screen=\(window.screen?.frame.size ?? .zero) scale=\(window.backingScaleFactor) window=\(window.frame.size)")
            switch scenario {
            case "07-mosaic": await controller.measureCameraMosaic(window: window)
            case "08-activity-cache": await controller.measureActivityReuse()
            case "01-grid-3": await controller.measureLivingGrid(window: window)
            case "01-grid-modes": await controller.measureGridMotionModes()
            case "02-pulse-3", "03-map-3", "04-flow-3":
                await controller.measureHighlightsProgram(scenario, window: window)
            case "05-conveyor-2": await controller.measureConveyor(window: window)
            case "06-director-2": await controller.measureDirector(window: window)
            case "06-director-auto": await controller.measureAutomaticDirector()
            default: HighlightsBench.require(false, "unknown scenario \(scenario)")
            }
            controller.shutdown()
            if PlaybackDiagnostics.enabled {
                await withCheckedContinuation { done in PlaybackDiagnostics.shared.flush { done.resume() } }
            }
            if let trace = PlaybackFrameTrace.shared {
                await withCheckedContinuation { done in trace.flush { done.resume() } }
            }
            exit(EXIT_SUCCESS)
        }
        app.run()
        exit(EXIT_FAILURE)
    }

    private func measureLivingGrid(window: NSWindow) async {
        let start = HighlightsBench.now
        let cpu = StartupTrace.threadCPU()
        openLivingGrid()
        window.contentView?.layoutSubtreeIfNeeded()
        let firstCPU = StartupTrace.threadCPU() - cpu
        guard let grid = livingGrid, let entry = highlights, let index = core.index else {
            HighlightsBench.require(false, "grid did not open")
            return
        }
        let first = await HighlightsBench.wait { grid.readyTileCount > 0 }
        let firstMS = (HighlightsBench.now - start) * 1000
        HighlightsBench.require(first, "no poster (key=\(window.isKeyWindow), visible=\(window.occlusionState.contains(.visible)), foregroundReady=\(core.allowsBackgroundPreview), yields=\(core.previewShouldYield()))")
        let animated = await HighlightsBench.wait { grid.motionTransitions > 0 }
        HighlightsBench.require(animated, "first tile never moved")
        print(String(format: "grid first_motion_ms=%.1f", (HighlightsBench.now - start) * 1000))
        let moving = await HighlightsBench.wait { grid.simultaneousMovingTiles >= 2 && grid.motionTransitions >= 2 }
        let movingMS = (HighlightsBench.now - start) * 1000
        HighlightsBench.require(moving, "two prepared tiles never moved simultaneously (\(grid.benchState))")
        let filled = await HighlightsBench.wait { grid.readyTileCount >= 12 }
        let fillMS = (HighlightsBench.now - start) * 1000
        HighlightsBench.require(filled, "12-tile grid did not fill (\(grid.benchState))")
        print(String(format: "grid first_cpu_ms=%.3f poster_ms=%.1f motion_ms=%.1f fill_ms=%.1f tile_bytes=%d",
                     firstCPU, firstMS, movingMS, fillMS, grid.retainedImageBytes))
        await HighlightsBench.screenshot("living-contact-sheet", window: window)
        for _ in 0..<3 { grid.zoomSelected() }
        grid.movePage(1)
        leaveHighlights()
        let restored = await HighlightsBench.wait { highlightsLanding == nil && lastFrame?.pts == entry.picture.pts }
        HighlightsBench.require(restored && core.isPaused, "escape did not restore the original PTS and pause")
        for round in 1...4 {
            let returnCPU = StartupTrace.threadCPU()
            openLivingGrid()
            window.contentView?.layoutSubtreeIfNeeded()
            print(String(format: "grid return=%d cpu_ms=%.3f", round, StartupTrace.threadCPU() - returnCPU))
            for _ in 0..<round {
                if let right = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: HighlightsBench.now,
                                                windowNumber: window.windowNumber, context: nil, characters: "\u{f703}",
                                                charactersIgnoringModifiers: "\u{f703}", isARepeat: false, keyCode: 124) {
                    _ = grid.handleKey(right)
                }
            }
            let selectedReady = await HighlightsBench.wait { grid.selectedSample != nil }
            guard selectedReady, let sample = grid.selectedSample else {
                HighlightsBench.require(false, "selected preview did not fill")
                return
            }
            let target = index.frameNumber(forPTS: sample.pts)
            let start = HighlightsBench.now
            grid.confirmSelected()
            let landed = await HighlightsBench.wait { highlightsLanding == nil && core.displayedFrame == target }
            HighlightsBench.require(landed && lastFrame?.pts == sample.pts, "selection landed on a different PTS")
            print(String(format: "grid landing=%d frame=%d pts=%lld presented_ms=%.1f",
                         round, target, sample.pts, (HighlightsBench.now - start) * 1000))
            let updates = grid.pictureUpdates
            try? await Task.sleep(for: .milliseconds(100))
            HighlightsBench.require(grid.pictureUpdates == updates && grid.retainedImageBytes == 0,
                                    "closed grid retained preview work")
        }
        core.play()
        let before = core.position
        let advanced = await HighlightsBench.wait { core.position > before + 2 }
        HighlightsBench.require(advanced, "original play did not advance")
        openLivingGrid()
        let fromPlaying = await HighlightsBench.wait { grid.selectedSample != nil && grid.simultaneousMovingTiles > 0 }
        guard fromPlaying, let sample = grid.selectedSample else {
            HighlightsBench.require(false, "grid opened from play did not move (\(grid.benchState))")
            return
        }
        let target = index.frameNumber(forPTS: sample.pts)
        grid.confirmSelected()
        let resumed = await HighlightsBench.wait { highlightsLanding == nil && !core.isPaused }
        HighlightsBench.require(resumed, "grid selection did not restore play after presentation")
        print("grid playing_selection_frame=\(target), actual_position=\(core.position), resumed=\(resumed)")
        core.pause()
        openLivingGrid()
        let visibleMotion = await HighlightsBench.wait { grid.simultaneousMovingTiles > 0 }
        HighlightsBench.require(visibleMotion, "no motion before hiding the grid (\(grid.benchState))")
        window.orderOut(nil)
        let hidden = await HighlightsBench.wait { grid.simultaneousMovingTiles == 0 && !window.isVisible }
        let updates = grid.pictureUpdates
        try? await Task.sleep(for: .milliseconds(150))
        HighlightsBench.require(hidden && grid.pictureUpdates == updates && core.isPaused,
                                "occluded grid continued to publish or play")
        print("grid occluded_updates=0")
    }

    private func measureGridMotionModes() async {
        prepareLivingGrid()?.setMotion(.posters)
        openLivingGrid()
        guard let grid = livingGrid else { return }
        for mode: GridPreviewScheduler.Motion in [.posters, .focus, .group, .all] {
            let beforeBytes = core.readCache?.stats.bytesFromFile ?? 0
            let beforeUpdates = grid.pictureUpdates
            let beforeCPU = StartupTrace.threadCPU()
            let beforeProcess = HighlightsBench.resources
            let before = HighlightsBench.now
            grid.setMotion(mode)
            let ready = await HighlightsBench.wait { grid.readyTileCount >= 12 }
            HighlightsBench.require(ready, "missing posters for \(mode.title) (\(grid.benchState))")
            let wanted = mode == .posters ? 0 : mode == .focus ? 1 : mode == .group ? 3 : 12
            let began = await HighlightsBench.wait { grid.simultaneousMovingTiles >= wanted }
            HighlightsBench.require(began, "motion mode did not reach \(wanted) tiles (\(grid.benchState))")
            let bytes = grid.retainedImageBytes
            let after = HighlightsBench.now
            let ended = await HighlightsBench.wait { grid.simultaneousMovingTiles == 0 }
            HighlightsBench.require(ended, "preview wave left its timer active")
            let updates = grid.pictureUpdates
            try? await Task.sleep(for: .milliseconds(150))
            HighlightsBench.require(updates == grid.pictureUpdates, "grid produced updates at rest")
            let process = HighlightsBench.resources
            print(String(format: "grid mode=%@ first_ms=%.1f main_cpu_ms=%.3f process_cpu_ms=%.1f peak_rss_bytes=%lld image_bytes=%d read_bytes=%lld updates=%d",
                         mode.title, (after - before) * 1000, StartupTrace.threadCPU() - beforeCPU,
                         process.cpuMS - beforeProcess.cpuMS, Int64(process.peakRSS), bytes,
                         Int64(core.readCache?.stats.bytesFromFile ?? 0) - Int64(beforeBytes), updates - beforeUpdates))
        }
    }

    private func measureHighlightsProgram(_ scenario: String, window: NSWindow) async {
        guard let index = core.index else { return }
        let entryFrame = index.frameNumber(forSeconds: 4)
        core.seekReviewFrame(entryFrame)
        let entryReady = await HighlightsBench.wait { core.displayedFrame == entryFrame }
        HighlightsBench.require(entryReady, "reference picture is unavailable")
        if scenario != "02-pulse-3" {
            if scenario == "03-map-3" { pressHighlightsShortcut("H", keyCode: 4, in: window) }
            else { setActivityVisible(true) }
            let sampled = await HighlightsBench.wait { activityAnalysis?.map.coverage ?? 0 > 0 }
            HighlightsBench.require(sampled, "activity analysis did not publish coverage")
            if scenario == "03-map-3" {
                let analysis = activityAnalysis
                let initial = analysis?.map.coverage ?? 0
                analysis?.expand()
                let expanded = await HighlightsBench.wait { analysis?.map.coverage ?? 0 > initial }
                HighlightsBench.require(expanded, "explicit activity scan did not extend coverage")
                guard let peak = analysis?.map.peaks.first else {
                    HighlightsBench.require(false, "activity fixture did not produce a peak")
                    return
                }
                seekActivity(peak.time)
                let frame = index.frameNumber(forSeconds: peak.time)
                let landed = await HighlightsBench.wait { core.displayedFrame == frame }
                HighlightsBench.require(landed, "activity peak opened a different picture")
                await captureHighlightsBench("activity-map", window: window)
                print("activity coverage=\(analysis?.map.coverage ?? 0) peaks=\(analysis?.map.peaks.count ?? 0)")
                pressHighlightsShortcut("H", keyCode: 4, in: window)
                HighlightsBench.require(!showsActivity && analysis?.map.coverage == 0,
                                        "disabling activity did not release its source")
                return
            }
        }

        var draft = HighlightsControls.Configuration()
        draft.sampling = .interval
        draft.spacing = 10
        draft.length = 2
        if scenario == "04-flow-3" {
            draft.program = .flow
            draft.budgetSeconds = 24
        }
        highlightsDraft = draft
        startHighlightsProgram(draft)
        guard let review = highlights?.review else {
            HighlightsBench.require(false, "review did not start")
            return
        }
        HighlightsBench.require(review.plan.spans.count == 12 && abs(review.plan.duration - 24) < 0.6,
                                "expected twelve excerpts and about 24 seconds of source pictures")
        let started = await HighlightsBench.wait { review.playback.activeSpan == 0 && !core.isPaused }
        HighlightsBench.require(started, "first review fragment did not present and start")
        if scenario == "04-flow-3" {
            let published = review.plan
            let initial = activityAnalysis?.map.coverage ?? 0
            toggleHighlightsPlayback()
            activityAnalysis?.expand()
            let expanded = await HighlightsBench.wait { activityAnalysis?.map.coverage ?? 0 > initial }
            HighlightsBench.require(expanded && highlights?.review?.plan == published, "late analysis replaced the review")
            openHighlightsControls()
            if let popup = highlightsControls?.view.window {
                await HighlightsBench.screenshot("highlights-flow", window: popup)
            }
            highlightsPopover?.performClose(nil)
            let visited = review.playback.activeSpan ?? 0
            startHighlightsProgram(draft)
            let applied = await HighlightsBench.wait {
                guard let applied = highlights?.review else { return false }
                return applied !== review && applied.playback.activeSpan == visited
            }
            HighlightsBench.require(applied && core.isPaused, "explicit Flow apply did not retain the paused excerpt")
            watchFromHighlights(seconds: 0.5)
            let landed = await HighlightsBench.wait { highlightsLanding == nil && !core.isPaused }
            HighlightsBench.require(landed && core.positionSeconds < 2, "Watch from Here crossed the source beginning")
            print("flow published_fragments=\(published.spans.count) coverage=\(activityAnalysis?.map.coverage ?? 0)")
            return
        }
        await captureHighlightsBench("highlights-pulse", window: window)
        var transitions: [Double] = []
        for target in 1..<review.plan.spans.count {
            let pending = await HighlightsBench.wait { review.playback.pending?.location.spanIndex == target
                || review.playback.activeSpan == target }
            let start = HighlightsBench.now
            let presented = await HighlightsBench.wait { review.playback.activeSpan == target && !core.isPaused }
            HighlightsBench.require(pending && presented, "fragment \(target + 1) did not present")
            transitions.append((HighlightsBench.now - start) * 1000)
        }
        let finished = await HighlightsBench.wait { review.finished && core.isPaused }
        HighlightsBench.require(finished && core.url != nil, "review did not park at program end")
        print("pulse successful=\(transitions.count) join_samples_ms=\(transitions.map { Int($0) })")
        leaveHighlights()
        let returned = await HighlightsBench.wait { highlightsLanding == nil && core.displayedFrame == entryFrame }
        HighlightsBench.require(returned && core.isPaused, "review cancel missed the original entry")
    }

    private func measureConveyor(window: NSWindow) async {
        var draft = HighlightsControls.Configuration()
        draft.sampling = .interval
        draft.spacing = 10
        draft.length = 2
        draft.presentation = .conveyor
        startHighlightsProgram(draft)
        let started = await HighlightsBench.wait { highlights?.review?.playback.activeSpan == 0 && !core.isPaused }
        guard started, let review = highlights?.review, let conveyorView else {
            HighlightsBench.require(false, "Conveyor did not start")
            return
        }
        toggleHighlightsPlayback()
        advanceHighlights(review, direction: 1)
        let center = await HighlightsBench.wait { review.playback.activeSpan == 1 && conveyorView.readySideCount == 2 }
        HighlightsBench.require(center && core.isPaused, "two side cards and the paused center were not ready")
        await captureHighlightsBench("highlights-conveyor", window: window)
        advanceHighlights(review, direction: 1)
        advanceHighlights(review, direction: 1)
        advanceHighlights(review, direction: -1)
        let final = await HighlightsBench.wait { review.playback.activeSpan == 2 && reviewLanding == nil }
        HighlightsBench.require(final && core.isPaused, "a superseded Conveyor destination won")
        let position = review.lastPictureTime
        setHighlightsPresentation(.grid, review: review)
        setHighlightsPresentation(.conveyor, review: review)
        HighlightsBench.require(core.isPaused && review.lastPictureTime == position && review.conveyor?.current.spanIndex == 2,
                                "presentation switch lost the confirmed span or pause")
        window.setContentSize(NSSize(width: 520, height: 440))
        window.contentView?.layoutSubtreeIfNeeded()
        let settled = await HighlightsBench.wait { conveyorView.readySideCount == 2 && conveyorView.activeSideAnimations == 0 }
        HighlightsBench.require(settled, "Conveyor animation remained active")
        print("conveyor confirmed_span=2 source=\(position) side_cards=\(conveyorView.readySideCount) animations=0")
    }

    func pressHighlightsShortcut(_ letter: String, keyCode: UInt16, in window: NSWindow, repeats: Bool = false) {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.control, .shift],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: letter,
            charactersIgnoringModifiers: letter, isARepeat: repeats, keyCode: keyCode) else { return }
        window.sendEvent(event)
    }

    private func measureDirector(window: NSWindow) async {
        guard let entry = core.sourceIdentity, let index = core.index else { return }
        focusVideo()
        func press(repeats: Bool = false) { pressHighlightsShortcut("C", keyCode: 8, in: window, repeats: repeats) }
        let frame = index.frameNumber(forSeconds: 7.6)
        core.seekReviewFrame(frame)
        let opened = await HighlightsBench.wait { core.displayedFrame == frame }
        HighlightsBench.require(opened, "initial camera target was not decoded")
        let started = ProcessInfo.processInfo.systemUptime
        press()
        let switched = await HighlightsBench.wait {
            core.sourceIdentity != entry && highlightsLanding == nil && highlights == nil
        }
        let firstMilliseconds = (ProcessInfo.processInfo.systemUptime - started) * 1000
        guard switched, let director, let alternate = core.sourceIdentity, let alternateIndex = core.index else {
            HighlightsBench.require(false, "first shortcut did not discover and open the alternate camera")
            return
        }
        let delta = abs(core.positionSeconds - index.seconds(forFrame: frame))
        HighlightsBench.require(core.isPaused && delta <= 0.041, "camera PTS or paused state did not match")
        press(repeats: true)
        HighlightsBench.require(!director.hasManualPreparation, "holding the shortcut requested a second switch")
        openHighlightsControls()
        if let popup = highlightsControls?.view.window {
            await HighlightsBench.screenshot("highlights-director", window: popup)
        }
        highlightsPopover?.performClose(nil)
        focusVideo()
        let movedFrame = alternateIndex.frameNumber(forSeconds: 12.32)
        core.seekReviewFrame(movedFrame)
        let moved = await HighlightsBench.wait { core.displayedFrame == movedFrame }
        HighlightsBench.require(moved, "could not move the playhead on the alternate camera")
        press()
        press()
        let retained = await HighlightsBench.wait { highlightsLanding == nil && highlights == nil }
        HighlightsBench.require(retained && core.sourceIdentity == alternate, "second press did not cancel the pending switch")
        press()
        let returned = await HighlightsBench.wait { core.sourceIdentity == entry && highlightsLanding == nil }
        let returnDelta = abs(core.positionSeconds - alternateIndex.seconds(forFrame: movedFrame))
        HighlightsBench.require(returned && core.isPaused && returnDelta <= 0.034,
                                "could not return to the first camera at the new playhead time")

        core.seekReviewFrame(index.frameNumber(forSeconds: max(0, core.durationSeconds - 2)))
        let ending = await HighlightsBench.wait { core.displayedFrame == core.position }
        HighlightsBench.require(ending, "could not prepare uncovered source time")
        press()
        let refused = await HighlightsBench.wait { !director.hasManualPreparation && highlightsLanding == nil && highlights == nil }
        HighlightsBench.require(refused && core.sourceIdentity == entry, "short camera displaced the covered source")
        print(String(format: "director switch_ms=%.2f manual_pts_delta_ms=%.2f return_delta_ms=%.2f canceled=1 uncovered=1",
                     firstMilliseconds, delta * 1000, returnDelta * 1000))
    }

    private func captureHighlightsBench(_ label: String, window: NSWindow) async {
        await HighlightsBench.screenshot(label, window: window, picture: videoView.shownPicture.map { ($0, videoView) })
    }

    private func measureAutomaticDirector() async {
        guard let entry = core.sourceIdentity, let original = lastFrame else { return }
        discoverCameras()
        let verified = await HighlightsBench.wait { !directorChecking }
        HighlightsBench.require(verified && director != nil, "automatic pair was not verified")
        try? await Task.sleep(for: .milliseconds(2100))
        selectCamera(.automatic)
        var draft = HighlightsControls.Configuration()
        draft.sampling = .interval
        draft.spacing = 4
        draft.length = 1.75
        startHighlightsProgram(draft)
        let switched = await HighlightsBench.wait {
            core.sourceIdentity != entry || highlights?.review?.finished == true
        }
        let playback = highlights?.review?.playback
        HighlightsBench.require(switched, "automatic review did not advance (span=\(playback?.activeSpan ?? -1), pending=\(playback?.pending != nil), paused=\(core.isPaused), position=\(core.positionSeconds), visible=\(window?.occlusionState.contains(.visible) == true))")
        guard core.sourceIdentity != entry else {
            HighlightsBench.require(core.isPaused, "the current camera did not finish its review")
            print("director auto_changes=0 retained_current_camera=1")
            return
        }
        let landed = await HighlightsBench.wait { reviewLanding == nil && !core.isPaused }
        guard landed, let review = highlights?.review, let span = review.playback.activeSpan, span > 0 else {
            HighlightsBench.require(false, "automatic camera did not land on a review boundary")
            return
        }
        let expected = review.plan.spans[span].start
        let delta = abs(core.positionSeconds - expected)
        HighlightsBench.require(delta <= 0.10, "automatic camera joined outside its frame tolerance")
        toggleHighlightsPlayback()
        leaveHighlights()
        let restored = await HighlightsBench.wait { highlightsLanding == nil && core.sourceIdentity == entry }
        HighlightsBench.require(restored && core.isPaused && lastFrame?.pts == original.pts,
                                "canceling auto review did not restore the entry camera and PTS")
        print(String(format: "director auto_changes=1 span=%d join_delta_ms=%.2f restored_entry=1", span + 1, delta * 1000))
    }
}

extension PlayerWindowController {
    func measureActivityReuse() async {
        setActivityVisible(true)
        guard let analysis = activityAnalysis else { exit(EXIT_FAILURE) }
        let loaded = await HighlightsBench.wait { !analysis.map.samples.isEmpty }
        HighlightsBench.require(loaded, "initial measurements")
        let count = analysis.map.samples.count
        setActivityVisible(false)
        let start = HighlightsBench.now
        setActivityVisible(true)
        let reused = await HighlightsBench.wait { analysis.restoredSampleCount >= count }
        HighlightsBench.require(reused, "cached activity not restored")
        print("activity restored=\(analysis.restoredSampleCount) ms=\((HighlightsBench.now - start) * 1000)")
        runHighlightsAction(.autoAnalyze(true))
        setActivityVisible(false)
        let grew = await HighlightsBench.wait { analysis.map.samples.count > count }
        HighlightsBench.require(grew, "idle analysis did not add samples")
        runHighlightsAction(.autoAnalyze(false))
        setActivityVisible(true)
        let before = analysis.map.samples.count
        try? await Task.sleep(for: .milliseconds(750))
        HighlightsBench.require(analysis.map.samples.count == before, "activity continued after disabling")
        openHighlightsControls()
        if let popup = highlightsControls?.view.window {
            await HighlightsBench.screenshot("activity-panel", window: popup)
        }
        print("activity auto-expanded to \(before), stopped after disabling")
    }
}
