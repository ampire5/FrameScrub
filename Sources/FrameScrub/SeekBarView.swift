import AppKit
import FrameScrubCore
import HomeChrome

/// The filmstrip is the seek surface when visible. A compact track takes over when folded.
final class SeekBarView: NSView, NSMenuDelegate, NSPopoverDelegate {
    /// A separate AX leaf keeps the transport buttons navigable alongside the slider.
    private final class TimelineSlider: NSView {
        private var bar: SeekBarView? { superview as? SeekBarView }

        override var acceptsFirstResponder: Bool { isAccessibilityEnabled() }
        override var focusRingMaskBounds: NSRect { bounds }
        override func drawFocusRingMask() {
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6).fill()
        }
        override func becomeFirstResponder() -> Bool {
            setKeyboardFocusRingNeedsDisplay(bounds)
            return true
        }
        override func resignFirstResponder() -> Bool {
            setKeyboardFocusRingNeedsDisplay(bounds)
            return true
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func accessibilityValue() -> Any? { bar?.currentSeconds ?? 0 }
        override func accessibilityMaxValue() -> Any? { bar?.duration ?? 0 }
        override func isAccessibilityEnabled() -> Bool {
            guard let bar, bar.duration > 0, bar.onFilmSeek != nil else { return false }
            return bar.virtualTime != nil || (bar.index?.frameCount ?? 0) > 0
        }
        override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
            switch selector {
            case #selector(setAccessibilityValue(_:)), #selector(accessibilityPerformIncrement),
                 #selector(accessibilityPerformDecrement):
                return isAccessibilityEnabled()
            default:
                return super.isAccessibilitySelectorAllowed(selector)
            }
        }
        override func setAccessibilityValue(_ value: Any?) {
            guard isAccessibilityEnabled(), let number = value as? NSNumber else { return }
            _ = bar?.seekFromAccessibility(to: number.doubleValue)
        }
        override func accessibilityPerformIncrement() -> Bool { adjust(by: 1) }
        override func accessibilityPerformDecrement() -> Bool { adjust(by: -1) }

        private func adjust(by direction: Int) -> Bool {
            guard isAccessibilityEnabled(), let bar else { return false }
            var target = bar.currentSeconds + Double(direction)
            if let index = bar.index {
                // A long-held VFR picture may span the entire one-second adjustment.
                let adjacentFrame = bar.position + direction
                guard (0..<index.frameCount).contains(adjacentFrame) else { return false }
                let adjacentTime = index.seconds(forFrame: adjacentFrame)
                target = direction > 0 ? max(target, adjacentTime) : min(target, adjacentTime)
            }
            return bar.seekFromAccessibility(to: target)
        }
    }

    private let timelineSlider = TimelineSlider()
#if DEBUG
    var timelineWorkBench: TimelineWorkBench?
    var benchMarkGeometry: (marks: [ClosedRange<Int>], leadIns: [ClosedRange<Int>], open: Int?) {
        (marks, leadIns, openMark)
    }
#endif
    private let grip = FilmstripGrip()
    private var resizeStart: (height: CGFloat, extra: CGFloat)?
    private var expansionHeight: CGFloat = 0
    private var expansionHover: Double?
    private var expansionPress: Double?
    private var offersExpansion: Bool { showsFilmstrip && usesInlineFilmLens }
    private var expansion: FilmstripExpansion {
        let rect = NSRect(x: film.minX, y: film.maxY, width: film.width, height: offersExpansion ? expansionHeight : 0)
        return FilmstripExpansion(rect: rect, time: currentSeconds, duration: duration, interval: lensSeconds)
    }
    private let filmGlass = TimelineGlass(radius: 8)
    private let filmPictures = TimelineInk()
    private let ink = TimelineInk()
    private let foldingFilm = TimelineInk()
    private let foldingPixels = CALayer()
    private let foldingLabels = CALayer()
    private var collapsingFilm: (layout: TimelineFilmLayout, rect: NSRect)?
    private var foldGeneration = 0
    override var needsDisplay: Bool {
        get { super.needsDisplay }
        set {
            super.needsDisplay = newValue
            if newValue {
                if showsFilmstrip { filmPictures.needsDisplay = true }
                ink.needsDisplay = true
            }
        }
    }

    var onSeek: ((Double) -> Void)?
    var onFilmSeek: ((Double) -> Void)?
    var onEditFragment: ((Int) -> Void)?
    var onAnalysisFragment: ((PluginAnalysisTimeline.Fragment) -> Void)?
    var onCutEdgePreview: ((Int) -> Void)?
    var onCutEdgeCommit: ((VirtualCutFragmentEdges, MarkEdge, Int, Double) -> Void)?
    var onFilmDrag: ((Double) -> Void)?
    var onFilmCoast: ((Double) -> Bool)?
    var onFilmClickPreview: ((Double) -> Void)?
    var onFilmPress: (() -> Void)?
    var onMarkDragBegin: ((MarkEdgeHandle) -> Bool)?
    var onMarkDragMove: ((Double) -> Void)?
    var onMarkDragEnd: ((Bool) -> Void)?
    var onFilmstripRequest: (([Double]) -> Void)?
    var onReadyFilmstripRequest: (([Double]) -> Void)?
    var onFilmstripFold: (() -> Void)?
    var onFilmVisibilityChange: ((Bool) -> Void)?
    var filmstripHandoffWidth: ((Bool) -> CGFloat?)?
    var onNavigationPicturesChanged: ((NavigationRibbonView.Projection) -> Void)?
    var onThumbnailFitChange: ((Double, Double) -> Void)?
    var onMiniFilmSizeChange: ((Double, Double) -> Void)?
    var onLensPopoverClosed: (() -> Void)?
    var navigationScale: NavigationRibbonView.Scale = .near
    var navigationSampleRadius = NavigationRibbonView.Projection.defaultRadius
    var prefersMiniFilmstrip = false
    var onHover: ((Double?) -> Void)?
    var onScroll: ((NSEvent) -> Void)?
    var onEnterExit: (() -> Void)?
    var onHeightChange: ((CGFloat) -> Void)?
    var onAlwaysControlsChange: ((Bool) -> Void)?
    var onFilmScrubBegan: (() -> Void)?
    var onScrubEnded: (() -> Void)?
    let transport = TransportControls()
    let modeControl = TimelineModeControl()
    private(set) var filmMode = TimelineFilmMode(rawValue: UserDefaults.standard.integer(forKey: "timeline-film-mode")) ?? .lens
    private(set) var filmPointer: NSPoint?
    private var inlineFilmBase: TimelineFilmLayout?
    private var inlineFilmLayout: TimelineFilmLayout?
    private var inlineDecodeDelay: DispatchWorkItem?
    private var inlineFilmAnimation: Timer?
    private var inlineFilmPresentation: TimelineFilmLayout?
    private var inlineFilmCell: Int64?
    private var inlineFilmFine: (layout: TimelineFilmLayout, id: Int64, steps: Int)?
    private var inlineFilmSteps = LensScroll()
    private var inlineFilmWheelTime = -Double.infinity

    var isInlineFilmLensOpen: Bool { inlineFilmLayout?.hoverAnchorID != nil }
    var inlineFilmTarget: Double? {
        guard usesInlineFilmLens, let id = inlineFilmCell else { return nil }
        guard let cell = filmLayout.cells.first(where: { $0.id == id }), let seconds = cell.seconds else { return nil }
        return inlineTargetTime(seconds)
    }
    private var pictureAspect: CGFloat = 16.0 / 9
    private var pictureGeometry = DisplayGeometry.identity
    private var filmSettle = 0.25
    private var filmRevealed = false
    private var hideFilmWork: DispatchWorkItem?
    private var scrollRest: DispatchWorkItem?
    private var scrollTime: Double?
    private var filmTransition: Timer?
    private var presentedFilmTime: Double?
    private var filmClickProjectionCenter: Double?
    private var transitionFrame: Int?
    private var outgoingFilm: (layout: TimelineFilmLayout, opacity: CGFloat)?
    private var animatesFilmClicks = UserDefaults.standard.object(forKey: "timeline-click-inertia") as? Bool ?? true
    private var previewsSeekFrames = UserDefaults.standard.bool(forKey: "timeline-click-preview-frames")
    private(set) var filmSeekPreviewSettings = FilmSeekPreviewSettings(
        milliseconds: UserDefaults.standard.object(forKey: "timeline-preview-duration-ms") as? Double ?? 180,
        rateIndex: UserDefaults.standard.object(forKey: "timeline-preview-rate") as? Int ?? 1)
    private var scrolling = false
    private var scrollHasSought = false
    private var filmSteps = LensScroll()
    private var lensSeconds = UserDefaults.standard.object(forKey: "timeline-lens-seconds") == nil ? 1
        : UserDefaults.standard.double(forKey: "timeline-lens-seconds")
    private var lensFocus = UserDefaults.standard.object(forKey: "timeline-lens-focus") == nil ? 0.3
        : UserDefaults.standard.double(forKey: "timeline-lens-focus")
    private(set) var lensCrop = UserDefaults.standard.object(forKey: "timeline-lens-crop") == nil ? 0.7
        : UserDefaults.standard.double(forKey: "timeline-lens-crop")
    private(set) var thumbnailStretch = UserDefaults.standard.double(forKey: "timeline-thumbnail-stretch")
    private var lensMagnification = UserDefaults.standard.object(forKey: "timeline-lens-magnification") == nil ? 2.75
        : UserDefaults.standard.double(forKey: "timeline-lens-magnification")
    private var lensDensity = UserDefaults.standard.object(forKey: "timeline-lens-density") == nil ? 2.75
        : UserDefaults.standard.double(forKey: "timeline-lens-density")
    private var layoutKey: [Double] = []
    private var cachedFilmLayout: TimelineFilmLayout?
    private let lensPopover = NSPopover()
    private var miniLensPopover = false
    private var miniFilmSize = CGSize(width: Config().navigationFilmstripWidth, height: Config().navigationFilmstripHeight)
    private(set) var playbackVisible = true
    private var contextMenuOpen = false
    private var filmAutoRevealSuppressed = false
    private var filmAwaitsPointer = false
    private(set) var filmPinned = UserDefaults.standard.bool(forKey: "timeline-film-pinned") {
        didSet { if filmPinned != oldValue { modeControl.setPinned(filmPinned) } }
    }
    private var index: FrameIndex?
    private var duration = 0.0
    private var paused = true
    private var frameCount = 0
    private var frameDescription = ""
    private(set) var pendingPicture: Int?
    private var position = 0
    private var cached: [ClosedRange<Int>] = []
    private var loopA: Int?
    private var loopB: Int?
    private var marks: [ClosedRange<Int>] = []
    private var leadIns: [ClosedRange<Int>] = []
    private var openMark: Int?
    private var hovering = false
    private(set) var overviewHoverFraction: Double?
    private var pointerInside = false
    private var hideControls: DispatchWorkItem?
    private var thumbnailDwell: DispatchWorkItem?
    private var requestedReadyTimes: [Double] = []
    private var requestedTimes: [Double] = []
    var samplesFilmstripByTime = false
    private var images: [Double: (picture: NSImage, source: CGImage)] = [:]
    private var imageOrder: [Double] = []
    private var cutPosters: [Int: NSImage] = [:]
    var navigationJourney: NavigationJourney? {
        didSet { if showsFilmstrip { needsDisplay = true } }
    }
    private var cutPosterOrder: [Int] = []
    private struct CutEdgeGesture {
        let edges: VirtualCutFragmentEdges
        let edge: MarkEdge
        let layout: TimelineFilmLayout
        let startX: CGFloat
        let grabOffset: Double
        var landing: (frame: Int, time: Double)?
    }
    private var cutEdges: VirtualCutFragmentEdges?
    private var cutEdgeGesture: CutEdgeGesture?
    private var drag: TimelineFilmDrag?
    private var markDrag: (handle: MarkEdgeHandle, layout: TimelineFilmLayout, startX: CGFloat,
                           grabOffset: Double, started: Bool)?
    private var markDragReference: NSImage?
    var isDraggingMark: Bool { markDrag?.started == true }
    private var horizontalFilmScroll = false
    private var horizontalFilmMomentum = false
    private var isFilmDragTransition = false
    private var filmStretch = 0.0
    private var overviewDrag = false
    private var overviewMoved = false
    var isContinuousSeek: Bool {
        if let drag { return drag.hasMoved }
        if overviewDrag { return overviewMoved }
        return scrolling
    }
    static let defaultFilmHeight: CGFloat = 96
    private var stripHeight: CGFloat = UserDefaults.standard.object(forKey: "timeline-film-height") == nil ? SeekBarView.defaultFilmHeight
        : min(96, max(0, CGFloat(UserDefaults.standard.double(forKey: "timeline-film-height"))))
    var keepsControlsForVoiceOver = NSWorkspace.shared.isVoiceOverEnabled
    var keepsControlsWhenPaused = false
    private static let alwaysControlsKey = "timeline-controls-always"
    private(set) var alwaysControls = UserDefaults.standard.bool(forKey: SeekBarView.alwaysControlsKey)
    var hasKeyboardFocus: Bool { containsKeyboardFocus(window?.firstResponder) }
    var retainsPlaybackControls: Bool {
        alwaysControls || keepsControlsForVoiceOver || keepsControlsWhenPaused || hasKeyboardFocus || activityRail != nil
    }
    var filmstripEnabled: Bool { stripHeight > 0 }
    var showsFilmstrip: Bool { filmstripEnabled && (filmRevealed || filmPinned) }
    private var wantsFilm: Bool { showsFilmstrip }
    private var baseFilmHeight: CGFloat { showsFilmstrip ? stripHeight + Self.extraRailHeight : 0 }
    var visibleFilmHeight: CGFloat {
        baseFilmHeight + (offersExpansion ? expansionHeight + FilmstripExpansion.gripHeight : 0)
    }
    var isThumbnailInteraction: Bool {
        expansionPress != nil || blocksFilmstripRequests || isAnimatingFilmClick || drag != nil || overviewDrag || scrolling
    }
    private var blocksFilmstripRequests: Bool {
        resizeStart != nil || cutEdgeGesture != nil || drag?.hasMoved == false || markDrag != nil || (scrolling && !scrollHasSought) ||
            contextMenuOpen || transport.holding || modeControl.holding
    }
    var allowsReadyFilmstripRequests: Bool {
        wantsFilm && !isHidden && !blocksFilmstripRequests && alphaValue > 0.01 &&
            window?.occlusionState.contains(.visible) == true
    }
    var allowsVisibleFilmstripRequests: Bool { allowsReadyFilmstripRequests && !isAnimatingFilmClick }
    var isInteracting: Bool { isThumbnailInteraction || lensPopover.isShown }
    var isAnimatingFilm: Bool { filmTransition != nil }
    private var isAnimatingFilmClick: Bool { isAnimatingFilm && transitionFrame == nil }
    var previewFrame: Int? { didSet { if oldValue != previewFrame { needsDisplay = true } } }
    private var activityRail: ActivityRailView?
    private var timelineBottom: CGFloat { visibleFilmHeight + (activityRail == nil ? 0 : 15) }

    func setActivityRail(_ rail: ActivityRailView?) {
        guard activityRail !== rail else { return }
        activityRail?.removeFromSuperview()
        activityRail = rail
        if let rail { addSubview(rail) }
        onHeightChange?(preferredHeight)
        needsLayout = true
        needsDisplay = true
    }
    private var timeline: NSRect { NSRect(x: 0, y: timelineBottom, width: bounds.width, height: 28) }
    private var showsExpandedModeControl: Bool {
        bounds.width >= transport.preferredWidth + (TimelineModeControl.expandedWidth + 20) * 2
    }
    private var transportBottom: CGFloat { timelineBottom + (wantsFilm ? (showsExpandedModeControl ? 4 : 32) : 30) }
    private var transportHeight: CGFloat { 34 }
    var preferredHeight: CGFloat { transportBottom + transportHeight + 7 }
    private static let extraRailHeight: CGFloat = 8
    private static let filmFoot: CGFloat = 6 + extraRailHeight
    private var film: NSRect { filmRect(height: baseFilmHeight) }

    private func filmRect(height: CGFloat) -> NSRect {
        NSRect(x: 12, y: height > 0 ? Self.filmFoot : 0, width: max(0, bounds.width - 24),
               height: max(0, height - Self.filmFoot))
    }
    private var track: NSRect {
        NSRect(x: 12, y: timelineBottom + (hovering ? 6 : 7), width: max(0, bounds.width - 24), height: hovering ? 5 : 3)
    }
    private var seekArea: NSRect {
        // The film and the row above it share one target, with room for vertical drift.
        NSRect(x: 0, y: 0, width: bounds.width,
               height: playbackVisible ? timeline.maxY + 4 : visibleFilmHeight)
    }
    private var virtualTime: Double?
    private var cutTimeline: VirtualCutTimeline?
    private var sourceSegments: [ClosedRange<Int>] = []
    private var sourceSegmentsLocked = false
    private(set) var analysisTimeline: PluginAnalysisTimeline?
    private struct AnalysisDrawing {
        let row: NSRect
        let duration: Double
        let covered: CGPath
        let provisional: CGPath
        let refined: CGPath
    }
    private var analysisDrawing: AnalysisDrawing?
    private var timelineStatus: String?
    private var cutFilmMode: TimelineFilmMode = .overview
    var effectiveFilmMode: TimelineFilmMode { cutTimeline == nil ? filmMode : cutFilmMode }
    private var currentSeconds: Double { virtualTime ?? index?.seconds(forFrame: position) ?? 0 }

    func setCutTimeline(_ timeline: VirtualCutTimeline?) {
        cutTimeline = timeline
        virtualTime = nil
        timelineStatus = nil
        cutFilmMode = .overview
        modeControl.setMode(effectiveFilmMode)
        timelineSlider.setAccessibilityLabel(timeline == nil ? "Video timeline" : "Virtual cut timeline")
        resetFilmstrip()
    }

    func updateVirtualCut(time: Double, span: Int, paused: Bool, previewSettle: Double) {
        guard let cutTimeline else { return }
        let duration = cutTimeline.duration
        virtualTime = time
        updateTimeline(index: nil, duration: duration, paused: paused, previewSettle: previewSettle)
        timelineStatus = "Fragment \(span + 1) / \(cutTimeline.spans.count)"
        let fraction = duration > 0 ? min(1, max(0, time / duration)) : 0
        update(frameCount: 10_001, position: Int((10_000 * fraction).rounded()), cached: [],
               loopA: nil, loopB: nil,
               text: [TimelinePositionText.position(time, duration: duration), timelineStatus].compactMap { $0 }.joined(separator: " · "))
    }

    func showSourceSegments(_ ranges: [ClosedRange<Int>], locked: Bool) {
        sourceSegments = ranges
        sourceSegmentsLocked = locked
        timelineStatus = ranges.isEmpty ? nil : (locked ? "Fragment preview" : "Source with fragments")
    }

    func setAnalysisTimeline(_ timeline: PluginAnalysisTimeline?) {
        guard analysisTimeline != timeline else { return }
        analysisTimeline = timeline
        analysisDrawing = nil
        timelineSlider.setAccessibilityHelp(timeline == nil ? nil : "Analysis results can also be selected in the analysis panel.")
        needsDisplay = true
    }

    private var analysisRow: NSRect {
        NSRect(x: track.minX, y: timelineBottom, width: track.width, height: 4)
    }

    private func isOverAnalysisRow(_ point: NSPoint) -> Bool {
        cutTimeline == nil && analysisTimeline != nil && playbackVisible && duration > 0 && analysisRow.contains(point)
    }

    private func analysisFragment(at point: NSPoint) -> PluginAnalysisTimeline.Fragment? {
        let row = analysisRow
        guard isOverAnalysisRow(point), let analysisTimeline else { return nil }
        let time = Double((point.x - row.minX) / row.width) * duration
        let tolerance = 1.5 * duration / row.width
        var closest: PluginAnalysisTimeline.Fragment?
        var closestDistance = tolerance
        for fragment in analysisTimeline.fragments where fragment.range.lowerBound < duration {
            let distance = max(0, fragment.range.lowerBound - time, time - fragment.range.upperBound)
            if distance < closestDistance || (distance == closestDistance && fragment.refined && closest?.refined != true) {
                closest = fragment
                closestDistance = distance
            }
        }
        return closest
    }

    /// Window coordinates for the real-window analysis timeline benchmark.
    func analysisMarkerPoint(at time: Double, id: String? = nil) -> NSPoint? {
        let row = analysisRow
        let point = NSPoint(x: row.minX + row.width * time / max(0.001, duration), y: row.midY)
        guard let fragment = analysisFragment(at: point), id == nil || id == fragment.id else { return nil }
        return convert(point, to: nil)
    }
    private var filmDisplayTime: Double {
        presentedFilmTime ?? (horizontalFilmScroll ? scrollTime : nil) ?? currentSeconds
    }
    private var usesInlineFilmLens: Bool { cutTimeline == nil && effectiveFilmMode == .lens }

    private var filmLayout: TimelineFilmLayout {
        if let markDrag { return markDrag.layout }
        if usesInlineFilmLens, let layout = inlineFilmPresentation ?? inlineFilmLayout ?? inlineFilmBase, layout.lens.halfWidth * 2 == film.width {
            return layout
        }
        return baseFilmLayout
    }
    private var baseFilmLayout: TimelineFilmLayout {
        let displayedTime = filmClickProjectionCenter ?? filmDisplayTime
        let layoutPhase = usesInlineFilmLens
            ? TimelineFilmLayout.focusLayoutPhase(width: Double(film.width), duration: duration, center: displayedTime,
                                                  interval: lensSeconds) : displayedTime
        let key = [Double(film.width), Double(stripHeight), Double(pictureAspect), duration, layoutPhase,
                   lensSeconds, lensFocus, lensCrop, Double(effectiveFilmMode.rawValue), lensMagnification, lensDensity]
        if cachedFilmLayout == nil || layoutKey != key {
            cachedFilmLayout = makeFilmLayout(center: displayedTime)
            layoutKey = key
        }
        return cachedFilmLayout!
    }
    private func makeFilmLayout(center: Double) -> TimelineFilmLayout {
        TimelineFilmLayout(width: Double(film.width), height: Double(usesInlineFilmLens ? max(1, stripHeight - 6) : stripHeight),
            aspect: Double(pictureAspect),
            duration: duration, center: center, secondsPerThumbnail: lensSeconds, focusFraction: lensFocus,
            cropStrength: lensCrop, mode: effectiveFilmMode, magnification: lensMagnification, outsideDensity: lensDensity,
            usesFocusSamples: usesInlineFilmLens)
    }
    /// The same samples that reveal will draw, without revealing, requesting a read or invalidating the view.
    func prewarmFilmstripTimes(center: Double, includeNavigation: Bool = false) -> [Double] {
        guard filmstripEnabled, !showsFilmstrip, film.width > 0, index?.isExact == true else { return [] }
        let layout = makeFilmLayout(center: center)
        var times: [Double] = []
        for cell in layout.cells.sorted(by: { abs($0.offset - layout.playheadOffset) < abs($1.offset - layout.playheadOffset) }) {
            guard let seconds = cell.seconds else { continue }
            let key = filmImageTime(seconds, exactDetail: cell.isDetail)
            if images[key] == nil, !times.contains(key) { times.append(key) }
        }
        guard includeNavigation else { return times }
        let nearby = Array(missingNavigationPictures(near: center).prefix(2 * NavigationRibbonView.Projection.defaultRadius + 1))
        return Array((times + nearby.filter { !times.contains($0) }).prefix(TimelineFilmLayout.maximumCells))
    }

    private func missingNavigationPictures(near position: Double) -> [Double] {
        missingNavigationPictures(in: navigationSamplePlan(near: position).slots)
    }

    private func missingNavigationPictures(in samples: [NavigationSlot?]) -> [Double] {
        var nearby: [Double] = []
        func append(_ slot: Int) {
            if let key = samples[slot]?.key, images[key] == nil, !nearby.contains(key) { nearby.append(key) }
        }
        let center = samples.count / 2
        append(center)
        for distance in 1...center {
            append(center + distance)
            append(center - distance)
        }
        return nearby
    }
    private var scale: TimelineProjection { filmLayout.lens }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        appearance = NSAppearance(named: .darkAqua)
        filmGlass.isHidden = true
        addSubview(filmGlass)
        filmPictures.wantsLayer = true
        filmPictures.isHidden = true
        filmPictures.paint = { [weak self] in self?.drawFilmPictures() }
        addSubview(filmPictures)
        ink.frame = bounds
        ink.autoresizingMask = [.width, .height]
        ink.paint = { [weak self] in self?.drawSurface() }
        addSubview(ink)
        foldingFilm.wantsLayer = true
        foldingFilm.layer?.masksToBounds = true
        foldingFilm.isHidden = true
        foldingFilm.layer?.addSublayer(foldingPixels)
        foldingFilm.layer?.addSublayer(foldingLabels)
        addSubview(foldingFilm, positioned: .above, relativeTo: ink)
        transport.alphaValue = alwaysControls ? 1 : 0
        addSubview(transport)
        modeControl.alphaValue = transport.alphaValue
        modeControl.setMode(filmMode)
        modeControl.setPinned(filmPinned)
        modeControl.onPin = { [weak self] in self?.toggleFilmPin() }
        modeControl.onSelect = { [weak self] in self?.setFilmMode($0) }
        modeControl.onSettings = { [weak self] in self?.showLensControls() }
        addSubview(modeControl, positioned: .above, relativeTo: transport)
        grip.onResize = { [weak self] delta, end in self?.resizeFilm(by: delta, end: end) }
        grip.onToggle = { [weak self] in
            guard let self, offersExpansion else { return }
            clearHover()
            expansionHeight = expansionHeight > 0 ? 0 : FilmstripExpansion.rowHeight
            refreshExpansion()
        }
        addSubview(grip)
        let holdChanged: () -> Void = { [weak self] in
            self?.showControls(); self?.scheduleControlHide(); self?.updateDesiredImages(); self?.onEnterExit?()
        }
        transport.onHold = holdChanged
        modeControl.onHold = holdChanged
        transport.setAccessibilityHidden(!alwaysControls)
        modeControl.setAccessibilityHidden(!alwaysControls)
        timelineSlider.setAccessibilityElement(true)
        timelineSlider.setAccessibilityLabel("Video timeline")
        timelineSlider.setAccessibilityRole(.slider)
        timelineSlider.setAccessibilityMinValue(0)
        timelineSlider.focusRingType = .exterior
        addSubview(timelineSlider, positioned: .below, relativeTo: transport)
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    isolated deinit { inlineDecodeDelay?.cancel(); inlineFilmAnimation?.invalidate(); hideControls?.cancel(); thumbnailDwell?.cancel(); hideFilmWork?.cancel(); scrollRest?.cancel(); filmTransition?.invalidate() }

    private func refreshExpansion() {
        onHeightChange?(preferredHeight)
        needsLayout = true
        needsDisplay = true
        updateDesiredImages()
    }

    private func resizeFilm(by delta: CGFloat, end: Bool) {
        guard offersExpansion else { return }
        if resizeStart == nil {
            resizeStart = (stripHeight, expansionHeight)
            stopFilmTransition()
            clearHover()
            cancelFilmstripRequests()
        }
        guard let resizeStart else { return }
        let total = max(36, (resizeStart.height + resizeStart.extra + delta).rounded())
        // A double-click can open the second row at any base height. On the way down,
        // close that row before shrinking the primary one.
        let baseLimit = resizeStart.extra > 0 && delta <= 0 ? resizeStart.height : 96
        stripHeight = min(baseLimit, total)
        expansionHeight = min(FilmstripExpansion.rowHeight, total - stripHeight)
        if end {
            self.resizeStart = nil
            expansionHeight = expansionHeight >= FilmstripExpansion.rowHeight / 2 ? FilmstripExpansion.rowHeight : 0
            UserDefaults.standard.set(Double(stripHeight), forKey: "timeline-film-height")
            updateFilmPointer(window?.mouseLocationOutsideOfEventStream)
        }
        refreshExpansion()
    }

    private func cancelExpansionInput() {
        if let resizeStart {
            stripHeight = resizeStart.height
            expansionHeight = resizeStart.extra
            self.resizeStart = nil
            needsLayout = true
        }
        grip.cancel()
        expansionPress = nil
        expansionHover = nil
    }

    override func layout() {
        super.layout()
        if let base = inlineFilmBase, base.lens.halfWidth * 2 != film.width { clearInlineFilmLens() }
        timelineSlider.frame = wantsFilm
            ? NSRect(x: track.minX, y: 0, width: track.width, height: film.minY)
            : timeline
        timelineSlider.setAccessibilityHidden(!playbackVisible && !showsFilmstrip)
        grip.isHidden = !offersExpansion
        grip.frame = NSRect(x: bounds.midX - 42, y: film.maxY + expansionHeight,
                            width: 84, height: FilmstripExpansion.gripHeight)
        filmGlass.frame = NSRect(x: 8, y: 0, width: max(0, bounds.width - 16), height: visibleFilmHeight)
        filmGlass.isHidden = !showsFilmstrip || usesInlineFilmLens
        if collapsingFilm == nil {
            filmPictures.frame = NSRect(x: 0, y: 0, width: bounds.width, height: visibleFilmHeight)
            filmPictures.isHidden = !showsFilmstrip
        }
        let width = transport.fittingWidth(max(0, bounds.width - 24))
        activityRail?.frame = NSRect(x: track.minX, y: visibleFilmHeight, width: track.width, height: 15)
        transport.frame = NSRect(x: ((bounds.width - width) / 2).rounded(), y: transportBottom,
                                 width: width, height: transportHeight)
        if !showsFilmstrip, let focus = window?.firstResponder as? NSView, focus.isDescendant(of: modeControl) {
            window?.makeFirstResponder(transport.keyboardButtons[0])
        }
        modeControl.isHidden = !showsFilmstrip
        modeControl.setCompact(!showsExpandedModeControl)
        let modeWidth = min(showsExpandedModeControl ? TimelineModeControl.expandedWidth : TimelineModeControl.compactWidth,
                            max(0, bounds.width - 24))
        modeControl.frame = NSRect(x: bounds.width - modeWidth - 12,
            y: showsExpandedModeControl ? transportBottom + 3 : timelineBottom + 4,
            width: modeWidth, height: showsExpandedModeControl ? 28 : 26)
        transport.layoutSubtreeIfNeeded()
        onHeightChange?(preferredHeight)
        updateDesiredImages()
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }
    /// The player leaves an 8 pt inset below the bar. Once revealed, both rows
    /// and the controls hold the panel open as the pointer moves between them.
    func isInRevealZone(_ pointInWindow: NSPoint?) -> Bool {
        isInRevealZone(pointInWindow, includesFoldedFilm: !filmAutoRevealSuppressed)
    }

    private func isInRevealZone(_ pointInWindow: NSPoint?, includesFoldedFilm: Bool) -> Bool {
        guard let pointInWindow else { return false }
        let point = convert(pointInWindow, from: nil)
        guard bounds.minX <= point.x, point.x < bounds.maxX, point.y >= -8 else { return false }
        let controlsTop = playbackVisible ? seekArea.maxY : (showsFilmstrip ? visibleFilmHeight + 24 : 16)
        let revealTop = includesFoldedFilm && filmstripEnabled ? max(controlsTop, stripHeight + Self.extraRailHeight) : controlsTop
        if point.y < revealTop { return true }
        guard playbackVisible else { return false }
        return point.y < timeline.maxY || isOverControls(point)
    }

    private func isOverControls(_ point: NSPoint) -> Bool {
        (!modeControl.isHidden && modeControl.alphaValue > 0.01 && modeControl.frame.contains(point)) ||
            (transport.alphaValue > 0.01 && transport.occupiedRects.contains { $0.contains(point) })
    }

    func overlapsPlaybackControls(_ rectInWindow: NSRect) -> Bool {
        guard !isHidden, playbackVisible else { return false }
        let rect = convert(rectInWindow, from: nil)
        return transport.frame.intersects(rect) || (showsFilmstrip && modeControl.frame.intersects(rect))
    }

    func updateFilmPointer(_ pointInWindow: NSPoint?) {
        if filmAutoRevealSuppressed, !isInRevealZone(pointInWindow, includesFoldedFilm: true) {
            filmAutoRevealSuppressed = false
        }
        if isInRevealZone(pointInWindow) {
            filmAwaitsPointer = false
            hideFilmWork?.cancel(); hideFilmWork = nil
            if filmstripEnabled, !filmAutoRevealSuppressed, !filmPinned, !prefersMiniFilmstrip { setFilmRevealed(true) }
        } else if !filmAwaitsPointer, cutTimeline == nil, sourceSegments.isEmpty,
                  !filmPinned, !isInteracting, !hasKeyboardFocus, filmRevealed, hideFilmWork == nil {
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                hideFilmWork = nil
                if !isInteracting, !hasKeyboardFocus {
                    setPlaybackControlsVisible(false)
                    setFilmRevealed(false)
                }
            }
            hideFilmWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
        }
    }
    func setFilmRevealed(_ shown: Bool, force: Bool = false, previouslyVisible: Bool? = nil) {
        guard force || filmRevealed != shown else { return }
        if !shown {
            filmAwaitsPointer = false
            hideFilmWork?.cancel(); hideFilmWork = nil
        }
        let wasVisible = previouslyVisible ?? showsFilmstrip
        let willBeVisible = filmstripEnabled && (shown || filmPinned)
        let handoffWidth = wasVisible != willBeVisible ? filmstripHandoffWidth?(willBeVisible) : nil
        if wasVisible && !willBeVisible {
            animateFold(handoffWidth: handoffWidth)
        }
        filmRevealed = shown
        onFilmVisibilityChange?(showsFilmstrip)
        if !showsFilmstrip {
            cancelExpansionInput()
            filmClickProjectionCenter = nil
            cancelCutEdgeGesture()
            cancelMarkDrag()
            stopFilmTransition()
            cancelFilmScroll()
            clearHover()
            onFilmstripFold?()
            cancelFilmstripRequests()
        }
        onHeightChange?(preferredHeight)
        needsLayout = true; needsDisplay = true
        layoutSubtreeIfNeeded(); updateDesiredImages()
        if !wasVisible && showsFilmstrip {
            if let handoffWidth { animateHandoff(from: handoffWidth) }
            else { animateUnfold() }
        }
    }

    private func animateHandoff(from width: CGFloat) {
        let wasCollapsing = collapsingFilm != nil
        let interruptedWidth = wasCollapsing ? filmPictures.layer?.mask?.presentation()?.bounds.width : nil
        finishFold()
        if wasCollapsing { layoutSubtreeIfNeeded() }
        let duration = FilmstripHandoff.duration
        guard duration > 0, window?.occlusionState.contains(.visible) == true,
              let layer = filmPictures.layer, layer.bounds.width > 0 else { return }
        for surface in [layer, ink.layer, filmGlass.layer] {
            surface?.removeAnimation(forKey: "film-rise")
            surface?.removeAnimation(forKey: "film-reveal")
        }
        let fullWidth = layer.bounds.width
        FilmstripHandoff.animateWidth(of: layer, from: min(fullWidth, interruptedWidth ?? width), to: fullWidth,
                                      duration: duration)
        FilmstripHandoff.reveal(layer, from: 0.72, duration: duration)
        FilmstripHandoff.reveal(filmGlass.layer, from: 0.3, duration: duration)
    }

    private func animateUnfold() {
        finishFold()
        let duration = Chrome.Motion.duration(0.17)
        guard duration > 0, window != nil else { return }
        let rise = CABasicAnimation(keyPath: "transform.translation.y")
        rise.fromValue = -3
        rise.toValue = 0
        rise.duration = duration
        rise.timingFunction = CAMediaTimingFunction(name: .easeOut)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.30
        fade.toValue = 1
        fade.duration = duration
        for layer in [filmPictures.layer, ink.layer, filmGlass.layer].compactMap({ $0 }) {
            layer.add(rise, forKey: "film-rise")
            layer.add(fade, forKey: "film-reveal")
        }
    }

    private func animateFold(handoffWidth: CGFloat?) {
        let layer = filmPictures.layer
        let width = layer?.mask?.presentation()?.bounds.width ?? filmPictures.bounds.width
        let opacity = layer?.presentation()?.opacity ?? 1
        finishFold()
        let duration = handoffWidth == nil ? Chrome.Motion.duration(0.15) : FilmstripHandoff.duration
        guard duration > 0, window != nil, let layer else { return }
        if let handoffWidth, !filmPictures.isHidden, width > 1 {
            // Keep the real picture surface in place while the controls switch.
            // Layout may shrink the parent immediately and would otherwise clear this backing store.
            collapsingFilm = (cutEdgeGesture?.layout ?? filmLayout, filmRect(height: stripHeight + Self.extraRailHeight))
            FilmstripHandoff.animateWidth(of: layer, from: width, to: min(width, handoffWidth), duration: duration)
            fadeFold(on: layer, from: opacity, duration: duration)
            return
        }
        guard let contents = layer.contents, let snapshot = foldingFilm.layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        foldingFilm.frame = filmPictures.frame
        foldingPixels.frame = filmPictures.frame
        foldingPixels.contents = contents
        foldingLabels.frame = ink.frame
        foldingLabels.contents = ink.layer?.contents
        foldingFilm.isHidden = false
        fadeFold(on: snapshot, from: opacity, duration: duration)
        CATransaction.commit()
    }

    private func fadeFold(on layer: CALayer, from opacity: Float, duration: TimeInterval) {
        let generation = foldGeneration
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = opacity
        fade.toValue = 0
        fade.duration = duration
        fade.timingFunction = FilmstripHandoff.timing
        fade.fillMode = .forwards
        fade.isRemovedOnCompletion = false
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.foldGeneration == generation else { return }
                self.finishFold()
            }
        }
        layer.add(fade, forKey: "film-fold-opacity")
        CATransaction.commit()
    }

    private func finishFold() {
        foldGeneration += 1
        foldingFilm.isHidden = true
        foldingFilm.layer?.removeAnimation(forKey: "film-fold-opacity")
        foldingPixels.contents = nil
        foldingLabels.contents = nil
        if collapsingFilm != nil {
            collapsingFilm = nil
            filmPictures.isHidden = !showsFilmstrip
            needsLayout = true
        }
        filmPictures.layer?.removeAnimation(forKey: "film-fold-opacity")
        filmPictures.layer?.mask = nil
        filmPictures.layer?.removeAnimation(forKey: FilmstripHandoff.opacityKey)
        filmGlass.layer?.removeAnimation(forKey: FilmstripHandoff.opacityKey)
    }
    func toggleFilmVisibility() {
        if !filmstripEnabled { stripHeight = Self.defaultFilmHeight; UserDefaults.standard.set(Double(stripHeight), forKey: "timeline-film-height") }
        if showsFilmstrip {
            filmPinned = false; UserDefaults.standard.set(false, forKey: "timeline-film-pinned")
            filmAutoRevealSuppressed = true; setFilmRevealed(false, force: true, previouslyVisible: true)
        } else {
            filmAutoRevealSuppressed = false
            filmAwaitsPointer = true
            setFilmRevealed(true)
        }
        onEnterExit?()
    }
    func toggleFilmPin() {
        let wasVisible = showsFilmstrip
        if !filmstripEnabled { stripHeight = Self.defaultFilmHeight; UserDefaults.standard.set(Double(stripHeight), forKey: "timeline-film-height") }
        filmPinned.toggle(); UserDefaults.standard.set(filmPinned, forKey: "timeline-film-pinned")
        filmAutoRevealSuppressed = false
        setFilmRevealed(filmPinned, force: true, previouslyVisible: wasVisible)
        onEnterExit?()
    }

    func foldForMiniFilmstrip() {
        guard showsFilmstrip else { return }
        if filmPinned {
            filmPinned = false
            UserDefaults.standard.set(false, forKey: "timeline-film-pinned")
        }
        setFilmRevealed(false, force: true, previouslyVisible: true)
    }
    func revealPlaybackControls() { showControls() }
    func setFilmMode(_ mode: TimelineFilmMode, save: Bool = true) {
        guard effectiveFilmMode != mode else { return }
        filmClickProjectionCenter = nil
        cancelMarkDrag()
        stopFilmTransition()
        cancelCutEdgeGesture()
        drag = nil; cancelFilmScroll()
        clearHover()
        if cutTimeline == nil {
            filmMode = mode
            if save { UserDefaults.standard.set(mode.rawValue, forKey: "timeline-film-mode") }
        } else { cutFilmMode = mode }
        modeControl.setMode(mode)
        cancelExpansionInput()
        needsLayout = true
        onHeightChange?(preferredHeight)
        requestedTimes = []; updateDesiredImages(); needsDisplay = true
        onEnterExit?()
    }
    func configureLens(seconds: Double, focus: Double, crop: Double, magnification: Double? = nil,
                       density: Double? = nil, save: Bool = true) {
        filmClickProjectionCenter = nil
        stopFilmTransition()
        clearInlineFilmLens()
        lensSeconds = seconds.isFinite ? min(30, max(0.1, seconds)) : 1
        lensFocus = focus.isFinite ? min(0.75, max(0.08, focus)) : 0.3
        let crop = crop.isFinite ? min(1, max(0, crop)) : 0.7
        if lensCrop != crop {
            lensCrop = crop
            onThumbnailFitChange?(lensCrop, thumbnailStretch)
        }
        if let magnification { lensMagnification = magnification.isFinite ? min(3.8, max(1, magnification)) : 2.75 }
        if let density {
            lensDensity = density.isFinite ? min(TimelineFilmLayout.maximumOutsideDensity, max(0.5, density)) : 2.75
        }
        if save { saveLensPreferences() }
        requestedTimes = []; updateDesiredImages(); needsDisplay = true
    }
    private func configureThumbnailStretch(_ value: Double) {
        let value = min(1, max(0, value))
        guard value != thumbnailStretch else { return }
        thumbnailStretch = value
        UserDefaults.standard.set(value, forKey: "timeline-thumbnail-stretch")
        onThumbnailFitChange?(lensCrop, thumbnailStretch)
        needsDisplay = true
    }

    func setMiniFilmSize(width: Double, height: Double) {
        let size = CGSize(width: width, height: height)
        guard size != miniFilmSize else { return }
        miniFilmSize = size
        (lensPopover.contentViewController as? TimelineLensControls)?.setMiniSize(width: width, height: height)
    }
    private func saveLensPreferences() {
        for (key, value) in [("timeline-lens-seconds", lensSeconds), ("timeline-lens-focus", lensFocus),
                             ("timeline-lens-crop", lensCrop), ("timeline-lens-magnification", lensMagnification),
                             ("timeline-lens-density", lensDensity)] {
            if UserDefaults.standard.object(forKey: key) == nil || UserDefaults.standard.double(forKey: key) != value {
                UserDefaults.standard.set(value, forKey: key)
            }
        }
    }
    func configureFilmHeight(_ height: Double, save: Bool = true) {
        guard height.isFinite else { return }
        let value = CGFloat(min(96, max(36, height))).rounded()
        guard value != stripHeight else { return }
        applyFilmHeight(value, save: save)
    }
    func setPlaybackControlsVisible(_ shown: Bool) {
        let shown = shown || retainsPlaybackControls
        guard playbackVisible != shown else {
            if shown { showControls() }
            return
        }
        playbackVisible = shown
        timelineSlider.setAccessibilityHidden(!shown && !showsFilmstrip)
        window?.invalidateCursorRects(for: self)
        if shown { showControls() }
        else {
            clearHover()
            hideControls?.cancel()
            setTransportVisible(false)
        }
        needsDisplay = true
    }

    func containsKeyboardFocus(_ responder: NSResponder?) -> Bool {
        (responder as? NSView)?.isDescendant(of: self) == true
    }

    func nextKeyboardControl(after responder: NSResponder?, reverse: Bool) -> NSView? {
        var controls: [NSView] = transport.keyboardButtons
        if timelineSlider.acceptsFirstResponder { controls.insert(timelineSlider, at: 1) }
        if let activityRail, activityRail.acceptsFirstResponder { controls.append(activityRail) }
        if offersExpansion { controls.append(grip) }
        if showsFilmstrip { controls.append(contentsOf: modeControl.keyboardControls) }
        if let index = controls.firstIndex(where: { $0 === responder }) {
            let next = index + (reverse ? -1 : 1)
            return controls.indices.contains(next) ? controls[next] : nil
        }
        return reverse ? controls.last : controls.first
    }

    func handleKeyboardControl(_ event: NSEvent, responder: NSView) -> Bool {
        if let activityRail, responder === activityRail {
            if event.keyCode == 123 { _ = activityRail.accessibilityPerformDecrement(); return true }
            if event.keyCode == 124 { _ = activityRail.accessibilityPerformIncrement(); return true }
        }
        if responder === timelineSlider {
            if event.keyCode == 123 { _ = timelineSlider.accessibilityPerformDecrement(); return true }
            if event.keyCode == 124 { _ = timelineSlider.accessibilityPerformIncrement(); return true }
        }
        if modeControl.handleArrow(event, responder: responder) { return true }
        if let button = responder as? NSButton, [36, 49, 76].contains(event.keyCode) {
            if !event.isARepeat { button.performClick(nil) }
            return true
        }
        return false
    }
    func updateTimeline(index: FrameIndex?, duration: Double, paused: Bool,
                        uprightSize: CGSize? = nil, geometry: DisplayGeometry = .identity, previewSettle: Double = 0.25) {
        if self.duration != duration || self.index?.isExact != index?.isExact { clearInlineFilmLens() }
        if !paused || self.duration != duration || self.index?.isExact != index?.isExact {
            filmClickProjectionCenter = nil
        }
        self.index = index
        filmSettle = max(0, previewSettle)
        pictureGeometry = geometry
        if let uprightSize, uprightSize.height > 0 {
            let aspect = geometry.aspect(of: uprightSize)
            pictureAspect = aspect.isFinite && aspect > 0 ? aspect : 16.0 / 9
        }
        self.duration = duration.isFinite ? max(0, duration) : 0
        let newlyPaused = paused && !self.paused
        self.paused = paused
        if newlyPaused { requestedTimes = [] }
    }
    func update(frameCount: Int, position: Int, cached: [ClosedRange<Int>], loopA: Int?, loopB: Int?,
                marks: [ClosedRange<Int>] = [], leadIns: [ClosedRange<Int>] = [], openMark: Int? = nil, text: String) {
        if position != self.position { filmClickProjectionCenter = nil }
        self.frameCount = frameCount; self.position = position; self.cached = cached
        if let transitionFrame, position != transitionFrame { stopFilmTransition() }
        self.loopA = loopA; self.loopB = loopB; self.marks = marks; self.leadIns = leadIns; self.openMark = openMark
        frameDescription = text
        updateTimelineAccessibilityDescription()
        updateDesiredImages()
        if playbackVisible || wantsFilm { needsDisplay = true }
    }

    func setPendingPicture(_ frame: Int?) {
        guard pendingPicture != frame else { return }
        pendingPicture = frame
        updateTimelineAccessibilityDescription()
        if playbackVisible || wantsFilm { needsDisplay = true }
    }

    private func updateTimelineAccessibilityDescription() {
        let description = pendingPicture == nil ? frameDescription : "\(frameDescription) · Waiting for picture"
        timelineSlider.setAccessibilityValueDescription(description)
    }
    private func seekFromAccessibility(to seconds: Double) -> Bool {
        guard seconds.isFinite, let onFilmSeek else { return false }
        let target = min(duration, max(0, seconds))
        guard target != currentSeconds else { return false }
        cancelFilmScroll()
        stopFilmTransition()
        onFilmSeek(target)
        NSAccessibility.post(element: timelineSlider, notification: .valueChanged)
        return true
    }

    /// Bucket storyboard samples by time and ordinary video samples by their reusable keyframe.
    private func imageTime(_ seconds: Double) -> Double {
        if let cutTimeline, let location = cutTimeline.location(at: seconds) {
            let span = cutTimeline.spans[location.spanIndex]
            // A bucket can straddle a join. Keep its representative on the same side as its cell.
            return max(span.cutStart, min(span.cutEnd.nextDown, (seconds * 10).rounded() / 10))
        }
        if samplesFilmstripByTime { return min(duration.nextDown, (seconds * 10).rounded() / 10) }
        guard let index, index.isExact else { return (seconds * 10).rounded() / 10 }
        return index.seconds(forFrame: index.keyframe(atOrBefore: index.frameNumber(forSeconds: seconds)))
    }
    private func filmImageTime(_ seconds: Double, exactDetail: Bool) -> Double {
        if exactDetail, cutTimeline == nil, !samplesFilmstripByTime, let index, index.isExact {
            return index.seconds(forFrame: index.frameNumber(forSeconds: seconds))
        }
        return imageTime(seconds)
    }
    /// An approximate picture never enters the cache under the target timestamp.
    /// This keeps the exact request eligible, including after a cold read yields to playback.
    private func focusPicture(at time: Double, tolerance: Double) -> NSImage? {
        let exact = filmImageTime(time, exactDetail: true)
        if let picture = images[exact]?.picture { return picture }
        var nearest = imageTime(time)
        var distance = images[nearest] == nil ? Double.infinity : abs(nearest - time)
        for candidate in imageOrder {
            let delta = abs(candidate - time)
            if delta < distance && delta <= tolerance {
                nearest = candidate
                distance = delta
            }
        }
        return images[nearest]?.picture
    }

    private func updateDesiredImages() {
        guard resizeStart == nil else { return }
        guard allowsReadyFilmstripRequests, film.width > 0, virtualTime != nil || (index?.frameCount ?? 0) > 0 else {
            cancelFilmstripRequests(); return
        }
        // Warm the final layout. A paused lens click can keep the original projection.
        let layout: TimelineFilmLayout
        if let base = inlineFilmBase, inlineDecodeDelay != nil {
            // Expanding a ready tile is purely visual until the pointer settles.
            layout = base
        } else if presentedFilmTime != nil && filmClickProjectionCenter == nil {
            layout = makeFilmLayout(center: currentSeconds)
        } else {
            layout = inlineFilmLayout ?? filmLayout
        }
        var times: [Double] = []
        let playheadOffset = filmClickProjectionCenter == nil ? layout.playheadOffset : layout.lens.offset(for: currentSeconds)
        let hoverID = inlineFilmCell
        let targetPriority = inlineDecodeDelay == nil && (isInlineFilmLensOpen || inlineFilmFine != nil)
        func priority(_ cell: TimelineFilmLayout.Cell) -> (Int, Double) {
            if targetPriority, cell.id == hoverID { return (0, 0) }
            if cell.isHoverDetail, let x = filmPointer?.x { return (1, abs(cell.offset - Double(x - film.midX))) }
            return (2, abs(cell.offset - playheadOffset))
        }
        func append(_ key: Double) {
            if !times.contains(key) { times.append(key) }
        }
        let ordered = layout.cells.sorted { priority($0) < priority($1) }
        let upper = offersExpansion && expansionHeight > 0
            ? expansion.times.sorted { abs($0 - currentSeconds) < abs($1 - currentSeconds) } : []
        // Prioritize the pointer, then fill gaps in both rows before refining distant details.
        if targetPriority, let target = ordered.first, let time = target.seconds, target.id == hoverID {
            append(filmImageTime(time, exactDetail: true))
        }
        // Only spend spare batch slots on keyframes. A paused view may have no future
        // timeline tick to pick up an exact sample truncated from this request.
        let spare = TimelineFilmLayout.maximumCells - ordered.count - upper.count
        for time in upper.prefix(max(0, spare)) where focusPicture(at: time, tolerance: lensSeconds * 2) == nil {
            append(imageTime(time))
        }
        for i in 0..<max(ordered.count, upper.count) {
            if i < ordered.count, let time = ordered[i].seconds {
                append(filmImageTime(time, exactDetail: ordered[i].isDetail))
            }
            if i < upper.count { append(filmImageTime(upper[i], exactDetail: true)) }
        }
        let missing = Array(times.lazy.filter { self.images[$0] == nil }.prefix(TimelineFilmLayout.maximumCells))
        if missing != requestedTimes, cutTimeline == nil, (isAnimatingFilmClick || filmSettle > 0),
           missing != requestedReadyTimes,
           let onReadyFilmstripRequest {
            requestedReadyTimes = missing
            onReadyFilmstripRequest(missing)
        }
        guard !isAnimatingFilmClick, missing != requestedTimes else { return }
        requestedTimes = missing
        // Keep the latest batch without postponing its deadline during playback or scrubbing.
        guard thumbnailDwell == nil else { return }
        // A moving playhead supersedes queued samples. A read already in flight may finish and enter the cache.
        if isContinuousSeek { onFilmstripRequest?([]) }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            thumbnailDwell = nil
            guard allowsVisibleFilmstripRequests else {
                requestedTimes = []; return
            }
            onFilmstripRequest?(requestedTimes)
        }
        thumbnailDwell = work
        // Reuses the network preview's established dwell; no timer runs once this request fires.
        DispatchQueue.main.asyncAfter(deadline: .now() + filmSettle, execute: work)
    }
    private func cancelFilmstripRequests() {
        thumbnailDwell?.cancel(); thumbnailDwell = nil
        requestedTimes = []
        requestedReadyTimes = []
        onFilmstripRequest?([])
    }
    func setFilmstripImage(_ image: CGImage, seconds: Double) {
        navigationPictureCache = nil
        let thumbnail = NSImage(cgImage: image, size: .zero)
        images[seconds] = (thumbnail, image)
        if let span = cutTimeline?.location(at: seconds)?.spanIndex, cutPosters[span] == nil {
            storeCutPoster(thumbnail, span: span)
        }
        imageOrder.removeAll { $0 == seconds }; imageOrder.append(seconds)
        // Two bounded screenfuls; decoder concurrency is still one.
        while imageOrder.count > TimelineFilmLayout.maximumCells * 2 { images[imageOrder.removeFirst()] = nil }
        if !showsFilmstrip, let navigationJourney {
            onNavigationPicturesChanged?(navigationProjection(near: navigationJourney.target))
        }
        // A completion already in flight may arrive after folding. Keep it cached without waking the view.
        guard wantsFilm, !isHidden, alphaValue > 0.01,
              window?.occlusionState.contains(.visible) == true else { return }
        needsDisplay = true
        // Sprite tiles can arrive in quick succession. Let AppKit coalesce their invalidations.
        // Ordinary paused video may have no subsequent input event to refresh its backing store.
        if !samplesFilmstripByTime, !isAnimatingFilmClick, !isHidden, alphaValue > 0.01, window != nil { displayIfNeeded() }
    }
    func cachedSeekThumbnails(from origin: Double, to target: Double) -> [CGImage] {
        let low = min(origin, target), high = max(origin, target)
        let times = images.keys.filter { $0 > low && $0 < high }.sorted()
        let count = min(times.count, 3)
        guard count >= 2 else { return [] }
        return (0..<count).compactMap { slot in
            let index = (2 * slot + 1) * times.count / (2 * count)
            let offset = target > origin ? index : times.count - 1 - index
            return images[times[offset]]?.source
        }
    }

    private struct NavigationSlot: Equatable {
        let time: Double
        let key: Double
    }
    private var navigationPictureCache: (slots: [NavigationSlot?], projection: NavigationRibbonView.Projection)?

    private func navigationSamplePlan(near target: Double) -> (slots: [NavigationSlot?], fraction: Double, times: [Double?]) {
        let position = max(0, min(target, duration.nextDown))
        let stride = navigationScale.stride
        let center = navigationSampleRadius
        // The clip can pass the center of a partially visible edge cell. Keep one
        // neighboring time on each side to interpolate that edge without loading another image.
        let offsets = -(center + 1)...(center + 1)
        let times: [Double?]
        let slots: [NavigationSlot?]
        if cutTimeline == nil, !samplesFilmstripByTime, let index, index.isExact,
           index.frameCount > 0, index.keyframes.count != index.frameCount {
            let keys = index.keyframes
            let roundedFrame = index.frameNumber(forSeconds: position)
            let frame = index.seconds(forFrame: roundedFrame) > position ? max(0, roundedFrame - 1) : roundedFrame
            let ordinal = index.keyframeOffset(atOrBefore: frame)
            let anchor = ordinal / stride * stride
            times = offsets.map { offset in
                let key = anchor + offset * stride
                guard keys.indices.contains(key) else { return nil }
                return index.seconds(forFrame: keys[key])
            }
            slots = times.dropFirst().dropLast().map { $0.map { NavigationSlot(time: $0, key: $0) } }
        } else {
            // A fixed cadence keeps the window stable through storyboard and cut updates.
            let step = Double(stride)
            let anchor = floor(position / step) * step
            times = offsets.map { offset in
                let time = anchor + Double(offset) * step
                return time >= 0 && time < duration ? time : nil
            }
            slots = times.dropFirst().dropLast().map { $0.map { NavigationSlot(time: $0, key: imageTime($0)) } }
        }
        let lower = slots[center]?.time ?? position
        let upper = slots[center + 1]?.time ?? duration
        let fraction = upper > lower ? min(1, max(0, (position - lower) / (upper - lower))) : 0
        return (slots, fraction, times)
    }

    func navigationProjection(near target: Double) -> NavigationRibbonView.Projection {
        let (slots, fraction, times) = navigationSamplePlan(near: target)
        if let cached = navigationPictureCache, cached.slots == slots, cached.projection.sampleTimes == times {
            var projection = cached.projection
            projection.fraction = fraction
            return projection
        }
        let pictures = slots.enumerated().map { (index, slot) -> NSImage? in
            guard let slot else { return nil }
            if let picture = images[slot.key]?.picture { return picture }

            // Keep a ready fallback within this cell's time interval and on its side of a cut.
            let previous = index > 0 ? slots[index - 1]?.time : nil
            let next = index + 1 < slots.count ? slots[index + 1]?.time : nil
            let start = previous.map { ($0 + slot.time) / 2 } ?? max(0, slot.time - 0.5)
            let end = next.map { (slot.time + $0) / 2 } ?? min(duration, slot.time + 0.5)
            let span = cutTimeline?.location(at: slot.time)?.spanIndex
            var nearest: Double?
            for cached in images.keys where cached >= start && cached < end {
                guard span == cutTimeline?.location(at: cached)?.spanIndex else { continue }
                if let best = nearest, (abs(best - slot.time), best) <= (abs(cached - slot.time), cached) { continue }
                nearest = cached
            }
            if let nearest { return images[nearest]?.picture }
            return span.flatMap { cutPosters[$0] }
        }
        let projection = NavigationRibbonView.Projection(pictures: pictures, fraction: fraction,
                                                         missingTimes: missingNavigationPictures(in: slots),
                                                         placeholderIndices: Set(slots.indices.filter { slots[$0] != nil && pictures[$0] == nil }),
                                                         sampleTimes: times)
        navigationPictureCache = (slots, projection)
        return projection
    }

    func resetFilmstrip() {
        cancelExpansionInput()
        finishFold()
        navigationPictureCache = nil
        filmClickProjectionCenter = nil
        cancelCutEdgeGesture()
        cancelMarkDrag()
        stopFilmTransition()
        thumbnailDwell?.cancel(); thumbnailDwell = nil
        images.removeAll(); imageOrder.removeAll(); requestedTimes = []; requestedReadyTimes = []
        cutPosters.removeAll(); cutPosterOrder.removeAll()
        drag = nil; overviewDrag = false
        clearHover()
        cancelFilmScroll()
        needsDisplay = true
    }
    func hasCutPoster(_ span: Int) -> Bool { cutPosters[span] != nil }

    func invalidateCutPreviews(for source: VirtualCutSource) {
        guard let timeline = cutTimeline else { return }
        func matches(_ span: Int) -> Bool { timeline.spans.indices.contains(span) && timeline.spans[span].source == source }
        for time in imageOrder where timeline.location(at: time).map({ matches($0.spanIndex) }) == true {
            images.removeValue(forKey: time)
        }
        imageOrder.removeAll { images[$0] == nil }
        for span in cutPosterOrder where matches(span) { cutPosters.removeValue(forKey: span) }
        cutPosterOrder.removeAll { cutPosters[$0] == nil }
        navigationPictureCache = nil
        cancelFilmstripRequests()
        needsDisplay = true
    }

    func setCutPoster(_ image: CGImage, span: Int) {
        guard cutPosters[span] == nil else { return }
        navigationPictureCache = nil
        storeCutPoster(NSImage(cgImage: image, size: .zero), span: span)
        if showsFilmstrip { needsDisplay = true }
        else if let navigationJourney { onNavigationPicturesChanged?(navigationProjection(near: navigationJourney.target)) }
    }

    private func storeCutPoster(_ image: NSImage, span: Int) {
        cutPosters[span] = image
        cutPosterOrder.append(span)
        if cutPosterOrder.count > TimelineFilmLayout.maximumCells {
            cutPosters[cutPosterOrder.removeFirst()] = nil
        }
    }
    func filmstripSourceChanged() {
        clearInlineFilmLens()
        thumbnailDwell?.cancel(); thumbnailDwell = nil
        requestedTimes = []
        updateDesiredImages()
    }
    func cancelInteraction() {
        cancelExpansionInput()
        filmClickProjectionCenter = nil
        cancelCutEdgeGesture()
        cancelMarkDrag()
        stopFilmTransition()
        drag = nil; overviewDrag = false
        clearHover()
        cancelFilmScroll()
        updateFilmPointer(nil)
        cancelFilmstripRequests()
        scheduleControlHide()
        needsDisplay = true
    }
    func refreshVisibility() {
        if window?.occlusionState.contains(.visible) != true || alphaValue <= 0.01 {
            clearHover()
            finishFold()
            cancelExpansionInput()
            cancelCutEdgeGesture()
            cancelMarkDrag()
            stopFilmTransition()
            cancelFilmScroll()
            cancelFilmstripRequests(); hideControls?.cancel()
        } else { updateDesiredImages() }
    }
    private func x(for frame: Int) -> CGFloat {
        let fraction = index.map { duration > 0 ? $0.seconds(forFrame: frame) / duration : 0 }
            ?? Double(frame) / Double(max(frameCount - 1, 1))
        return track.minX + track.width * CGFloat(min(1, max(0, fraction)))
    }
    private func drawSurface() {
        guard wantsFilm || playbackVisible else { return }
#if DEBUG
        let measured = timelineWorkBench
        let started = measured.map { _ in StartupTrace.threadCPU() } ?? 0
        defer { measured?.surfacePaint.append(StartupTrace.threadCPU() - started) }
#endif
        if !wantsFilm {
            NSColor(white: 0, alpha: 0.58).setFill()
            let plate = NSRect(x: 0, y: 0, width: bounds.width, height: timeline.maxY)
            NSBezierPath(roundedRect: plate, xRadius: 8, yRadius: 8).fill()
        }
        if wantsFilm, duration > 0 { drawFilm() }
        if playbackVisible { drawAnalysisTimeline() }
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular),
                                                  .foregroundColor: NSColor(white: 1, alpha: 0.84)]
        if wantsFilm {
            drawFilmDetails(attributes: attrs)
            return
        }
        guard playbackVisible else { return }
        drawPositionRanges(in: track)
        let text = if let pendingPicture {
            "→ \(pendingPicture.formatted())"
        } else if cutTimeline != nil, let timelineStatus {
            "\(timelineStatus) · \(TimelinePositionText.position(currentSeconds, duration: duration))"
        } else { timelineStatus ?? compactTime(currentSeconds) }
        let time = text as NSString
        let labelSize = time.size(withAttributes: attrs)
        time.draw(at: NSPoint(x: bounds.midX - labelSize.width / 2, y: timelineBottom + 14), withAttributes: attrs)
        ("0:00" as NSString).draw(at: NSPoint(x: 12, y: timelineBottom + 14), withAttributes: attrs)
        let end = compactTime(duration) as NSString
        end.draw(at: NSPoint(x: bounds.width - 12 - end.size(withAttributes: attrs).width, y: timelineBottom + 14), withAttributes: attrs)
    }

    private func drawFilmDetails(attributes: [NSAttributedString.Key: Any]) {
        let left = film.minX + 5
        let right = (showsExpandedModeControl ? transport.frame.minX : modeControl.frame.minX) - 10
        guard right > left else { return }
        if let candidate = timelineStatus, !candidate.isEmpty {
            let text = candidate as NSString
            let size = text.size(withAttributes: attributes)
            if size.width <= right - left {
                let origin = NSPoint(x: left, y: timelineBottom + 13)
                let badge = NSRect(origin: origin, size: size).insetBy(dx: -5, dy: -2)
                TimelineGlass.drawChip(in: badge)
                text.draw(at: origin, withAttributes: attributes)
            }
        }
    }

    private func drawAnalysisTimeline() {
        let row = analysisRow
        guard cutTimeline == nil, let analysisTimeline, duration > 0, !row.isEmpty,
              let context = NSGraphicsContext.current?.cgContext else { return }
        if analysisDrawing?.row != row || analysisDrawing?.duration != duration {
            let covered = CGMutablePath(), provisional = CGMutablePath(), refined = CGMutablePath()
            func rect(_ range: ClosedRange<Double>, y: CGFloat, height: CGFloat, minimum: CGFloat = 0) -> NSRect {
                let left = row.minX + row.width * CGFloat(range.lowerBound / duration)
                let right = row.minX + row.width * CGFloat(min(duration, range.upperBound) / duration)
                let width = max(minimum, right - left)
                let x = max(row.minX, min(row.maxX - width, (left + right - width) / 2))
                return NSRect(x: x, y: y, width: width, height: height)
            }
            for range in analysisTimeline.covered where range.lowerBound < duration {
                covered.addRect(rect(range, y: row.minY, height: 1))
            }
            for fragment in analysisTimeline.fragments where fragment.range.lowerBound < duration {
                if fragment.refined {
                    refined.addRect(rect(fragment.range, y: row.minY + 1, height: 3, minimum: min(2, row.width)))
                } else {
                    provisional.addRect(rect(fragment.range, y: row.minY + 2, height: 2, minimum: min(2, row.width)))
                }
            }
            analysisDrawing = AnalysisDrawing(row: row, duration: duration, covered: covered,
                                              provisional: provisional, refined: refined)
        }
        guard let drawing = analysisDrawing else { return }
        NSColor(white: 0, alpha: 0.72).setFill()
        row.fill()
        for (path, color) in [(drawing.covered, NSColor(white: 1, alpha: 0.65)),
                              (drawing.provisional, NSColor.systemOrange),
                              (drawing.refined, NSColor.systemGreen)] where !path.isEmpty {
            context.setFillColor(color.cgColor)
            context.addPath(path)
            context.fillPath()
        }
    }
    private func drawFilmPictures() {
        guard duration > 0, wantsFilm || collapsingFilm != nil else { return }
#if DEBUG
        let measured = timelineWorkBench
        let started = measured.map { _ in StartupTrace.threadCPU() } ?? 0
        defer { measured?.picturePaint.append(StartupTrace.threadCPU() - started) }
#endif
        let layout = collapsingFilm?.layout ?? cutEdgeGesture?.layout ?? filmLayout
        let rect = collapsingFilm?.rect ?? film
        if offersExpansion, expansionHeight > 0, collapsingFilm == nil {
            expansion.draw(geometry: pictureGeometry, hover: expansionHover, crop: lensCrop, stretch: thumbnailStretch) { time in
                let key = filmImageTime(time, exactDetail: true)
                if let image = images[key]?.picture { return (image, false) }
                return (focusPicture(at: time, tolerance: lensSeconds * 4), true)
            }
        }
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: rect).addClip()
        if let outgoingFilm, collapsingFilm == nil {
            drawFilmContent(layout, in: rect, opacity: 1 - outgoingFilm.opacity)
            drawFilmContent(outgoingFilm.layout, in: rect, opacity: outgoingFilm.opacity)
        } else {
            drawFilmContent(layout, in: rect)
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawFilm() {
        let layout = cutEdgeGesture?.layout ?? filmLayout
        let markers = cutMarkers(in: layout)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: film).addClip()
        drawMarkHandles(layout)
        drawCutMarkers(markers)
        drawCutEdges(in: layout)
        NSGraphicsContext.restoreGraphicsState()
        let progress = NSRect(x: track.minX, y: 4, width: track.width, height: 5)
        NavigationJourney.drawProgress(in: progress, time: currentSeconds, duration: duration,
                                       origin: navigationJourney?.origin, hover: overviewHoverFraction, prominent: true)
        if let target = inlineFilmTarget, duration > 0 {
            let x = min(progress.maxX - 1, max(progress.minX + 1, progress.minX + progress.width * target / duration))
            Self.inlineTargetColor.setFill()
            NSBezierPath(roundedRect: NSRect(x: x - 1, y: progress.minY - 1, width: 2, height: progress.height + 2),
                         xRadius: 1, yRadius: 1).fill()
        }
        let head = filmHead(in: layout)
        if cutEdges == nil, !isDraggingMark, !layout.usesFocusSamples {
            FilmstripRuler.draw(in: film, projection: layout.lens, around: filmDisplayTime, avoiding: markers.map(\.rect))
        }
        if !layout.usesFocusSamples {
            if let cursorX = filmCursorX, abs(cursorX - head) > 3 { drawFilmCursor(at: cursorX) }
            FilmstripPlayhead.draw(x: head, bottom: film.minY, top: film.maxY)
        }
        drawFilmReadouts(in: layout, head: head)
    }

    private func drawFilmReadouts(in layout: TimelineFilmLayout, head: CGFloat) {
        let y = cutEdges == nil ? film.minY + 3 : film.minY + 13
        let row = NSRect(x: film.minX, y: y, width: film.width, height: film.maxY - y)
        guard let readout = FilmstripReadout(time: currentSeconds, duration: duration, anchor: head, in: row,
                                           pendingFrame: pendingPicture),
              readout.timeRect.height + 1 <= row.height else { return }
        let target: (text: String, x: CGFloat)?
        if let fraction = overviewHoverFraction {
            target = ("File · \(TimelinePositionText.clock(fraction * duration))", film.minX + film.width * fraction)
        } else if let point = filmPointer, let cursor = filmCursorX, layout.usesFocusSamples || abs(head - cursor) > 3 {
            let time = filmTarget(at: point.x, in: layout)
            target = (layout.usesFocusSamples ? Self.inlineFilmTimestamp(time) : TimelinePositionText.clock(time), cursor)
        } else {
            target = nil
        }
        var hover: NSRect?
        if let target {
            var attributes = FilmstripReadout.timeStyle
            if layout.usesFocusSamples, overviewHoverFraction == nil { attributes[.foregroundColor] = Self.inlineTargetColor }
            let text = NSAttributedString(string: target.text, attributes: attributes)
            let width = text.size().width + 10
            let current = readout.timeRect.insetBy(dx: -10, dy: 0)
            let x = min(row.maxX - width, max(row.minX, target.x - width / 2))
            var positions = [x]
            if overviewHoverFraction != nil || layout.usesFocusSamples {
                positions.append(contentsOf: [current.minX - width, current.maxX].sorted {
                    abs($0 - x) < abs($1 - x)
                })
            }
            if let x = positions.first(where: {
                $0 >= row.minX && $0 + width <= row.maxX && ($0 + width <= current.minX || $0 >= current.maxX)
            }) {
                let plate = NSRect(x: x, y: y - 1, width: width, height: text.size().height + 2)
                TimelineGlass.drawChip(in: plate)
                text.draw(at: NSPoint(x: x + 5, y: y))
                hover = plate
            }
        }
        var frames: [String] = []
        if pendingPicture == nil, cutTimeline == nil, frameCount > 0 {
            let current = position.formatted()
            let last = (frameCount - 1).formatted()
            frames = ["Frame \(current) / \(index?.isExact == true ? "" : "≈")\(last)", "Fr \(current)"]
        }
        readout.draw(in: row, frames: frames, journey: navigationJourney, avoiding: hover)
    }

    /// The seek target is visible even while the optional hover preview is unavailable.
    var filmCursorX: CGFloat? {
        guard wantsFilm, let point = filmPointer else { return nil }
        return min(film.maxX - 1, max(film.minX + 1, point.x)).rounded()
    }

    private static let inlinePlayheadColor = NSColor(srgbRed: 0.53, green: 1, blue: 0.86, alpha: 1)
    private static let inlineTargetColor = NSColor(srgbRed: 1, green: 0.79, blue: 0.45, alpha: 1)

    private static func inlineFilmTimestamp(_ time: Double) -> String {
        let whole = floor(time)
        let milliseconds = Int(((time - whole) * 1000).rounded())
        let clock = TimelinePositionText.clock(whole + Double(milliseconds / 1000), tenths: false)
        return clock + String(format: ".%03d", milliseconds % 1000)
    }

    private func drawFilmContent(_ layout: TimelineFilmLayout, in film: NSRect, opacity: CGFloat = 1) {
        guard opacity > 0, let context = NSGraphicsContext.current?.cgContext else { return }
        if opacity < 1 {
            context.saveGState()
            context.setAlpha(opacity)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        let playheadID = layout.usesFocusSamples ? layout.cells.min {
            abs(($0.seconds ?? 0) - filmDisplayTime) < abs(($1.seconds ?? 0) - filmDisplayTime)
        }?.id : nil
        let targetID = layout.usesFocusSamples && collapsingFilm == nil && opacity == 1 ? inlineFilmCell : nil
        for cell in layout.cells {
            guard let seconds = cell.seconds else { continue }
            let width = max(0, cell.width - 2)
            let natural = min(film.height, cell.height ?? film.height)
            let height = layout.usesFocusSamples
                ? FilmstripThumbnail.focusHeight(natural: natural, available: film.height, crop: lensCrop, stretch: thumbnailStretch)
                : natural
            guard width > 0, height > 0 else { continue }
            let x = film.midX + cell.offset - cell.width / 2 + filmStretch + (layout.usesFocusSamples ? 1 : 0)
            let rect = NSRect(x: x, y: film.minY, width: width, height: height)
            let key = filmImageTime(seconds, exactDetail: cell.isDetail)
            var picture = images[key]?.picture
            if layout.usesFocusSamples, cell.isDetail, picture == nil {
                let tolerance = cell.isHoverDetail ? duration / Double(max(1, layout.cells.count - 7)) : lensSeconds * 2
                picture = focusPicture(at: seconds, tolerance: tolerance)
            }
            if let image = picture ?? cutTimeline?.location(at: seconds).flatMap({ cutPosters[$0.spanIndex] }) {
                NSGraphicsContext.saveGraphicsState()
                NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).addClip()
                if layout.usesFocusSamples {
                    let full = NSRect(x: rect.minX, y: rect.minY, width: width, height: film.height)
                    FilmstripThumbnail.draw(image, geometry: pictureGeometry, in: full, opacity: 1,
                                            cropSides: true, cropAmount: lensCrop, stretch: thumbnailStretch, alignBottom: true)
                } else {
                    FilmstripThumbnail.drawBackground(in: rect)
                    FilmstripThumbnail.draw(image, geometry: pictureGeometry, in: rect, opacity: 1,
                                            cropSides: cell.cropped, cropAmount: cell.cropAmount, stretch: thumbnailStretch)
                }
                NSGraphicsContext.restoreGraphicsState()
            } else {
                FilmstripThumbnail.drawBackground(in: rect)
            }
            if cell.id == playheadID || cell.id == targetID, rect.width >= 4, rect.height >= 4 {
                let target = cell.id == targetID
                let border = NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 3, yRadius: 3)
                border.lineWidth = 2
                (target ? Self.inlineTargetColor : Self.inlinePlayheadColor).setStroke()
                border.stroke()
                if target, cell.id == playheadID, rect.width >= 8, rect.height >= 8 {
                    let inset = NSBezierPath(roundedRect: rect.insetBy(dx: 3, dy: 3), xRadius: 2, yRadius: 2)
                    inset.lineWidth = 1
                    Self.inlinePlayheadColor.setStroke()
                    inset.stroke()
                }
            }
        }
        let filmX: (Double) -> CGFloat = { self.film.midX + CGFloat(layout.lens.offset(for: $0)) }
        drawFragmentGuides(in: film, x: filmX)
        if playbackVisible {
            let edge = NSRect(x: film.minX, y: film.minY, width: film.width, height: 2)
            drawPositionRanges(in: edge, projection: layout.lens)
        }
        if opacity < 1 {
            context.endTransparencyLayer()
            context.restoreGState()
        }
    }
    private func filmHead(in layout: TimelineFilmLayout) -> CGFloat {
        let time = isDraggingMark ? currentSeconds : filmDisplayTime
        let offset = isDraggingMark || filmClickProjectionCenter != nil || layout.usesFocusSamples
            ? layout.lens.offset(for: time) : layout.playheadOffset
        return min(film.maxX - 1, max(film.minX + 1, film.midX + CGFloat(offset))).rounded()
    }
    var filmPlayheadX: CGFloat { filmHead(in: cutEdgeGesture?.layout ?? filmLayout) }

    private func markHandles(in layout: TimelineFilmLayout) -> [(handle: MarkEdgeHandle, rect: NSRect)] {
        guard onMarkDragBegin != nil, let index else { return [] }
        let firstRow: CGFloat = cutEdges != nil && index.isExact && film.height >= 20 ? 14 : 1
        func handle(_ boundary: MarkEdgeHandle, side: CGFloat, row: CGFloat) -> (MarkEdgeHandle, NSRect)? {
            let x = film.midX + CGFloat(layout.lens.offset(for: index.seconds(forFrame: boundary.frame)))
            let height = min(9, film.height - row)
            guard x >= film.minX - 1, x <= film.maxX + 1, height > 0 else { return nil }
            let center = min(film.maxX - 3, max(film.minX + 3, x + side))
            return (boundary, NSRect(x: center - 3, y: film.minY + row, width: 6, height: height))
        }
        var result: [(MarkEdgeHandle, NSRect)] = []
        for range in marks {
            if let start = handle(.segment(frame: range.lowerBound, edge: .start), side: -3, row: firstRow) { result.append(start) }
            if let end = handle(.segment(frame: range.upperBound, edge: .end), side: 3, row: firstRow) { result.append(end) }
        }
        let openRow = max(firstRow, min(firstRow + 10, film.height - 9))
        if let openMark, let open = handle(.open(frame: openMark), side: -3, row: openRow) { result.append(open) }
        return result
    }

    private func drawMarkHandles(_ layout: TimelineFilmLayout) {
        for (_, rect) in markHandles(in: layout) {
            NSColor(white: 0, alpha: 0.75).setFill()
            NSBezierPath(roundedRect: rect.insetBy(dx: -1, dy: -1), xRadius: 3, yRadius: 3).fill()
            NSColor.systemGreen.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 2, yRadius: 2).fill()
        }
        if let reference = markDragReference {
            let height = max(0, film.height - 16)
            let width = min(112, height * reference.size.width / max(1, reference.size.height))
            let onLeft = filmHead(in: layout) >= film.midX
            let x = onLeft ? film.minX + 6 : film.maxX - width - 6
            let rect = NSRect(x: x, y: film.minY + 13, width: width, height: height)
            NSColor(white: 0, alpha: 0.85).setFill()
            NSBezierPath(roundedRect: rect.insetBy(dx: -2, dy: -2), xRadius: 3, yRadius: 3).fill()
            FilmstripThumbnail.draw(reference, geometry: pictureGeometry, in: rect, opacity: 1,
                                    cropSides: false, cropAmount: 0)
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 9, weight: .medium),
                                                        .foregroundColor: NSColor.white]
            let text = "Original" as NSString
            let label = NSRect(origin: NSPoint(x: rect.minX + 2, y: rect.minY + 1),
                               size: text.size(withAttributes: attrs)).insetBy(dx: -2, dy: -1)
            NSColor(white: 0, alpha: 0.8).setFill()
            NSBezierPath(roundedRect: label, xRadius: 2, yRadius: 2).fill()
            text.draw(at: NSPoint(x: label.minX + 2, y: label.minY + 1), withAttributes: attrs)
        }
    }

    func markHandlePoint(for handle: MarkEdgeHandle) -> NSPoint? {
        guard showsFilmstrip, let rect = markHandles(in: filmLayout).first(where: { $0.handle == handle })?.rect
        else { return nil }
        return convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
    }

    func setMarkDragReference(_ image: CGImage) {
        guard isDraggingMark else { return }
        markDragReference = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        needsDisplay = true
    }

    func cancelMarkDrag() { finishMarkDrag(commit: false) }

    private func finishMarkDrag(commit: Bool) {
        guard let markDrag else { return }
        self.markDrag = nil
        markDragReference = nil
        if markDrag.started { onMarkDragEnd?(commit) }
        needsDisplay = true
    }

    func setCutEdges(_ edges: VirtualCutFragmentEdges?) {
        guard cutEdges != edges else { return }
        cancelCutEdgeGesture()
        cutEdges = edges
        if edges != nil, filmstripEnabled { setFilmRevealed(true) }
        needsDisplay = true
    }

    @discardableResult func cancelCutEdgeGesture() -> Bool {
        guard cutEdgeGesture != nil else { return false }
        cutEdgeGesture = nil
        requestedTimes = []
        updateDesiredImages()
        needsDisplay = true
        return true
    }

    private func cutEdgeHandles(in layout: TimelineFilmLayout) -> [(edge: MarkEdge, x: CGFloat, rect: NSRect)] {
        guard let cutEdges, index?.isExact == true, cutTimeline == nil, film.height >= 20 else { return [] }
        return [MarkEdge.start, .end].compactMap { edge in
            let time = cutEdgeGesture?.edge == edge ? cutEdgeGesture?.landing?.time ?? cutEdges.time(for: edge)
                : cutEdges.time(for: edge)
            let x = film.midX + CGFloat(layout.lens.offset(for: time))
            guard x >= film.minX - 0.5, x <= film.maxX + 0.5 else { return nil }
            let left = edge == .start ? x - 11 : x
            let rect = NSRect(x: left, y: film.minY, width: 11, height: 12).intersection(film)
            if rect.width >= 3 { return (edge, x, rect) }
            let inwardX = edge == .start ? film.minX : film.maxX - 11
            return (edge, x, NSRect(x: inwardX, y: film.minY, width: 11, height: 12))
        }
    }

    private func drawCutEdges(in layout: TimelineFilmLayout) {
        for handle in cutEdgeHandles(in: layout) {
            NSColor(white: 0.07, alpha: 0.9).setFill()
            NSBezierPath(roundedRect: handle.rect, xRadius: 3, yRadius: 3).fill()
            NSColor.systemYellow.setFill()
            NSRect(x: handle.x - 1, y: film.minY, width: 2, height: film.height).fill()
            NSRect(x: handle.rect.midX - 0.5, y: handle.rect.minY + 3, width: 1, height: 6).fill()
        }
    }

    func cutEdgePoint(for edge: MarkEdge) -> NSPoint? {
        guard showsFilmstrip, let rect = cutEdgeHandles(in: filmLayout).first(where: { $0.edge == edge })?.rect
        else { return nil }
        return convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
    }

    /// Keep labels on the upper edge of the film, leaving the picture below them available for scrubbing.
    private func cutMarkers(in layout: TimelineFilmLayout) -> [(span: Int, rect: NSRect)] {
        guard let cutTimeline, film.width >= 24, film.height >= 20 else { return [] }
        let width: CGFloat = cutTimeline.spans.count >= 1000 ? 34 : 24
        let firstTime = filmTarget(at: film.minX, in: layout)
        guard let first = cutTimeline.location(at: firstTime)?.spanIndex else { return [] }
        var result: [(span: Int, rect: NSRect)] = []
        var nextX = film.minX
        for span in first..<cutTimeline.spans.count {
            let start = film.midX + CGFloat(layout.lens.offset(for: cutTimeline.spans[span].cutStart))
            let x = max(film.minX, start + 2)
            if x + width > film.maxX { break }
            let end = film.midX + CGFloat(layout.lens.offset(for: cutTimeline.spans[span].cutEnd))
            guard x >= nextX, x + width <= end else { continue }
            let rect = NSRect(x: x, y: film.maxY - 18, width: width, height: 16)
            result.append((span, rect))
            nextX = rect.maxX + 2
        }
        return result
    }

    func cutMarkerPoint(for span: Int) -> NSPoint? {
        guard showsFilmstrip, let rect = cutMarkers(in: filmLayout).first(where: { $0.span == span })?.rect else { return nil }
        return convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
    }

    /// Window coordinates for a real-window drag starting at the current cut position.
    func cutFilmDragPoints(from start: Double, to end: Double) -> (NSPoint, NSPoint)? {
        guard cutTimeline != nil, showsFilmstrip else { return nil }
        let lens = filmLayout.lens
        let displacement = CGFloat(lens.offset(for: end) - lens.offset(for: start))
        guard abs(displacement) > 6, abs(displacement) < film.width else { return nil }
        let y = film.minY + min(1, film.height / 2)
        let pressed = NSPoint(x: film.midX + displacement / 2, y: y)
        let dragged = NSPoint(x: pressed.x - displacement, y: y)
        return (convert(pressed, to: nil), convert(dragged, to: nil))
    }

    private func drawCutMarkers(_ markers: [(span: Int, rect: NSRect)]) {
        guard !markers.isEmpty else { return }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        for (span, rect) in markers {
            NSColor(white: 0.07, alpha: 0.9).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()
            let title = String(span + 1) as NSString
            let size = title.size(withAttributes: attributes)
            title.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2), withAttributes: attributes)
        }
    }
    private func drawFilmCursor(at x: CGFloat) {
        let line = NSRect(x: x - 0.5, y: film.minY + 1, width: 1, height: max(0, film.height - 2))
        NSColor(white: 0, alpha: 0.8).setFill()
        line.insetBy(dx: -0.5, dy: 0).fill()
        NSColor(white: 1, alpha: 0.78).setFill()
        line.fill()
    }
    private func compactTime(_ seconds: Double) -> String {
        let value = Int(max(0, seconds.isFinite ? seconds : 0))
        return value >= 3600 ? String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60)
            : String(format: "%d:%02d", value / 60, value % 60)
    }
    private func drawPositionRanges(in track: NSRect, projection: TimelineProjection? = nil) {
        func x(for frame: Int) -> CGFloat {
            if let projection, let index { return film.midX + CGFloat(projection.offset(for: index.seconds(forFrame: frame))) }
            return self.x(for: frame)
        }
        if projection == nil {
            NSColor(white: 1, alpha: 0.25).setFill()
            NSBezierPath(roundedRect: track, xRadius: track.height / 2, yRadius: track.height / 2).fill()
        }
        NSColor.systemTeal.withAlphaComponent(0.85).setFill()
        for range in cached {
            NSRect(x: x(for: range.lowerBound), y: track.minY,
                   width: max(1, x(for: range.upperBound) - x(for: range.lowerBound)), height: track.height).fill()
        }
        func fill(_ range: ClosedRange<Int>) {
            NSRect(x: x(for: range.lowerBound), y: track.minY,
                   width: max(1, x(for: range.upperBound) - x(for: range.lowerBound)), height: track.height).fill()
        }
        NSColor.systemGreen.withAlphaComponent(0.3).setFill()
        leadIns.forEach(fill)
        NSColor.systemGreen.withAlphaComponent(0.65).setFill()
        marks.forEach(fill)
        if let open = openMark {
            NSColor.systemGreen.withAlphaComponent(0.35).setFill()
            fill(min(open, position)...max(open, position))
            NSColor.systemGreen.withAlphaComponent(0.9).setFill()
            NSRect(x: x(for: open) - 1, y: track.minY - 2, width: 2, height: track.height + 4).fill()
        }
        if let a = loopA, let b = loopB {
            NSColor.systemYellow.withAlphaComponent(0.35).setFill()
            NSRect(x: x(for: min(a, b)), y: track.minY - 2, width: max(1, abs(x(for: b) - x(for: a))), height: track.height + 4).fill()
        }
        if projection == nil, hovering, let previewFrame {
            NSColor(white: 1, alpha: 0.9).setFill()
            NSRect(x: x(for: previewFrame).rounded() - 1, y: track.minY - 3, width: 2, height: track.height + 6).fill()
        }
        NSColor.systemYellow.setFill()
        for marker in [loopA, loopB].compactMap({ $0 }) {
            NSRect(x: x(for: marker) - 1, y: track.minY - 4, width: 2, height: track.height + 8).fill()
        }
        guard projection == nil else { return }
        drawFragmentGuides(in: track) { track.minX + track.width * CGFloat($0 / max(0.001, self.duration)) }
        NSColor.white.setFill()
        let head = x(for: position)
        NSBezierPath(ovalIn: NSRect(x: head - 5, y: track.midY - 5, width: 10, height: 10)).fill()
    }

    private func drawFragmentGuides(in rect: NSRect, x: (Double) -> CGFloat) {
        if let cutTimeline {
            // Show all visible joins; at dense zoom there is at most one marker per point.
            var previousX = -CGFloat.infinity
            for span in cutTimeline.spans.dropFirst() {
                let edge = x(span.cutStart).rounded()
                guard edge >= rect.minX, edge <= rect.maxX, edge > previousX else { continue }
                previousX = edge
                drawFragmentEdge(at: edge, in: rect)
            }
        } else if let index, !sourceSegments.isEmpty {
            var after = rect.minX
            for range in sourceSegments {
                let start = min(rect.maxX, max(rect.minX, x(index.seconds(forFrame: range.lowerBound))))
                let endTime = range.upperBound + 1 < index.frameCount ? index.seconds(forFrame: range.upperBound + 1) : duration
                let end = min(rect.maxX, max(start, x(endTime)))
                NSColor(white: 0, alpha: sourceSegmentsLocked ? 0.62 : 0.42).setFill()
                NSRect(x: after, y: rect.minY, width: max(0, start - after), height: rect.height).fill()
                if start > rect.minX && start < rect.maxX { drawFragmentEdge(at: start, in: rect) }
                if end > rect.minX && end < rect.maxX { drawFragmentEdge(at: end, in: rect) }
                after = end
            }
            NSColor(white: 0, alpha: sourceSegmentsLocked ? 0.62 : 0.42).setFill()
            NSRect(x: after, y: rect.minY, width: max(0, rect.maxX - after), height: rect.height).fill()
        }
    }

    private func drawFragmentEdge(at x: CGFloat, in rect: NSRect) {
        NSColor(white: 0, alpha: 0.8).setFill()
        NSRect(x: x - 2, y: rect.minY, width: 4, height: rect.height).fill()
        NSColor.systemYellow.setFill()
        NSRect(x: x - 1, y: rect.minY, width: 2, height: rect.height).fill()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard alphaValue > 0.01 else { return nil }
        let local = convert(point, from: superview)
        if !modeControl.isHidden, modeControl.alphaValue > 0.01, modeControl.frame.contains(local) {
            return modeControl.hitTest(local)
        }
        if let control = transport.hitTest(local) { return control }
        guard let hit = super.hitTest(point) else { return nil }
        guard hit === self else { return hit }
        return seekArea.contains(local) ? self : nil
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) {
        pointerInside = true
        mouseMoved(with: event)
    }
    override func mouseExited(with event: NSEvent) {
        pointerInside = false
        clearHover()
        updateFilmPointer(event.locationInWindow)
        scheduleControlHide(); onEnterExit?(); needsDisplay = true
    }
    private func clearInlineFilmLens() {
        stopInlineFilmAnimation()
        inlineDecodeDelay?.cancel()
        inlineDecodeDelay = nil
        inlineFilmCell = nil
        if inlineFilmBase != nil { filmPointer = nil }
        inlineFilmBase = nil
        if inlineFilmLayout != nil {
            inlineFilmLayout = nil
            cancelFilmstripRequests()
        }
        inlineFilmFine = nil
        inlineFilmSteps = LensScroll()
        inlineFilmWheelTime = -.infinity
    }

    private func clearHover() {
        if expansionHover != nil { expansionHover = nil; needsDisplay = true }
        let hadTarget = hovering || filmPointer != nil || overviewHoverFraction != nil
        let needsBasePictures = inlineFilmLayout != nil
        clearInlineFilmLens()
        hovering = false; filmPointer = nil; overviewHoverFraction = nil
        if needsBasePictures { updateDesiredImages() }
        if hadTarget { onHover?(nil); needsDisplay = true }
    }

    private func filmTarget(at x: CGFloat, in layout: TimelineFilmLayout) -> Double {
        let offset = Double(x - film.midX)
        if layout.usesFocusSamples, let cell = layout.cell(at: offset), let seconds = cell.seconds {
            return inlineTargetTime(seconds)
        }
        return layout.lens.time(at: offset)
    }

    private func inlineTargetTime(_ seconds: Double) -> Double {
        guard let index, index.isExact else { return seconds }
        return index.seconds(forFrame: index.frameNumber(forSeconds: seconds))
    }

    private func stopInlineFilmAnimation(keepPresentation: Bool = false) {
        inlineFilmAnimation?.invalidate()
        inlineFilmAnimation = nil
        if keepPresentation, let inlineFilmPresentation { inlineFilmLayout = inlineFilmPresentation }
        inlineFilmPresentation = nil
    }

    private func revealInlineFilm(from previous: TimelineFilmLayout, to target: TimelineFilmLayout) {
        stopInlineFilmAnimation()
        inlineFilmLayout = target
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        inlineFilmPresentation = previous
        let begins = ProcessInfo.processInfo.systemUptime
        let duration = 0.115
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            MainActor.assumeIsolated {
                guard self.allowsReadyFilmstripRequests else {
                    self.stopInlineFilmAnimation()
                    return
                }
                let elapsed = ProcessInfo.processInfo.systemUptime - begins
                if elapsed >= duration {
                    self.stopInlineFilmAnimation()
                } else {
                    let fraction = 1 - pow(1 - elapsed / duration, 3)
                    self.inlineFilmPresentation = target.revealingHover(from: previous, fraction: fraction)
                }
                self.needsDisplay = true
            }
        }
        inlineFilmAnimation = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func aimInlineFilm(at point: NSPoint) {
        if inlineFilmBase == nil || inlineFilmBase?.lens.halfWidth != Double(film.width) / 2 {
            clearInlineFilmLens()
            inlineFilmBase = baseFilmLayout
            onHover?(nil)
        }
        filmPointer = point
        let layout = filmLayout
        guard let cell = layout.cell(at: Double(point.x - film.midX)), cell.id != inlineFilmCell else { return }
        inlineFilmCell = cell.id
        stopInlineFilmAnimation(keepPresentation: true)
        if let fine = inlineFilmFine {
            inlineFilmLayout = fine.layout
            inlineFilmFine = nil
            updateDesiredImages()
        }
        inlineDecodeDelay?.cancel()
        inlineDecodeDelay = nil
        if !cell.isHoverDetail, let base = inlineFilmBase {
            let target = base.focusingHover(on: cell.id, at: Double(point.x - film.midX))
            revealInlineFilm(from: filmLayout, to: target)
        }
        // Delay only the new media work. The geometry and the click target are live now.
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            inlineDecodeDelay = nil
            guard allowsReadyFilmstripRequests, !isInteracting, inlineFilmCell == cell.id else { return }
            updateDesiredImages()
        }
        inlineDecodeDelay = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }
    private func updateHover(at point: NSPoint) {
        if offersExpansion, !isInteracting, (grip.frame.contains(point) || expansion.rect.contains(point)) {
            let target = expansion.sample(at: point)
            if expansionHover != target || filmPointer != nil || hovering || overviewHoverFraction != nil {
                clearHover()
                expansionHover = target
                needsDisplay = true
            }
            return
        }
        if expansionHover != nil { expansionHover = nil; needsDisplay = true }
        guard duration > 0, !isInteracting, !isOverControls(point), seekArea.contains(point) else {
            clearHover(); return
        }
        if isOverAnalysisRow(point) {
            clearHover()
            return
        }
        if wantsFilm, usesInlineFilmLens, point.y >= film.minY, !film.contains(point) {
            clearHover()
            return
        }
        hovering = !wantsFilm || point.y < film.minY
        overviewHoverFraction = nil
        if wantsFilm, point.y >= film.minY {
            if usesInlineFilmLens {
                aimInlineFilm(at: point)
            } else {
                let seconds = filmTarget(at: point.x, in: filmLayout)
                filmPointer = point
                onHover?(seconds / duration)
            }
        } else {
            let needsBasePictures = inlineFilmLayout != nil
            clearInlineFilmLens()
            if needsBasePictures { updateDesiredImages() }
            filmPointer = nil
            let fraction = fraction(point.x)
            if wantsFilm { overviewHoverFraction = fraction }
            onHover?(fraction)
        }
        needsDisplay = true
    }
    override func mouseMoved(with event: NSEvent) {
        updateFilmPointer(event.locationInWindow)
        if isInRevealZone(event.locationInWindow), playbackVisible { showControls() }
        onEnterExit?()
        updateHover(at: convert(event.locationInWindow, from: nil))
    }
    override func mouseDown(with event: NSEvent) {
        guard duration > 0 else { return }
        let point = convert(event.locationInWindow, from: nil)
        if offersExpansion, (grip.frame.contains(point) || expansion.rect.contains(point)) {
            expansionPress = expansion.sample(at: point)
            if expansionPress != nil { onFilmPress?() }
            return
        }
        guard seekArea.contains(point), !isOverControls(point) else { return }
        if isOverAnalysisRow(point) {
            clearHover()
            if let fragment = analysisFragment(at: point) { onAnalysisFragment?(fragment) }
            return
        }
        if wantsFilm, point.y < film.minY {
            clearHover()
            onFilmPress?()
            stopFilmTransition()
            cancelFilmScroll()
            showControls()
            overviewDrag = true
            overviewMoved = false
            onSeek?(fraction(point.x))
            return
        }
        if wantsFilm, let cutEdges, point.y < film.minY + 12,
           let handle = cutEdgeHandles(in: filmLayout).first(where: { $0.rect.contains(point) }) {
            let layout = filmLayout
            onFilmPress?()
            cancelFilmScroll()
            cutEdgeGesture = CutEdgeGesture(edges: cutEdges, edge: handle.edge, layout: layout, startX: point.x,
                                            grabOffset: Double(handle.x - point.x))
            stopFilmTransition()
            clearHover()
            cancelFilmstripRequests()
            return
        }
        if onEditFragment != nil, wantsFilm, point.y >= film.maxY - 18,
           let marker = cutMarkers(in: filmLayout).first(where: { $0.rect.contains(point) }) {
            clearHover()
            onEditFragment?(marker.span)
            return
        }
        let caught = isFilmDragTransition || horizontalFilmMomentum
        if horizontalFilmScroll { cancelFilmScroll() }
        let clickedLayout = wantsFilm ? (caught ? makeFilmLayout(center: currentSeconds) : filmLayout) : nil
        if caught || !isAnimatingFilmClick { stopFilmTransition() }
        showControls()
        if let clickedLayout {
            onFilmPress?()
            if point.y <= film.minY + (cutEdges == nil ? 22 : 35), let index,
               let target = markHandles(in: clickedLayout)
                .filter({ $0.rect.insetBy(dx: -3, dy: -2).contains(point) })
                .min(by: { hypot($0.rect.midX - point.x, $0.rect.midY - point.y)
                    < hypot($1.rect.midX - point.x, $1.rect.midY - point.y) }) {
                stopFilmTransition()
                let offset = clickedLayout.lens.offset(for: index.seconds(forFrame: target.handle.frame))
                markDrag = (target.handle, clickedLayout, point.x, offset - Double(point.x - film.midX), false)
                clearHover()
                return
            }
            pressedFilmTarget = (filmTarget(at: point.x, in: clickedLayout), clickedLayout.lens.center)
            let last = cutTimeline == nil ? index?.seconds(forFrame: max(0, frameCount - 1)) ?? duration : duration
            let markSeconds = index.map { index in
                (marks.flatMap { [$0.lowerBound, $0.upperBound] } + [openMark].compactMap { $0 })
                    .map { index.seconds(forFrame: $0) }
            } ?? []
            let frameSeconds = index.flatMap { index -> Double? in
                guard frameCount > 1 else { return nil }
                let neighbor = position + (position < frameCount - 1 ? 1 : -1)
                return abs(index.seconds(forFrame: neighbor) - index.seconds(forFrame: position))
            }
            drag = TimelineFilmDrag(lens: clickedLayout.lens, lastFrameSeconds: last, pointer: point.x,
                                    timestamp: event.timestamp, caught: caught, markSeconds: markSeconds,
                                    frameSeconds: frameSeconds, startTime: clickedLayout.usesFocusSamples ? currentSeconds : nil)
            clearHover()
        } else {
            overviewDrag = true; overviewMoved = false; onSeek?(fraction(point.x))
        }
    }
    private var pressedFilmTarget = (seconds: 0.0, projectionCenter: 0.0)
    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if var gesture = cutEdgeGesture {
            guard gesture.landing != nil || abs(point.x - gesture.startX) > 3, let index,
                  let landing = gesture.edges.landing(edge: gesture.edge,
                      at: gesture.layout.lens.time(at: Double(point.x - film.midX) + gesture.grabOffset),
                      index: index, duration: duration) else { return }
            if gesture.landing?.frame != landing.frame { onCutEdgePreview?(landing.frame) }
            gesture.landing = landing
            cutEdgeGesture = gesture
            needsDisplay = true
            return
        }
        if var markDrag {
            if !markDrag.started {
                guard abs(point.x - markDrag.startX) >= 3 else { return }
                guard onMarkDragBegin?(markDrag.handle) == true else { cancelMarkDrag(); return }
                markDrag.started = true
                self.markDrag = markDrag
            }
            onMarkDragMove?(markDrag.layout.lens.time(at: Double(point.x - film.midX) + markDrag.grabOffset))
            needsDisplay = true
            return
        }
        if var drag {
            let wasMoving = drag.hasMoved
            drag.move(to: point.x, at: event.timestamp,
                      precision: cutTimeline == nil && !event.modifierFlags.contains(.option))
            self.drag = drag
            guard drag.hasMoved else { return }
            if !wasMoving {
                stopFilmTransition()
                onFilmScrubBegan?()
            }
            filmStretch = allowsFilmDragMotion ? drag.stretch : 0
            let seek = cutTimeline == nil ? onFilmDrag ?? onFilmSeek : onFilmSeek
            seek?(drag.seconds)
            if !wasMoving { updateDesiredImages() }
            needsDisplay = true
        } else if overviewDrag {
            overviewMoved = true
            onSeek?(fraction(point.x))
        }
    }
    override func mouseUp(with event: NSEvent) {
        if let target = expansionPress {
            expansionPress = nil
            let point = convert(event.locationInWindow, from: nil)
            if expansion.rect.contains(point) {
                stopFilmTransition()
                filmClickProjectionCenter = nil
                onFilmSeek?(target)
            }
            clearHover()
            updateFilmPointer(event.locationInWindow)
            updateDesiredImages()
            return
        }
        let completedDrag = drag?.hasMoved == true || (overviewDrag && overviewMoved)
        if let gesture = cutEdgeGesture {
            cutEdgeGesture = nil
            if let landing = gesture.landing, landing.time != gesture.edges.time(for: gesture.edge) {
                let start = gesture.edge == .start ? landing.time : gesture.edges.start
                let end = gesture.edge == .end ? landing.time : gesture.edges.end
                cutEdges = VirtualCutFragmentEdges(rangeID: gesture.edges.rangeID, start: start, end: end)
                onCutEdgeCommit?(gesture.edges, gesture.edge, landing.frame, landing.time)
            }
        } else if let markDrag {
            finishMarkDrag(commit: true)
            if !markDrag.started, let index { onFilmSeek?(index.seconds(forFrame: markDrag.handle.frame)) }
        } else if let drag, !drag.hasMoved, cutTimeline != nil {
            onFilmSeek?(pressedFilmTarget.seconds)
        } else if let drag, !drag.hasMoved {
            let origin = filmLayout
            let originTime = filmDisplayTime
            let target = pressedFilmTarget
            stopFilmTransition()
            if previewsSeekFrames, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let onFilmClickPreview {
                onFilmClickPreview(target.seconds)
            } else {
                onFilmSeek?(target.seconds)
            }
            // Keep the pointer-down scale while paused at the clicked frame, so refocusing cannot move the head.
            if paused, effectiveFilmMode == .lens, !usesInlineFilmLens, index?.frameNumber(forSeconds: target.seconds) == position {
                filmClickProjectionCenter = target.projectionCenter
            }
            animateFilmClick(from: origin, time: originTime)
        } else if let drag, allowsFilmDragMotion {
            finishFilmDrag(drag, timestamp: event.timestamp)
        }
        drag = nil; overviewDrag = false; requestedTimes = []
        if completedDrag { onScrubEnded?() }
        updateDesiredImages(); needsDisplay = true; scheduleControlHide()
        updateFilmPointer(event.locationInWindow)
        onEnterExit?()
        updateHover(at: convert(event.locationInWindow, from: nil))
    }
    private var allowsFilmDragMotion: Bool {
        cutTimeline == nil && animatesFilmClicks && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private func finishFilmDrag(_ drag: TimelineFilmDrag, timestamp: Double) {
        if filmStretch != 0 {
            let stretch = filmStretch
            let duration = 0.11
            isFilmDragTransition = true
            startFilmTransition(duration: duration) { view, elapsed in
                let remaining = 1 - elapsed / duration
                view.filmStretch = stretch * remaining * remaining * remaining
            }
        } else if let coast = drag.release(at: timestamp,
                                           duration: TimelineFilmDrag.Coast.defaultDuration * filmSeekPreviewSettings.motionScale),
                  let onFilmCoast {
            var lastSample = 0.0
            let duration = coast.duration
            isFilmDragTransition = true
            startFilmTransition(duration: duration) { view, elapsed in
                let target = coast.seconds(at: elapsed)
                if elapsed >= duration || elapsed - lastSample >= 1.0 / 30 {
                    lastSample = elapsed
                    guard onFilmCoast(target) else { view.stopFilmTransition(); return }
                }
                view.presentedFilmTime = target
            }
        }
    }

    func cancelFilmDragMotion() {
        if isFilmDragTransition { stopFilmTransition(); updateDesiredImages() }
        if horizontalFilmScroll { cancelFilmScroll(); needsDisplay = true }
    }
    override func resetCursorRects() {
        super.resetCursorRects()
        if !seekArea.isEmpty { addCursorRect(seekArea, cursor: wantsFilm ? .openHand : .pointingHand) }
    }
    /// Another input took over the playhead: its next film gesture must start at that new position.
    func cancelFilmScroll() {
        if isAnimatingFilmClick { stopFilmTransition() }
        scrollRest?.cancel(); scrollRest = nil
        horizontalFilmScroll = false; horizontalFilmMomentum = false
        scrolling = false; scrollHasSought = false; scrollTime = nil
    }

    /// A controller's relative movement in timeline points, using exactly the horizontal trackpad's local scale.
    /// Keep subframe target time between pulses even when the displayed playhead has rounded to a frame.
    var isScrollingFoldedFilm: Bool { scrolling && !showsFilmstrip }

    func scrollFilm(by points: Double, reveal: Bool = true) {
        guard duration > 0, points.isFinite, points != 0 else { return }
        if horizontalFilmScroll { cancelFilmScroll() }
        hideFilmWork?.cancel(); hideFilmWork = nil
        if reveal, !showsFilmstrip { setFilmRevealed(true) }
        scrolling = true; scrollRest?.cancel()
        if showsFilmstrip { showControls() }
        if !scrollHasSought { scrollHasSought = true; onFilmScrubBegan?() }
        clearHover()
        moveFilm(by: points)
        scheduleFilmScrollRest()
        onEnterExit?()
    }

    private func moveFilm(by points: Double) {
        stopFilmTransition()
        let target = min(duration, max(0, (scrollTime ?? currentSeconds) + points * scale.secondsPerPoint))
        scrollTime = target
        if cutTimeline != nil || index?.frameNumber(forSeconds: target) != position { onFilmSeek?(target) }
    }

    private func scheduleFilmScrollRest() {
        let rest = DispatchWorkItem { [weak self] in
            guard let self else { return }
            horizontalFilmScroll = false; horizontalFilmMomentum = false
            let completedSeek = scrollHasSought
            scrolling = false; scrollHasSought = false; scrollTime = nil; scrollRest = nil
            if completedSeek { onScrubEnded?() }
            needsDisplay = true
            saveLensPreferences()
            updateDesiredImages(); updateFilmPointer(window?.mouseLocationOutsideOfEventStream)
        }
        scrollRest = rest
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: rest)
    }

    private func refineInlineFilm(at point: NSPoint, with event: NSEvent) {
        guard event.momentumPhase.isEmpty, !event.phase.contains(.cancelled) else { return }
        guard drag == nil, !overviewDrag else { return }
        let dx = Double(event.scrollingDeltaX), dy = Double(event.scrollingDeltaY)
        guard dx != 0 || dy != 0 else { return }
        if isAnimatingFilmClick { stopFilmTransition() }
        aimInlineFilm(at: point)
        let began = event.phase.contains(.began) || event.timestamp - inlineFilmWheelTime > 0.2
        inlineFilmWheelTime = event.timestamp
        let sample = ScrollSample(deltaX: dx, deltaY: event.hasPreciseScrollingDeltas ? dy : -dy,
            precise: event.hasPreciseScrollingDeltas, momentum: false, began: began, time: event.timestamp, modifiers: [])
        let steps = inlineFilmSteps.steps(for: sample)
        guard steps != 0, let id = inlineFilmCell else { return }
        inlineDecodeDelay?.cancel()
        inlineDecodeDelay = nil
        stopInlineFilmAnimation(keepPresentation: true)
        let layout = filmLayout
        var fine = inlineFilmFine ?? (layout, id, 0)
        fine.steps = min(12, max(-12, fine.steps + steps))
        inlineFilmFine = fine
        inlineFilmLayout = fine.layout.refiningHover(on: fine.id, by: fine.steps)
        updateDesiredImages()
        needsDisplay = true
    }

    override func scrollWheel(with event: NSEvent) {
        guard cutEdgeGesture == nil, markDrag == nil else { return }
        if transport.handleVolumeScroll(event) { return }
        let point = convert(event.locationInWindow, from: nil)
        if offersExpansion, grip.frame.contains(point) || expansion.rect.contains(point) { return }
        let continuingMomentum = horizontalFilmScroll && !event.momentumPhase.isEmpty
        if wantsFilm, duration > 0, usesInlineFilmLens, film.contains(point), !isOverControls(point),
           !continuingMomentum, !event.modifierFlags.contains(.option) {
            refineInlineFilm(at: point, with: event)
            return
        }
        if wantsFilm, duration > 0, continuingMomentum || (seekArea.contains(point) && !isOverControls(point)) {
            let dx = Double(event.scrollingDeltaX), dy = Double(event.scrollingDeltaY)
            if !event.momentumPhase.isEmpty {
                guard horizontalFilmScroll, allowsFilmDragMotion else { return }
                if event.momentumPhase.contains(.ended) || event.momentumPhase.contains(.cancelled) {
                    cancelFilmScroll(); updateDesiredImages(); needsDisplay = true
                } else if dx != 0 {
                    let target = min(duration, max(0, (scrollTime ?? currentSeconds) - dx * scale.secondsPerPoint))
                    guard onFilmCoast?(target) == true else {
                        cancelFilmScroll(); updateDesiredImages(); needsDisplay = true
                        return
                    }
                    scrollTime = target
                    horizontalFilmMomentum = true
                    scrollRest?.cancel()
                    scheduleFilmScrollRest()
                    needsDisplay = true
                }
                return
            }
            if horizontalFilmScroll, event.phase.contains(.cancelled) {
                cancelFilmScroll(); updateDesiredImages(); needsDisplay = true
                return
            }
            if event.phase.contains(.began) || (horizontalFilmScroll &&
                (!event.hasPreciseScrollingDeltas || event.modifierFlags.contains(.option))) { cancelFilmScroll() }
            guard dx != 0 || dy != 0 else { return }
            if isAnimatingFilmClick { stopFilmTransition() }
            scrolling = true; scrollRest?.cancel(); showControls()
            clearHover()
            if !scrollHasSought, !event.modifierFlags.contains(.option) {
                scrollHasSought = true; onFilmScrubBegan?()
            }
            if event.modifierFlags.contains(.option) {
                let delta = abs(dx) > abs(dy) ? -dx : dy
                let amount = delta * (event.hasPreciseScrollingDeltas ? 0.02 : 0.2)
                if effectiveFilmMode == .segment { lensSeconds = min(30, max(0.1, lensSeconds * exp(amount))) }
                else { lensDensity = min(TimelineFilmLayout.maximumOutsideDensity, max(0.5, lensDensity * exp(-amount))) }
                requestedTimes = []; needsDisplay = true
            } else if event.hasPreciseScrollingDeltas && (horizontalFilmScroll || abs(dx) > abs(dy)) {
                horizontalFilmScroll = true
                moveFilm(by: -dx)
                needsDisplay = true
            } else {
                let sample = ScrollSample(deltaX: dx, deltaY: event.hasPreciseScrollingDeltas ? dy : -dy,
                    precise: event.hasPreciseScrollingDeltas,
                    momentum: false, began: event.phase.contains(.began), time: event.timestamp, modifiers: [])
                let steps = filmSteps.steps(for: sample)
                if steps != 0 {
                    let layout = filmLayout
                    let loaded = Set(layout.cells.compactMap(\.seconds).filter { images[imageTime($0)] != nil })
                    var tolerance = 0.0
                    if let index, frameCount > 1 {
                        let other = position < frameCount - 1 ? position + 1 : max(0, position - 1)
                        tolerance = abs(index.seconds(forFrame: other) - currentSeconds)
                    }
                    if let time = layout.stepSample(from: scrollTime ?? currentSeconds, by: steps,
                        available: loaded, tolerance: tolerance) {
                        scrollTime = time
                        transitionFilm(to: time)
                        onFilmSeek?(time)
                    }
                }
            }
            scheduleFilmScrollRest()
            onEnterExit?()
        } else { onScroll?(event) }
    }
    private func animateFilmClick(from origin: TimelineFilmLayout, time: Double) {
        guard animatesFilmClicks, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              wantsFilm, abs(currentSeconds - time) > 1e-9 else { return }
        let keepsProjection = filmClickProjectionCenter != nil
        let arrival = keepsProjection ? makeFilmLayout(center: currentSeconds) : filmLayout
        cancelFilmstripRequests()
        let motion = TimelineClickMotion(from: time, arrival: arrival.lens,
                                         durationScale: filmSeekPreviewSettings.motionScale)
        let start = motion.sample(elapsed: 0, target: currentSeconds)
        presentedFilmTime = start.center
        if !keepsProjection, start.outgoingOpacity > 0 { outgoingFilm = (origin, CGFloat(start.outgoingOpacity)) }
        startFilmTransition(duration: motion.duration) { view, elapsed in
            let sample = motion.sample(elapsed: elapsed, target: view.currentSeconds)
            view.presentedFilmTime = sample.center
            view.outgoingFilm = !keepsProjection && sample.outgoingOpacity > 0 ? (origin, CGFloat(sample.outgoingOpacity)) : nil
        }
    }

    /// A finite geometry-only transition; it never decodes a frame or creates an idle display link.
    private func transitionFilm(to seconds: Double) {
        let from = presentedFilmTime ?? currentSeconds
        stopFilmTransition()
        guard let index, allowsFilmDragMotion else { return }
        let frame = index.frameNumber(forSeconds: seconds)
        let target = index.seconds(forFrame: frame)
        guard abs(target - from) > 1e-9 else { return }
        transitionFrame = frame; presentedFilmTime = from
        let duration = 0.18 * filmSeekPreviewSettings.motionScale
        startFilmTransition(duration: duration) { view, elapsed in
            view.presentedFilmTime = from + (target - from) * (1 - pow(1 - elapsed / duration, 3))
            view.needsDisplay = true
            view.displayIfNeeded()
        }
    }
    private func startFilmTransition(duration: Double, update: @escaping @MainActor (SeekBarView, Double) -> Void) {
        let began = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            MainActor.assumeIsolated {
                guard self.wantsFilm, self.alphaValue > 0.01, self.window?.occlusionState.contains(.visible) == true else {
                    self.stopFilmTransition(); return
                }
                let elapsed = ProcessInfo.processInfo.systemUptime - began
                let wasDragMotion = self.isFilmDragTransition
                update(self, min(elapsed, duration))
                if elapsed >= duration || self.filmTransition == nil {
                    self.stopFilmTransition()
                    self.updateDesiredImages()
                    if wasDragMotion { self.updateFilmPointer(self.window?.mouseLocationOutsideOfEventStream) }
                }
                self.needsDisplay = true
            }
        }
        filmTransition = timer; RunLoop.main.add(timer, forMode: .common)
    }
    private func stopFilmTransition() {
        if presentedFilmTime != nil || filmStretch != 0 { needsDisplay = true }
        filmTransition?.invalidate(); filmTransition = nil; presentedFilmTime = nil; transitionFrame = nil
        outgoingFilm = nil
        isFilmDragTransition = false; filmStretch = 0
    }
    private func fraction(_ x: CGFloat) -> Double { min(1, max(0, Double((x - track.minX) / max(1, track.width)))) }
    private func showControls() {
        hideControls?.cancel(); hideControls = nil
        setTransportVisible(true)
    }
    private func setTransportVisible(_ visible: Bool) {
        let alpha: CGFloat = visible ? 1 : 0
        guard transport.alphaValue != alpha else { return }
        transport.setAccessibilityHidden(!visible)
        modeControl.setAccessibilityHidden(!visible)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Chrome.Motion.duration(0.15)
            transport.animator().alphaValue = alpha
            modeControl.animator().alphaValue = alpha
        }
    }
    private func scheduleControlHide() {
        hideControls?.cancel(); hideControls = nil
        guard !retainsPlaybackControls else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            hideControls = nil
            guard !pointerInside, !isInteracting, !retainsPlaybackControls else { return }
            setTransportVisible(false)
        }
        hideControls = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu(title: "Timeline")
        menu.delegate = self
        let point = convert(event.locationInWindow, from: nil)
        let seconds = wantsFilm ? filmTarget(at: point.x, in: filmLayout) : fraction(point.x) * duration
        if onEditFragment != nil, let span = cutTimeline?.location(at: seconds)?.spanIndex {
            let item = NSMenuItem(title: "Edit This Fragment", action: #selector(editFragment(_:)), keyEquivalent: "")
            item.target = self; item.tag = span; menu.addItem(item)
            menu.addItem(.separator())
        }
        for (title, value) in [("Hide Filmstrip", 0), ("Small Thumbnails", 36), ("Medium Thumbnails", 64), ("Large Thumbnails", 96)] {
            let item = NSMenuItem(title: title, action: #selector(setFilmHeight(_:)), keyEquivalent: "")
            item.target = self; item.tag = value; item.state = Int(stripHeight) == value ? .on : .off; menu.addItem(item)
        }
        menu.addItem(.separator())
        let lens = NSMenuItem(title: "Filmstrip Settings…", action: #selector(showLensControls), keyEquivalent: "")
        lens.target = self; menu.addItem(lens)
        for mode in TimelineFilmMode.allCases {
            let item = NSMenuItem(title: mode.title, action: #selector(selectFilmMode(_:)), keyEquivalent: "")
            item.target = self; item.tag = mode.rawValue; item.state = effectiveFilmMode == mode ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let inertia = NSMenuItem(title: "Inertial Filmstrip Motion", action: #selector(toggleFilmClickInertia), keyEquivalent: "")
        inertia.target = self; inertia.state = animatesFilmClicks ? .on : .off; menu.addItem(inertia)
        let pin = NSMenuItem(title: "Pin Filmstrip (⇧⌘L)", action: #selector(pinFilm), keyEquivalent: "")
        pin.target = self; pin.state = filmPinned ? .on : .off; menu.addItem(pin)
        let hide = NSMenuItem(title: "Fold Filmstrip (⌘L)", action: #selector(foldFilm), keyEquivalent: "")
        hide.target = self; menu.addItem(hide)
        menu.addItem(.separator())
        let item = NSMenuItem(title: "Always Show Playback Controls", action: #selector(toggleAlwaysControls), keyEquivalent: "")
        item.target = self; item.state = alwaysControls ? .on : .off; menu.addItem(item)
        return menu
    }

    @objc private func editFragment(_ item: NSMenuItem) { onEditFragment?(item.tag) }
    func menuWillOpen(_ menu: NSMenu) {
        if isAnimatingFilmClick { stopFilmTransition() }
        contextMenuOpen = true; hideFilmWork?.cancel(); hideFilmWork = nil; showControls()
        clearHover()
    }
    func menuDidClose(_ menu: NSMenu) {
        contextMenuOpen = false
        updateFilmPointer(window?.mouseLocationOutsideOfEventStream)
        updateDesiredImages(); scheduleControlHide(); onEnterExit?()
    }
    @objc func showLensControls() {
        presentLensControls(relativeTo: self, compact: false)
    }

    @discardableResult func showMiniLensControls(relativeTo anchor: NSView) -> Bool {
        presentLensControls(relativeTo: anchor, compact: true)
    }

    func closeMiniLensControls() {
        if miniLensPopover { lensPopover.performClose(nil) }
    }

    @discardableResult private func presentLensControls(relativeTo anchor: NSView, compact: Bool) -> Bool {
        if lensPopover.isShown { lensPopover.performClose(nil); return false }
        clearHover()
        stopFilmTransition()
        if !compact, filmstripEnabled { setFilmRevealed(true) }
        let panel: TimelineLensControls
        if let existing = lensPopover.contentViewController as? TimelineLensControls { panel = existing }
        else {
            panel = TimelineLensControls()
            panel.onChange = { [weak self] seconds, focus, crop, magnification, density in
                self?.configureLens(seconds: seconds, focus: focus, crop: crop, magnification: magnification, density: density)
            }
            panel.onHeightChange = { [weak self] in self?.configureFilmHeight($0) }
            panel.onStretchChange = { [weak self] in self?.configureThumbnailStretch($0) }
            panel.onMiniSizeChange = { [weak self] width, height in self?.onMiniFilmSizeChange?(width, height) }
            panel.onContentSizeChange = { [weak self] size in
                guard let self else { return }
                lensPopover.contentSize = size
                if lensPopover.isShown {
                    DispatchQueue.main.async { [weak self] in self?.syncLensPopoverSize() }
                }
            }
            panel.onFramePreviewChange = { [weak self] enabled in
                self?.previewsSeekFrames = enabled
                UserDefaults.standard.set(enabled, forKey: "timeline-click-preview-frames")
            }
            panel.onPreviewTuningChange = { [weak self] settings in
                self?.filmSeekPreviewSettings = settings
                UserDefaults.standard.set(settings.milliseconds, forKey: "timeline-preview-duration-ms")
                UserDefaults.standard.set(settings.rateIndex, forKey: "timeline-preview-rate")
            }
            panel.onInertiaChange = { [weak self] enabled in
                self?.animatesFilmClicks = enabled
                UserDefaults.standard.set(enabled, forKey: "timeline-click-inertia")
            }
            lensPopover.contentViewController = panel
            lensPopover.behavior = .transient; lensPopover.delegate = self
        }
        panel.setValues(seconds: lensSeconds, focus: lensFocus, crop: lensCrop,
                        magnification: lensMagnification, density: lensDensity, mode: effectiveFilmMode,
                        height: Double(stripHeight), stretch: thumbnailStretch)
        panel.setMiniSize(width: miniFilmSize.width, height: miniFilmSize.height)
        panel.showMiniSection(compact)
        panel.previewsSeekFrames = previewsSeekFrames
        panel.previewSettings = filmSeekPreviewSettings
        panel.animatesFilmstrip = animatesFilmClicks
        let source = compact ? anchor.bounds : NSRect(x: bounds.midX - 1, y: film.minY, width: 2, height: film.height)
        miniLensPopover = compact
        lensPopover.show(relativeTo: source, of: anchor, preferredEdge: .maxY)
        return lensPopover.isShown
    }

    private func syncLensPopoverSize() {
        guard lensPopover.isShown, let panel = lensPopover.contentViewController as? TimelineLensControls else { return }
        // AppKit can restore the previous popover size while it mounts the retained content view.
        lensPopover.contentSize = panel.preferredContentSize
        panel.scrollToTop()
    }

    func popoverDidShow(_ notification: Notification) { syncLensPopoverSize() }
    @objc private func selectFilmMode(_ item: NSMenuItem) {
        if let mode = TimelineFilmMode(rawValue: item.tag) { setFilmMode(mode) }
    }
    func popoverDidClose(_ notification: Notification) {
        miniLensPopover = false
        saveLensPreferences()
        onLensPopoverClosed?()
        updateFilmPointer(window?.mouseLocationOutsideOfEventStream)
        updateDesiredImages(); scheduleControlHide(); onEnterExit?()
    }
    @objc private func setFilmHeight(_ item: NSMenuItem) {
        applyFilmHeight(CGFloat(item.tag), save: true)
    }
    private func applyFilmHeight(_ height: CGFloat, save: Bool) {
        filmClickProjectionCenter = nil
        stopFilmTransition()
        clearHover()
        cancelExpansionInput()
        expansionHeight = 0
        stripHeight = height
        cancelFilmstripRequests()
        if save { UserDefaults.standard.set(Double(stripHeight), forKey: "timeline-film-height") }
        if stripHeight > 0 { filmAutoRevealSuppressed = false; filmRevealed = true }
        else {
            filmRevealed = false; filmPinned = false
            UserDefaults.standard.set(false, forKey: "timeline-film-pinned")
        }
        onFilmVisibilityChange?(showsFilmstrip)
        onHeightChange?(preferredHeight); requestedTimes = []; needsLayout = true; needsDisplay = true
    }
    @objc private func pinFilm() { toggleFilmPin() }
    @objc private func foldFilm() { toggleFilmVisibility() }
    @objc private func toggleFilmClickInertia() {
        animatesFilmClicks.toggle()
        UserDefaults.standard.set(animatesFilmClicks, forKey: "timeline-click-inertia")
    }
    @objc private func toggleAlwaysControls() {
        if let onAlwaysControlsChange { onAlwaysControlsChange(!alwaysControls) }
        else { setAlwaysControls(!alwaysControls) }
    }

    @discardableResult func setAlwaysControls(_ shown: Bool) -> Bool {
        let changed = alwaysControls != shown
        alwaysControls = shown
        if UserDefaults.standard.bool(forKey: Self.alwaysControlsKey) != shown {
            UserDefaults.standard.set(shown, forKey: Self.alwaysControlsKey)
        }
        if shown { setPlaybackControlsVisible(true) }
        onEnterExit?()
        return changed
    }
}
