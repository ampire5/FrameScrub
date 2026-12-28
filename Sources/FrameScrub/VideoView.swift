import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import FrameScrubCore
import Metal
import QuartzCore

/// Draws the current frame with Core Image into an EDR-capable CAMetalLayer (HDR stays HDR on
/// capable displays), drives the display link and forwards input to closures.
final class VideoView: NSView, SubjectFocusVideo {
    var rotationClockwise = 0
    var onKeyDown: ((NSEvent) -> Void)?
    var onKeyUp: ((NSEvent) -> Void)?
    var onScroll: ((NSEvent) -> Void)?
    var onScrollGestureReset: (() -> Void)?
    var onHeldTrackpadStep: ((HeldTrackpadSwipe.Direction) -> Void)?
    var onMagnify: ((NSEvent) -> Void)?
    var onForceClick: (() -> Void)?
    var onThreeFingerDoubleTap: (() -> Void)?
    var onMouseButton: ((String) -> Void)?
    /// A single left click on the picture (the slots over the video hide).
    var onLeftClick: (() -> Void)?
    /// `MBTN_MID`, `MBTN_BACK`, `MBTN_FORWARD` went down: the button, the keyboard modifiers, whether the right button
    /// is held, and the event time.
    var onOtherButton: ((MouseButton, Modifiers, Bool, Double) -> Void)?
    /// The same buttons went up: the button and the event time.
    var onOtherButtonUp: ((MouseButton, Double) -> Void)?
    var onMouseMoved: (() -> Void)?
    /// The pointer came into the view or left it.
    var onEnterExit: (() -> Void)?
    var onOpenFile: ((URL) -> Void)?
    var onTick: ((Int?, PlaybackRefresh?) -> Void)?
    /// Called once, after the next picture is sent to the screen (then cleared).
    var onNextPicture: (() -> Void)?
    var onBenchPresented: (@MainActor @Sendable (Double) -> Void)?
    var onBenchVRPresentation: ((Int64) -> Void)?
    var onTimelinePresentation: ((Int, Bool) -> Void)?
    var timelinePresentationTarget: Int? {
        didSet { timelinePresentationAfter = submittedPicture }
    }
    var onDisplayRatioChange: (() -> Void)?
    var vrSnapshot: ((DecodedFrame, CGSize) -> VRViewSnapshot?)?
    var onVRLook: ((CGPoint, CGFloat) -> Void)?
    var onVRTilt: ((Double) -> Void)?
    var onVRHeightChange: ((Double) -> Void)?
    var onVRRestoreLook: ((VRViewpoint) -> Void)?
    var currentVRViewpoint: (() -> VRViewpoint)?
    var onVRZoom: ((Double) -> Void)?
    var onVRReset: (() -> Void)?
    var vrExportForeground: VRExportForeground?
    var vrExportTracksForeground: (() -> Bool)?
    private enum VRDragMode { case look, tilt, height }
    private var vrDrag: (press: CGPoint, last: CGPoint, viewpoint: VRViewpoint, mode: VRDragMode, started: Bool)?
    private var vrRightPress: (press: CGPoint, last: CGPoint, started: Bool)?
    private(set) var vrActive = false
    private var vrUsesScaler = false
    private(set) var presentedCapture: (frame: DecodedFrame, view: VRViewSnapshot?)?
    private var tracksCaptureAfterVR = false
    var captureState: PlayerCore.PresentedCapture {
        guard vrActive || tracksCaptureAfterVR else { return .ordinary }
        guard let presentedCapture else { return .waitingForPresentation }
        return .frame(presentedCapture.frame, presentedCapture.view)
    }
    var presentedVRView: (pts: Int64, view: VRViewSnapshot)? {
        guard let presentedCapture, let view = presentedCapture.view else { return nil }
        return (presentedCapture.frame.pts, view)
    }
    private var pictureEpoch = 0
    private var submittedPicture = 0
    private var confirmedPicture = 0
    private var timelinePresentationAfter = 0
    enum ScrubPresentationResult { case presented, failed, cancelled }

    private struct ScrubPresentation {
        let id: Int
        let frame: Int
        let completed: (ScrubPresentationResult) -> Void
        var submitted = false
    }
    private var scrubPresentationID = 0
    private var scrubPresentation: ScrubPresentation?
    var awaitingScrubFrame: Int? { scrubPresentation?.frame }
#if DEBUG
    var interceptBenchScrubPresentation: ((@escaping (Bool) -> Void) -> Void)?
    var onBenchFramePresented: (@MainActor @Sendable (Int) -> Void)?
#endif
    private var mayRetryVRDraw = true
    private var vrTransportPlaying = false
    private static let traceVRPresentation = ProcessInfo.processInfo.environment["FRAMESCRUB_TRACE_VR_PRESENTATION"] == "1"
    private var vrTraceCounts: [String: Int] = [:]
    var benchDropNextVRPresentation = false
    var benchHoldVRPresentation = false
    var vrLinkIsIdle: Bool { vrActive && frameLink?.isPaused == true }
    var viewportPixels: CGSize { metalLayer.drawableSize }
    private(set) var displayRatio = 1.0

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let context: CIContext
    private let metalLayer = CAMetalLayer()
    private lazy var drawableSource = VideoDrawableSource(layer: metalLayer)
    private var acquiringDrawable = false
    private var drawableRefresh: Int?
    private let outputColorSpace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!
    private var image: CIImage?
    private var interlacedFields: FieldOrder?
    private weak var fieldCache: FrameCache?
    private var reconstruction: FieldReconstruction?
    private var requestedReconstruction = false
    private var preparingFields = false
    private var automaticFields = false
    private var usedPreviousField = false
    private var fieldMethod = DeinterlaceMethod.match
    private var metalPicture: DecodedFrame?
    private var fieldFailure = false
    private var submittedField = false
    private struct FieldRequest: Sendable {
        let previous, frame, next: DecodedFrame
        let method: DeinterlaceMethod
        let order: FieldOrder
    }

    // A filter can wait for Metal. Only the serial worker does that. During a miss or
    // rapid seek Field Match stays visible until the latest requested picture is ready.
    private lazy var fieldWork = makeFieldWork()

    private func makeFieldWork() -> LatestVideoWork<FieldRequest?, DecodedFrame?> {
        let processor = MetalFieldProcessor()
        let work = LatestVideoWork<FieldRequest?, DecodedFrame?> { request in
            guard let request else { await processor.reset(); return nil }
            return try? await processor.process(request.frame, previous: request.previous, next: request.next,
                                                method: request.method, order: request.order)
        }
        work.onResult = { [weak self] request, result in
            guard let self, let request, currentFrame?.pixelBuffer === request.frame.pixelBuffer else { return }
            fieldFailure = result == nil
            metalPicture = result
            if result != nil { refreshFields() }
        }
        return work
    }

    private func resetMetalFields() {
        if fieldMethod != .match {
            fieldWork.invalidate()
            fieldWork.submit(nil)
        }
        metalPicture = nil
        submittedField = false
        fieldFailure = false
    }

    private func requestMetalFields() {
        guard !vrActive, fieldMethod != .match, !submittedField, !fieldFailure,
              let order = interlacedFields, let frame = currentFrame,
              let previous = fieldCache?.frame(frame.number - 1), let next = fieldCache?.frame(frame.number + 1),
              FieldReconstruction.canPair(frame, with: previous), FieldReconstruction.canPair(next, with: frame) else { return }
        submittedField = true
        fieldWork.submit(FieldRequest(previous: previous, frame: frame, next: next, method: fieldMethod, order: order))
    }

    // Both drawable acquisition and submission check this, including a drawable already in flight.
    var waitingForFields: Bool { !vrActive && interlacedFields != nil && preparingFields && metalPicture == nil }

    var deinterlacingStatus: String {
        guard automaticFields else { return "Off" }
        guard !vrActive else { return "Auto · VR bypass" }
        guard let interlacedFields else { return "Auto · No interlace flag" }
        if metalPicture != nil { return "Auto · " + fieldMethod.title }
        if preparingFields { return "Auto · Preparing" }
        guard reconstruction != nil else { return "Unavailable" }
        let order = interlacedFields == .topFirst ? "Top first" : "Bottom first"
        let method = usedPreviousField ? "Previous + current" : "Current only"
        if fieldFailure { return fieldMethod.title + " unavailable · Field Match" }
        return "Auto · Field Match · \(order) · \(method)"
    }

    func configureDeinterlacing(_ source: FieldOrder?, config: Config, cache: FrameCache) {
        automaticFields = config.deinterlace
        let fields = config.deinterlace ? source : nil
        let references = config.deinterlaceTemporal || config.deinterlaceMethod != .match ? cache : nil
        guard interlacedFields != fields || fieldCache !== references || fieldMethod != config.deinterlaceMethod else { return }
        resetMetalFields()
        fieldMethod = config.deinterlaceMethod
        fieldCache = references
        interlacedFields = fields
        if fields != nil, !requestedReconstruction {
            requestedReconstruction = true
            preparingFields = true
            Task { [weak self] in
                let filter = await Task.detached(priority: .userInitiated) { FieldReconstruction() }.value
                guard let self else { return }
                self.reconstruction = filter
                self.preparingFields = false
                if self.interlacedFields != nil { self.refreshFields() }
            }
        }
        requestMetalFields()
        refreshFields()
    }

    /// A seek can deliver the target before the backward worker reaches its neighbour.
    func refinePausedFields(at position: Int) {
        guard currentFrame?.number == position else { return }
        requestMetalFields()
        guard !vrActive, interlacedFields != nil, reconstruction != nil, !usedPreviousField,
              let frame = currentFrame, frame.number == position,
              let previous = fieldCache?.frame(position - 1),
              FieldReconstruction.canPair(frame, with: previous) else { return }
        refreshFields()
    }

    private func refreshFields() {
        guard currentFrame != nil else { return }
        rebuildImage()
        needsRender = true
        schedulePausedRender()
    }

    private func picture(_ frame: DecodedFrame, plan: ToneMapPlan, preview: Bool = false) -> CIImage {
        if !preview, !vrActive, let metalPicture {
            return FrameImageRenderer.displayImage(for: metalPicture, rotationClockwise: rotationClockwise, plan: plan)
        }
        if !vrActive, let interlacedFields, let reconstruction {
            let candidate = fieldCache?.frame(frame.number - 1)
            let previous = candidate.flatMap { FieldReconstruction.canPair(frame, with: $0) ? $0 : nil }
            if !preview { usedPreviousField = previous != nil }
            return reconstruction.displayImage(for: frame, previous: previous,
                                               order: interlacedFields, rotationClockwise: rotationClockwise, plan: plan)
        }
        return FrameImageRenderer.displayImage(for: frame, rotationClockwise: vrActive ? 0 : rotationClockwise, plan: plan)
    }
    let lowLatency = LowLatencyDisplay()
    var effectClock: (() -> Double)?
    private var llImage: CIImage? { lowLatency.image }
    private var llStatus: String { lowLatency.status }
    /// Changing either redraws the frame on screen, so a paused picture follows the settings at once.
    var scaleMode = ScaleMode.auto { didSet { if scaleMode != oldValue { needsRender = true } } }
    var sharpen = 0.3 { didSet { if sharpen != oldValue { needsRender = true } } }
    var artifactSettings = ArtifactFilterSettings() {
        didSet {
            guard artifactSettings != oldValue else { return }
            needsRender = true
            prepareArtifactFilters()
        }
    }
    private var artifactPipelines: ArtifactFilterPipelines?
    private var artifactPreparation: Task<Void, Never>?
    private var artifactPipelineError: String?
    private func prepareArtifactFilters() {
        guard artifactSettings.active, artifactPipelines == nil, artifactPreparation == nil, artifactPipelineError == nil else { return }
        let gpu = device
        artifactPreparation = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { () -> Result<ArtifactFilterPipelines, Error> in
                Result { try ArtifactFilterPipelines(device: gpu) }
            }.value
            guard !Task.isCancelled, let self else { return }
            self.artifactPreparation = nil
            switch result {
            case .success(let pipelines): self.artifactPipelines = pipelines
            case .failure(let error): self.artifactPipelineError = error.localizedDescription
            }
            self.needsRender = true
        }
    }
    /// Crop and pixel aspect of the upright picture.
    var geometry = DisplayGeometry.identity {
        didSet {
            guard geometry != oldValue else { return }
            needsRender = true
            syncPictureSize()
        }
    }
    /// Applied to the upright picture before screen scaling.
    private(set) var colorCorrection = ColorCorrection.identity
    private var previousColor: ColorCorrection?   // faded out over `colorFadeDuration`
    private var colorFadeStart: CFTimeInterval = 0
    private static let colorFadeDuration = 0.5
    private var skipCounter = SkippedFrameCounter()
    private var presentationLedger = PresentationLedger()
    private var presentationTicket: PresentationLedger.Ticket?
    private var lastPresentationAt: Double?
    private var diagnosticPlaying = true
    private var lastArrivalNumber: Int?
    private var diagnosticEpoch = UUID()
    private var frameTraceArrival: Int?
    private var lastOutputProbeHash: UInt32?
    var subjectFocusDiagnosticGroup: String {
        let focus = focusRenderer?.diagnosticLabel ?? "off.clean-true.no-mask"
        let source = currentFrame.map { "\(CVPixelBufferGetWidth($0.pixelBuffer))x\(CVPixelBufferGetHeight($0.pixelBuffer))" } ?? "none"
        let target = metalLayer.drawableSize
        return "filters-\(artifactSettings.summary).ll-\(llStatus).\(diagnosticPlaying ? "play" : "pause").\(focus).\(source).out-\(Int(target.width))x\(Int(target.height))"
    }
    private var llScaler: DisplayScaler!
    private var llZoomScaler: DisplayScaler!
    private var scaler: DisplayScaler!
    /// The zoomed picture's own scalers, so zooming in and back to Fit never throws away the fit scaler's cache.
    private var zoomScaler: DisplayScaler!
    /// Zoom and pan inside the picture (Loupe's gestures).
    let zoomPan = ZoomPan()
    /// Whether the zoom gestures may act now: a video is open and nothing (Home) covers it.
    var zoomAllowed: () -> Bool = { false }
    /// The left press is a pan of the zoomed picture, not a window drag.
    private var panPress = false
    private var imageIsHDR = false
    private var currentFrame: DecodedFrame?
    private var retainingOldDrawable = false
    private enum FilmSeekPictures {
        case frames([Int], FrameCache)
        case thumbnails([CGImage])

        var count: Int {
            switch self {
            case .frames(let numbers, _): numbers.count
            case .thumbnails(let images): images.count
            }
        }
    }
    private var filmSeekPreview: (began: CFTimeInterval, target: Int, pictures: FilmSeekPictures, duration: Double, slot: Int)?
    private var cachedSeekPreview: (target: Int, image: CGImage)?
    private var filmSeekRefreshInterval = 1.0 / 60
    private var filmSeekRenderCost = 0.0
    private var lastFilmSeekSample = -Double.infinity
    private var filmSeekRenderSample: (buffer: MTLCommandBuffer, encodeCost: Double)?
    private var headroom = 1.0
    private var headroomCheck = 0
    private var immediateRenderQueued = false
    private var submittedSinceDisplayTick = false
    private var needsRender = false {
        didSet {
            guard needsRender else { return }
            mayRetryVRDraw = true
            wakeVRLink()
        }
    }
    private var frameLink: CADisplayLink?

    /// Home covers the closed player. Its Metal surface needs neither a blank drawable nor playback ticks.
    var isParkedOnHome = false {
        didSet {
            guard isParkedOnHome != oldValue else { return }
            isHidden = isParkedOnHome
            frameLink?.isPaused = isParkedOnHome
            if !isParkedOnHome { needsRender = true }
        }
    }
    private var rightUsedAsModifier = false
    private var heldTrackpadSwipe = HeldTrackpadSwipe()
    private var videoClick = VideoClick()
    private var threeFingerTap = ThreeFingerDoubleTap<TouchIdentity>()

    // NSTouch instances are transient. AppKit gives each contact a stable Objective-C identity.
    private struct TouchIdentity: Hashable {
        let value: any NSObjectProtocol

        static func == (lhs: Self, rhs: Self) -> Bool { lhs.value.isEqual(rhs.value) }
        func hash(into hasher: inout Hasher) { hasher.combine(value.hash) }
    }
    private var trackpadPanStart: ViewTransform?
    private let flashLayer = CALayer()

    private var focusRenderer: (any SubjectFocusRendering)?
    var subjectFocus: SubjectFocusStyle? { focusRenderer?.style }
#if DEBUG
    var benchSubjectFocusWorker: ObjectIdentifier? { focusRenderer?.benchWorkerID }
#endif
    private var framePlaying = true

    init() {
        device = MTLCreateSystemDefaultDevice()!
        commandQueue = device.makeCommandQueue()!
        context = CIContext(mtlDevice: device, options: [.cacheIntermediates: false])
        super.init(frame: .zero)
        allowedTouchTypes = [.indirect]
        pressureConfiguration = NSPressureConfiguration(pressureBehavior: .primaryDeepClick)
        lowLatency.onChange = { [weak self] in self?.needsRender = true }
        llScaler = DisplayScaler(device: device, context: context)
        llZoomScaler = DisplayScaler(device: device, context: context)
        scaler = DisplayScaler(device: device, context: context)
        zoomScaler = DisplayScaler(device: device, context: context)
        zoomPan.onChange = { [weak self] in self?.needsRender = true }
        metalLayer.device = device
        metalLayer.pixelFormat = .rgba16Float
        metalLayer.wantsExtendedDynamicRangeContent = true
        metalLayer.colorspace = outputColorSpace
        metalLayer.framebufferOnly = false
        if ProcessInfo.processInfo.environment["FRAMESCRUB_DIAGNOSTIC_TWO_DRAWABLES"] == "1" {
            metalLayer.maximumDrawableCount = 2
        }
        metalLayer.isOpaque = true
        metalLayer.backgroundColor = NSColor.black.cgColor
        layer = metalLayer
        wantsLayer = true
        flashLayer.backgroundColor = NSColor.white.cgColor
        flashLayer.opacity = 0
        metalLayer.addSublayer(flashLayer)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var acceptsFirstResponder: Bool { true }

    /// Stops the display link (it retains its target) so the view can be released.
    func stop() {
        focusRenderer?.stop()
        focusRenderer = nil
        cancelFilmSeekPreview()
        filmSeekRenderSample = nil
        artifactPreparation?.cancel(); artifactPreparation = nil
        lowLatency.clear()
        frameLink?.invalidate()
        frameLink = nil
        NotificationCenter.default.removeObserver(self)
    }

    private var activeDisplayScaler: DisplayScaler {
        zoomPan.isAtFit ? (llImage == nil ? scaler : llScaler) : (llImage == nil ? zoomScaler : llZoomScaler)
    }

    var displayScalerName: String {
        if vrActive && !vrUsesScaler { return "Bilinear" }
        switch (vrActive ? zoomScaler! : activeDisplayScaler).lastChoice {
        case .none: return "—"
        case .bilinear: return "Bilinear"
        case .lanczos: return "Lanczos"
        case .metalFX: return "MetalFX"
        }
    }

    /// The scaler in use, for the stats: "MetalFX", "Lanczos".
    var scalerText: String {
        if vrActive { return vrUsesScaler ? "VR · \(zoomScaler.statusText)" : "VR · Bilinear projection" }
        let active = activeDisplayScaler
        let scale = active.statusText.replacingOccurrences(of: "Scaling: ", with: "")
        return scale + "; " + llStatus + "; " + (artifactPipelineError.map { "Filters unavailable: " + $0 } ?? active.artifactStatus)
    }
    /// Frames that were replaced before they were drawn.
    var skippedFrames: Int { skipCounter.skipped }

    func setColorCorrection(_ color: ColorCorrection, fade: Bool) {
        previousColor = fade ? colorCorrection : nil
        colorCorrection = color
        colorFadeStart = CACurrentMediaTime()
        needsRender = true
    }

    /// The picture on screen before scaling and colour correction (SDR frames as decoded).
    var displayedImage: CIImage? { image }
    /// The displayed frame without the parts the aspect cuts off (black bars): what auto colour analyses.
    var shownPicture: CIImage? { image.map(geometry.cropped) }

    func setVRActive(_ active: Bool) {
        guard active != vrActive else { return }
        let pendingRender = needsRender
        cancelTrackpadGestures()
        cancelFilmSeekPreview()
        if !active { tracksCaptureAfterVR = presentedCapture != nil || submittedPicture > confirmedPicture }
        vrActive = active
        resetMetalFields()
        requestMetalFields()
        vrUsesScaler = false
        if !active { frameLink?.isPaused = isParkedOnHome }
        lowLatency.clear()
        zoomPan.reset()
        focusRenderer?.clearPicture(releaseResources: active)
        rebuildImage()
        if !active { focusRenderer?.receivePicture() }
        if currentFrame == nil { needsRender = pendingRender }
        refreshVRView()
    }

    func refreshVRView() {
        guard currentFrame != nil else { return }
        needsRender = true
        schedulePausedRender()
    }

    func setVRTransportPlaying(_ playing: Bool) {
        vrTransportPlaying = playing
        if playing || needsRender { wakeVRLink() }
        else if vrActive, filmSeekPreview == nil { frameLink?.isPaused = true }
    }

    private func wakeVRLink() {
        guard vrActive, !isParkedOnHome, let frameLink, frameLink.isPaused,
              vrTransportPlaying || window?.occlusionState.contains(.visible) == true else { return }
        frameLink.isPaused = false
    }

    /// Drops the displayed frame (used when a new file is opened). The old picture stays on screen until the next
    /// one is drawn, unless `blank` paints the view black now (nothing will follow: an error, no file left).
    func clear(blank: Bool = false, keepingPicture: Bool = false) {
        if let request = scrubPresentation { finishScrubPresentation(request.id, result: .cancelled) }
        cancelFilmSeekPreview()
        filmSeekRenderSample = nil
        filmSeekRenderCost = 0
        lastFilmSeekSample = -.infinity
        lowLatency.clear()
        if !keepingPicture {
            image = nil
            imageIsHDR = false
            zoomPan.reset()
        }
        currentFrame = nil
        resetMetalFields()
        usedPreviousField = false
        pictureEpoch &+= 1
        submittedPicture = 0
        confirmedPicture = 0
        timelinePresentationTarget = nil
        tracksCaptureAfterVR = false
        retainingOldDrawable = keepingPicture && !blank && (retainingOldDrawable || vrActive)
        presentedCapture = nil
        focusRenderer?.clearPicture(releaseResources: blank)
        skipCounter.reset()
        presentationLedger.reset(); presentationTicket = nil; lastPresentationAt = nil
        lastArrivalNumber = nil; diagnosticEpoch = UUID()
        frameTraceArrival = nil
        PlaybackFrameTrace.shared?.record(.resetView)
        submittedSinceDisplayTick = false
        needsRender = blank
    }

    func waitForScrubPresentation(of frame: Int, completed: @escaping (ScrubPresentationResult) -> Void) {
        scrubPresentationID &+= 1
        scrubPresentation = ScrubPresentation(id: scrubPresentationID, frame: frame, completed: completed)
#if DEBUG
        if let interceptBenchScrubPresentation {
            scrubPresentation?.submitted = true
            let id = scrubPresentationID
            interceptBenchScrubPresentation { [weak self] in
                self?.finishScrubPresentation(id, result: $0 ? .presented : .failed)
            }
            return
        }
#endif
        if currentFrame?.number == frame {
            needsRender = true
            schedulePausedRender()
        }
    }

    func cancelScrubPresentation() { scrubPresentation = nil }

    private func finishScrubPresentation(_ id: Int, result: ScrubPresentationResult) {
        guard let request = scrubPresentation, request.id == id else { return }
        scrubPresentation = nil
        request.completed(result)
    }

    private func failUnsubmittedScrubPresentation() {
        guard let request = scrubPresentation, !request.submitted, currentFrame?.number == request.frame else { return }
        finishScrubPresentation(request.id, result: .failed)
    }

    private func trackScrubPresentation(_ frame: Int, drawable: CAMetalDrawable, buffer: MTLCommandBuffer) {
        guard let request = scrubPresentation, request.frame == frame, !request.submitted else { return }
        scrubPresentation?.submitted = true
        let id = request.id
        let finished: @Sendable (Bool) -> Void = { [weak self] presented in
            DispatchQueue.main.async { [weak self] in
                self?.finishScrubPresentation(id, result: presented ? .presented : .failed)
            }
        }
        drawable.addPresentedHandler { finished($0.presentedTime > 0) }
        buffer.addCompletedHandler { if $0.status == .error { finished(false) } }
    }

    /// `playing`: false while paused, so a frame stepped or scrubbed to gets a finer mask.
    func show(_ frame: DecodedFrame, playing: Bool = true) {
        frameTraceArrival = PlaybackFrameTrace.shared?.record(.arrival(frame: frame.number, pts: frame.pts, playing: playing))
        traceVR("delivery", "pts=\(frame.pts) playing=\(playing) active=\(vrActive)")
        cancelFilmSeekPreview()
        if PlaybackDiagnostics.enabled {
            let replaced = presentationLedger.replacedBeforeSubmission
            presentationTicket = presentationLedger.arrive(at: PlaybackDiagnostics.now(), playing: playing)
            let group = subjectFocusDiagnosticGroup
            PlaybackDiagnostics.shared.record("arrivals", 1, group: group)
            if presentationLedger.replacedBeforeSubmission > replaced {
                PlaybackDiagnostics.shared.record("replaced_before_submit", 1, group: group)
            }
            if playing, framePlaying, let previous = lastArrivalNumber, frame.number > previous + 1 {
                // A media-number gap can also be a seek or speed change: do not call it a render drop.
                PlaybackDiagnostics.shared.record("source_gap_frames", Double(frame.number - previous - 1), group: group)
            }
            if playing != framePlaying { lastPresentationAt = nil }
            lastArrivalNumber = frame.number
        }
        skipCounter.frameArrived()
        retainingOldDrawable = false
        if currentFrame?.pixelBuffer !== frame.pixelBuffer || currentFrame?.number != frame.number {
            if submittedField && metalPicture == nil { fieldWork.invalidate() }
            metalPicture = nil
            submittedField = false
        }
        currentFrame = frame
        requestMetalFields()
        rebuildImage()
        needsRender = true
        framePlaying = playing
        focusRenderer?.receivePicture()
        schedulePausedRender()
    }

    private var canRenderPausedFrame: Bool {
        !isParkedOnHome && frameLink != nil && !framePlaying && image != nil && filmSeekPreview == nil &&
            focusRenderer?.affectsPicture != true && llImage == nil &&
            previousColor == nil && !zoomPan.isMoving &&
            window?.occlusionState.contains(.visible) == true
    }

    private func schedulePausedRender() {
        guard canRenderPausedFrame, !immediateRenderQueued, !submittedSinceDisplayTick else { return }
        immediateRenderQueued = true
        // Let this input finish. A newer picture or a filmstrip animation can replace it in the same turn.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.immediateRenderQueued = false
            guard self.canRenderPausedFrame, !self.submittedSinceDisplayTick else { return }
            self.render()
        }
    }

    func previewFilmSeek(from origin: Int, to target: Int, cache: FrameCache, settings: FilmSeekPreviewSettings) -> Bool {
        guard currentFrame?.number == target, canPreviewFilmSeek else { return false }
        let numbers = cache.readyFilmSeekFrames(from: origin, to: target)
        let budget = filmSeekBudget(available: numbers.count, thumbnails: false, settings: settings)
        guard budget.count >= 2 else { return false }
        filmSeekPreview = (CACurrentMediaTime(), target, .frames(budget.selectFrames(numbers, target: target), cache),
                           budget.duration, 0)
        needsRender = true
        return true
    }

    func previewFilmSeek(thumbnails: [CGImage], target: Int, settings: FilmSeekPreviewSettings) {
        guard !vrActive, currentFrame?.number == target, canPreviewFilmSeek else { return }
        let budget = filmSeekBudget(available: thumbnails.count, thumbnails: true, settings: settings)
        guard budget.count >= 2 else { return }
        filmSeekPreview = (CACurrentMediaTime(), target, .thumbnails(budget.select(thumbnails)), budget.duration, 0)
        needsRender = true
    }

    @discardableResult
    func previewCachedSeek(_ thumbnail: CGImage, target: Int) -> Bool {
        guard !vrActive, image != nil, canPreviewFilmSeek, filmSeekPreview == nil else { return false }
        cachedSeekPreview = (target, thumbnail)
        needsRender = true
        schedulePausedRender()
        return true
    }

    private func filmSeekBudget(available: Int, thumbnails: Bool, settings: FilmSeekPreviewSettings) -> FilmSeekRenderBudget {
        FilmSeekRenderBudget(available: available, thumbnails: thumbnails,
                             refreshInterval: filmSeekRefreshInterval, renderCost: filmSeekRenderCost, settings: settings)
    }

    func cancelFilmSeekPreview() {
        guard filmSeekPreview != nil || cachedSeekPreview != nil else { return }
        filmSeekPreview = nil
        cachedSeekPreview = nil
        needsRender = true
    }

    func updateFilmSeekPreview(position: Int, paused: Bool, unavailable: @autoclosure () -> Bool = false) {
        if let preview = filmSeekPreview, !paused || preview.target != position { cancelFilmSeekPreview() }
        if let preview = cachedSeekPreview, !paused || preview.target != position || unavailable() { cancelFilmSeekPreview() }
    }

    private var canPreviewFilmSeek: Bool {
        (vrActive || (focusRenderer?.affectsPicture != true && llImage == nil))
            && window?.occlusionState.contains(.visible) == true
    }

    private func advanceFilmSeekPreview() {
        guard let preview = filmSeekPreview else { return }
        let progress = (CACurrentMediaTime() - preview.began) / preview.duration
        guard progress < 1, canPreviewFilmSeek else { cancelFilmSeekPreview(); return }
        let slot = min(preview.pictures.count - 1, Int(progress * Double(preview.pictures.count)))
        if slot != preview.slot {
            filmSeekPreview?.slot = slot
            needsRender = true
        }
    }

    private func updateFilmSeekRenderBudget(_ link: CADisplayLink) {
        let refreshInterval = link.targetTimestamp - link.timestamp
        if refreshInterval > 0 { filmSeekRefreshInterval = refreshInterval }
        guard let sample = filmSeekRenderSample else { return }
        switch sample.buffer.status {
        case .completed:
            let gpuCost = max(0, sample.buffer.gpuEndTime - sample.buffer.gpuStartTime)
            let cost = min(0.10, sample.encodeCost + gpuCost)
            // Back off on the first expensive frame, recover gradually across successful renders.
            filmSeekRenderCost = max(cost, 0.75 * filmSeekRenderCost + 0.25 * cost)
        case .error: filmSeekRenderCost = 0.10
        default: return
        }
        filmSeekRenderSample = nil
    }

    /// Diagnostic interval boundaries must follow pause/resume even without another decoded frame.
    func diagnosticPlaybackChanged(playing: Bool) {
        guard PlaybackDiagnostics.enabled else { return }
        if playing != diagnosticPlaying {
            lastPresentationAt = nil
            presentationLedger.advancePlaybackPeriod()
        }
        diagnosticPlaying = playing
    }

    // MARK: Optional subject focus

    var subjectFocusFrame: SubjectFocusFrame? {
        guard let currentFrame else { return nil }
        return SubjectFocusFrame(frame: currentFrame, rotatedImage: rotationClockwise == 0 ? nil : image,
                                 playing: framePlaying)
    }

    func installSubjectFocusRenderer(_ renderer: (any SubjectFocusRendering)?) {
        guard focusRenderer != nil || renderer != nil else { return }
        focusRenderer?.stop()
        focusRenderer = renderer
        guard currentFrame != nil else { return }
        redrawSubjectFocus(immediately: false)
        schedulePausedRender()
    }

    func redrawSubjectFocus(immediately: Bool) {
        needsRender = true
        if immediately { render() }
    }

    private func rebuildImage() {
        guard let frame = currentFrame else { return }
        let plan = ToneMapPlan.resolve(range: frame.dynamicRange, displayHeadroom: headroom)
        image = picture(frame, plan: plan)
        imageIsHDR = plan != .none && plan != .toSDR
        syncPictureSize()
    }

    /// The zoom's picture: the shown part of the frame in square pixels.
    private func syncPictureSize() {
        guard let image else { return }
        zoomPan.setPictureSize(geometry.displaySize(of: image.extent.size))
    }

    private func refreshHeadroom() {
        let value = Double(window?.screen?.maximumExtendedDynamicRangeColorComponentValue ?? 1)
        guard value != headroom else { return }
        headroom = value
        lowLatency.displayHeadroom = value
        rebuildImage()
        needsRender = true
    }

    @objc private func screenChanged() { refreshHeadroom() }

    /// Backlog 4.7: a barely visible white flash (8 %, fading in 120 ms) when a frame is saved or copied.
    func flash() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        flashLayer.frame = metalLayer.bounds
        CATransaction.commit()
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.08
        fade.toValue = 0
        fade.duration = 0.12
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        flashLayer.add(fade, forKey: "flash")
    }

    // MARK: Display

    private func traceVR(_ stage: String, _ detail: @autoclosure () -> String) {
        guard Self.traceVRPresentation, vrTraceCounts[stage, default: 0] < 4 else { return }
        vrTraceCounts[stage, default: 0] += 1
        print("VR display \(stage): \(detail())")
    }

    private func retryPausedDraw(allowsTimelineRetry: Bool = true) {
        let target = allowsTimelineRetry && !framePlaying ? timelinePresentationTarget : nil
        let failedTarget = target.flatMap { $0 == currentFrame?.number ? $0 : nil }
        guard vrActive || tracksCaptureAfterVR || failedTarget != nil, !vrTransportPlaying else { return }
        // Give a paused picture one more display interval. New input or visibility
        // can start a fresh draw if the drawable remains unavailable.
        let retry = mayRetryVRDraw
        needsRender = retry
        mayRetryVRDraw = false
        if !retry, let failedTarget {
            timelinePresentationTarget = nil
            onTimelinePresentation?(failedTarget, false)
        }
    }

    private func finishPicture(_ frame: DecodedFrame, view: VRViewSnapshot?, epoch: Int, sequence: Int,
                               vrDraw: Bool, presentedAt: Double) {
        guard epoch == pictureEpoch, sequence > confirmedPicture else { return }
        if presentedAt > 0 {
            confirmedPicture = sequence
            if vrActive || vrDraw {
                presentedCapture = (frame, view)
            } else {
                presentedCapture = nil
                tracksCaptureAfterVR = false
            }
            if view != nil { onBenchVRPresentation?(frame.pts) }
            if timelinePresentationTarget == frame.number, sequence > timelinePresentationAfter {
                timelinePresentationTarget = nil
                onTimelinePresentation?(frame.number, true)
            }
        } else if sequence == submittedPicture, !needsRender {
            retryPausedDraw(allowsTimelineRetry: sequence > timelinePresentationAfter)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        cancelTrackpadGestures()
        frameLink?.invalidate()
        frameLink = nil
        guard window != nil else { return }
        let link = displayLink(target: self, selector: #selector(displayLinkFired(_:)))
        link.isPaused = isParkedOnHome
        link.add(to: .main, forMode: .common)
        frameLink = link
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self))
        NotificationCenter.default.removeObserver(self)
        NotificationCenter.default.addObserver(self, selector: #selector(screenChanged),
                                               name: NSWindow.didChangeScreenNotification, object: window)
        NotificationCenter.default.addObserver(self, selector: #selector(screenChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        refreshHeadroom()
        updateDrawableSize()
    }

    override func layout() {
        super.layout()
        updateDrawableSize()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        refreshHeadroom()
        updateDrawableSize()
    }

    private func updateDrawableSize() {
        let scale = window?.backingScaleFactor ?? 2
        metalLayer.contentsScale = scale
        metalLayer.drawableSize = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        zoomPan.setViewSize(metalLayer.drawableSize)
        needsRender = true
    }

    private func renderBlack(_ drawable: CAMetalDrawable, size: CGSize) {
        guard let commandBuffer = commandQueue.makeCommandBuffer() else { return }
        needsRender = false
        let destination = CIRenderDestination(width: Int(size.width), height: Int(size.height),
                                              pixelFormat: metalLayer.pixelFormat, commandBuffer: commandBuffer) {
            drawable.texture
        }
        _ = try? context.startTask(toRender: CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: size)), to: destination)
        commandBuffer.present(drawable)
        commandBuffer.commit()
        submittedSinceDisplayTick = true
    }

    @objc private func displayLinkFired(_ link: CADisplayLink) {
        let visible = window?.occlusionState.contains(.visible) == true
        let traceRefresh: Int?
        if let trace = PlaybackFrameTrace.shared {
            let size = metalLayer.drawableSize
            traceRefresh = trace.record(.refresh(timestamp: link.timestamp, target: link.targetTimestamp,
                                                  width: Int(size.width), height: Int(size.height),
                                                  visible: visible))
        } else { traceRefresh = nil }
        if Self.traceVRPresentation {
            traceVR(visible ? "visible tick" : "occluded tick", "dirty=\(needsRender) active=\(vrActive) parked=\(isParkedOnHome)")
        }
        updateFilmSeekRenderBudget(link)
        let refresh = visible ? PlaybackRefresh(timestamp: link.timestamp, targetTimestamp: link.targetTimestamp) : nil
        onTick?(traceRefresh, refresh)
        if let effectClock { lowLatency.tick(at: effectClock()) }
        advanceFilmSeekPreview()
        zoomPan.tick(timestamp: link.timestamp, targetTimestamp: link.targetTimestamp)
        headroomCheck += 1
        if headroomCheck % 30 == 0 { refreshHeadroom() }   // about twice a second at 60 Hz
        // A newer picture can always use this tick. Only an idle tick
        // opens an early submission slot for the next interval.
        submittedSinceDisplayTick = false
        render(traceRefresh: traceRefresh)
        if vrActive, !vrTransportPlaying,
           window?.occlusionState.contains(.visible) != true || (!needsRender && filmSeekPreview == nil) {
            link.isPaused = true
        }
    }

    private var hasVisibleRenderDemand: Bool {
        needsRender && !waitingForFields && !retainingOldDrawable && !benchHoldVRPresentation && !isParkedOnHome &&
            frameLink != nil && window?.occlusionState.contains(.visible) == true
    }

    private func render(traceRefresh: Int? = nil) {
        guard hasVisibleRenderDemand else { return }
        if !vrActive, focusRenderer?.isWaitingForMask(for: currentFrame?.number, at: CACurrentMediaTime()) == true { return }
        if filmSeekRenderSample != nil, canPreviewFilmSeek, filmSeekPreview != nil || cachedSeekPreview != nil { return }
        let size = metalLayer.drawableSize
        guard size.width >= 1, size.height >= 1 else { return }
        if let traceRefresh { drawableRefresh = traceRefresh }
        guard !acquiringDrawable else { return }
        acquiringDrawable = true
        drawableSource.acquire { [weak self] result in self?.drawableReady(result, requestedSize: size) }
    }

    private func drawableReady(_ result: VideoDrawableSource.Result, requestedSize: CGSize) {
        acquiringDrawable = false
        let traceRefresh = drawableRefresh
        drawableRefresh = nil
        // AppKit still owns the render state. A newer delivery can replace the picture, and a
        // resized, closed or parked view can discard this drawable without submitting it.
        guard hasVisibleRenderDemand, metalLayer.drawableSize == requestedSize else { return }
        guard let drawable = result.drawable else {
            if let trace = PlaybackFrameTrace.shared, let arrival = frameTraceArrival,
               let render = trace.record(.renderBegin(arrival: arrival, refresh: traceRefresh)) {
                trace.record(.renderFailed(render: render, stage: "drawable"))
            }
            traceVR("drawable unavailable", "size=\(requestedSize)")
            retryPausedDraw()
            failUnsubmittedScrubPresentation()
            return
        }
        let size = CGSize(width: drawable.texture.width, height: drawable.texture.height)
        guard abs(size.width - requestedSize.width) < 1, abs(size.height - requestedSize.height) < 1 else { return }
        if let image { draw(image, into: drawable, size: size, acquisition: result, traceRefresh: traceRefresh) }
        else { renderBlack(drawable, size: size) }
    }

    private func draw(_ image: CIImage, into drawable: CAMetalDrawable, size: CGSize,
                      acquisition: VideoDrawableSource.Result, traceRefresh: Int?) {
        var previewFrame: DecodedFrame?
        var previewThumbnail: CGImage?
        if let preview = filmSeekPreview {
            if canPreviewFilmSeek {
                switch preview.pictures {
                case .frames(let numbers, let cache): previewFrame = cache.frame(numbers[preview.slot])
                case .thumbnails(let images): previewThumbnail = images[preview.slot]
                }
            }
            if previewFrame == nil, previewThumbnail == nil { cancelFilmSeekPreview() }
        }
        if let preview = cachedSeekPreview {
            if canPreviewFilmSeek { previewThumbnail = preview.image }
            else { cancelFilmSeekPreview() }
        }
        let isPreview = previewFrame != nil || previewThumbnail != nil
        // An intermediate picture can miss a refresh. The destination still uses the normal render path.
        if isPreview, filmSeekRenderSample != nil { return }
        let renderStarted = CACurrentMediaTime()
        let sourceImage: CIImage
        let hdr: Bool
        if let previewFrame {
            let plan = ToneMapPlan.resolve(range: previewFrame.dynamicRange, displayHeadroom: headroom)
            sourceImage = picture(previewFrame, plan: plan, preview: true)
            hdr = plan != .none && plan != .toSDR
        } else {
            sourceImage = image
            hdr = imageIsHDR
        }
        let frameNumber = previewFrame?.number ?? currentFrame?.number ?? 0
        let aspect = geometry.aspect(of: sourceImage.extent.size)   // of the shown picture: cropped, in square pixels
        let fittedSize = size.width / size.height > aspect
            ? CGSize(width: (size.height * aspect).rounded(), height: size.height)
            : CGSize(width: size.width, height: (size.width / aspect).rounded())
        guard fittedSize.width >= 1, fittedSize.height >= 1 else { return }   // keeps needsRender set
        let now = CACurrentMediaTime()
        let diagnosticStart = PlaybackDiagnostics.enabled ? now : 0
        var effectGraphMilliseconds = 0.0
        let focus = vrActive ? nil : focusRenderer
        if focus?.isWaitingForMask(for: currentFrame?.number, at: now) == true { return }
        let waited = focus?.hasOlderMask(than: currentFrame?.number) == true
        let logFocusDraw = focus?.logsDraws == true
        let cpuStart = logFocusDraw ? StartupTrace.threadCPU() : 0
        let foreground = !isPreview && (vrActive || vrExportTracksForeground?() == true) ? vrExportForeground : nil
        foreground?.beginProjection()
        var submittedForeground = false
        defer { if !submittedForeground { foreground?.endProjection() } }
        let trace = isPreview ? nil : PlaybackFrameTrace.shared
        let traceRender = frameTraceArrival.flatMap { trace?.record(.renderBegin(arrival: $0, refresh: traceRefresh)) }
        if let traceRender { trace?.record(.drawable(render: traceRender, wait: acquisition.traceWait)) }
        traceVR("drawable", "size=\(size)")
        if PlaybackDiagnostics.enabled, !isPreview {
            PlaybackDiagnostics.shared.record("drawable_acquire_ms", acquisition.duration * 1000,
                                              group: subjectFocusDiagnosticGroup)
        }
        guard let commandBuffer = commandQueue.makeCommandBuffer() else {
            if let traceRender { trace?.record(.renderFailed(render: traceRender, stage: "commandBuffer")) }
            retryPausedDraw()
            if !isPreview { failUnsubmittedScrubPresentation() }
            return
        }
        needsRender = false
        let fit = fittedSize.height / geometry.cropRect(in: sourceImage.extent.size).height
        if !vrActive, !isPreview, abs(fit - displayRatio) > 0.001 {
            displayRatio = fit
            DispatchQueue.main.async { [weak self] in self?.onDisplayRatioChange?() }
        }
        let colorProgress = previousColor == nil ? 1 : (CACurrentMediaTime() - colorFadeStart) / Self.colorFadeDuration
        if colorProgress >= 1 { previousColor = nil } else { needsRender = true }   // keep drawing until the fade is done
        func colored(_ source: CIImage) -> CIImage {
            guard let previousColor else { return colorCorrection.apply(to: source) }
            return ColorCorrection.transition(from: previousColor, to: colorCorrection, progress: colorProgress, image: source)
        }
        if focus?.advanceFade(at: now) == true { needsRender = true }
        func focused(_ full: CIImage) -> CIImage {
            let start = PlaybackDiagnostics.enabled ? PlaybackDiagnostics.now() : 0
            let output = focus?.apply(to: full, at: now) ?? full
            if PlaybackDiagnostics.enabled { effectGraphMilliseconds += (PlaybackDiagnostics.now() - start) * 1000 }
            return output
        }
        let atFit = zoomPan.isAtFit, refine = !zoomPan.isMoving
        func place(_ full: CIImage, using scaler: DisplayScaler, zoomScaler: DisplayScaler) -> CIImage {
            if !atFit {
                return placeZoomed(focused(full), using: zoomScaler, refine: refine, hdr: hdr, frameNumber: frameNumber,
                                   colored: colored, commandBuffer: commandBuffer)
            }
            let source = geometry.cropped(focused(full))
            let fitted = scaler.scaled(colored(source), to: fittedSize, mode: scaleMode, sharpen: lowLatency.didUpscale ? 0 : sharpen, hdr: hdr, artifactSettings: artifactSettings, artifactPipelines: artifactPipelines, grainSeed: UInt32(truncatingIfNeeded: frameNumber),
                                       commandBuffer: commandBuffer)
            return fitted.transformed(by: CGAffineTransform(
                translationX: ((size.width - fitted.extent.width) / 2).rounded(),
                y: ((size.height - fitted.extent.height) / 2).rounded()))
        }
        let placed: CIImage
        var projectedView: VRViewSnapshot?
        if vrActive, let frame = previewFrame ?? currentFrame, let view = vrSnapshot?(frame, size),
           let projected = projectForDisplay(sourceImage, view: view, hdr: hdr, colored: colored, commandBuffer: commandBuffer) {
            placed = projected
            projectedView = view
        } else {
            let fallback: CIImage
            if vrActive, let frame = currentFrame, rotationClockwise != 0 {
                let plan = ToneMapPlan.resolve(range: frame.dynamicRange, displayHeadroom: headroom)
                fallback = FrameImageRenderer.displayImage(for: frame, rotationClockwise: rotationClockwise, plan: plan)
            } else { fallback = llImage ?? sourceImage }
            placed = place(fallback, using: llImage == nil ? scaler : llScaler, zoomScaler: llImage == nil ? zoomScaler : llZoomScaler)
        }
        let canvas = CGRect(origin: .zero, size: size)
        var composed = placed.composited(over: CIImage(color: .black).cropped(to: canvas))
        if let previewThumbnail {
            let source = CIImage(cgImage: previewThumbnail)
            let thumbnail = geometry.cropped(source)
            let display = geometry.displaySize(of: source.extent.size)
            if display.width > 0, display.height > 0 {
                let scale = min(2.5, min(canvas.width / display.width, canvas.height / display.height) * 0.34)
                let sx = display.width * scale / thumbnail.extent.width
                let sy = display.height * scale / thumbnail.extent.height
                let centered = thumbnail.transformed(by: CGAffineTransform(
                    a: sx, b: 0, c: 0, d: sy,
                    tx: canvas.midX - thumbnail.extent.midX * sx, ty: canvas.midY - thumbnail.extent.midY * sy))
                let veil = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.30)).cropped(to: canvas)
                composed = centered.composited(over: veil.composited(over: composed))
            }
        }
        let destination = CIRenderDestination(width: Int(size.width), height: Int(size.height),
                                              pixelFormat: metalLayer.pixelFormat, commandBuffer: commandBuffer) {
            drawable.texture
        }
        destination.colorSpace = outputColorSpace
        traceVR("graph", "\(projectedView == nil ? "fallback" : "projection") active=\(vrActive) pts=\(currentFrame?.pts.description ?? "none")")
        do {
            _ = try context.startTask(toRender: composed, to: destination)
            traceVR("CI", "encoded")
        } catch {
            if let traceRender { trace?.record(.renderFailed(render: traceRender, stage: "encode")) }
            traceVR("CI error", String(describing: error))
            retryPausedDraw(allowsTimelineRetry: !isPreview)
            if !isPreview { failUnsubmittedScrubPresentation() }
            return
        }
        if Self.traceVRPresentation, vrTraceCounts["handler", default: 0] < 4 {
            vrTraceCounts["handler", default: 0] += 1
            let pts = currentFrame?.pts
            commandBuffer.addCompletedHandler { buffer in
                print("VR display GPU: pts=\(String(describing: pts)) status=\(buffer.status.rawValue) error=\(String(describing: buffer.error))")
            }
            drawable.addPresentedHandler { drawable in
                print("VR display presented: pts=\(String(describing: pts)) time=\(drawable.presentedTime)")
            }
        }
        let dropPresentation = !isPreview && projectedView != nil && benchDropNextVRPresentation
        if dropPresentation { benchDropNextVRPresentation = false }
        if !isPreview, let frame = currentFrame,
           vrActive || tracksCaptureAfterVR || timelinePresentationTarget == frame.number {
            submittedPicture &+= 1
            let sequence = submittedPicture, epoch = pictureEpoch, view = projectedView, vrDraw = vrActive
            let finished: @Sendable (Double) -> Void = { [weak self] time in
                DispatchQueue.main.async { [weak self] in
                    self?.finishPicture(frame, view: view, epoch: epoch, sequence: sequence, vrDraw: vrDraw, presentedAt: time)
                }
            }
            drawable.addPresentedHandler { finished($0.presentedTime) }
            commandBuffer.addCompletedHandler { buffer in
                if buffer.status == .error { finished(0) }
            }
        }
        if logFocusDraw {
            focus?.recordDraw(cpuMilliseconds: StartupTrace.threadCPU() - cpuStart, waited: waited,
                              skippedFrames: skippedFrames, buffer: commandBuffer)
        }
        if !isPreview, PlaybackDiagnostics.enabled, let ticket = presentationTicket {
            let group = subjectFocusDiagnosticGroup, epoch = diagnosticEpoch
            let report = PlaybackDiagnostics.shared
            let encodedAt = PlaybackDiagnostics.now()
            report.record("render_encode_wall_ms", (encodedAt - diagnosticStart) * 1000, group: group)
            // CIImage is lazy: this is graph construction, NOT time executing effects on the GPU.
            report.record("effect_graph_build_ms", effectGraphMilliseconds, group: group)
            if let frame = currentFrame, let maskFrame = focus?.maskFrame {
                if maskFrame <= frame.number { report.record("mask_lag_frames", Double(frame.number - maskFrame), group: group) }
                else { report.record("mask_from_future", 1, group: group) }
            } else if focus?.style != nil { report.record("no_mask", 1, group: group) }
            if waited { report.record("mask_wait_expired", 1, group: group) }
            presentationLedger.submit(ticket)
            commandBuffer.addCompletedHandler { cb in
                if cb.status == .completed {
                    report.record("render_gpu_ms", (cb.gpuEndTime - cb.gpuStartTime) * 1000, group: group)
                } else { report.record("gpu_failure", 1, group: group) }
            }
            drawable.addPresentedHandler { [weak self] drawable in
                let presentedAt = drawable.presentedTime
                DispatchQueue.main.async { [weak self] in
                    guard let self, epoch == self.diagnosticEpoch, presentedAt > 0,
                          let latency = self.presentationLedger.present(ticket, at: presentedAt) else { return }
                    report.record("arrival_to_present_ms", latency, group: group)
                    report.record("arrival_to_render_ms", (diagnosticStart - ticket.arrivedAt) * 1000, group: group)
                    report.record("encoded_to_present_ms", (presentedAt - encodedAt) * 1000, group: group)
                    report.record("unique_presented", 1, group: group)
                    if ticket.playing && self.diagnosticPlaying && self.presentationLedger.isCurrentPlaybackPeriod(ticket) {
                        if let previous = self.lastPresentationAt, presentedAt >= previous {
                            report.record("presentation_interval_ms", (presentedAt - previous) * 1000, group: group)
                        }
                        self.lastPresentationAt = presentedAt
                    }
                }
            }
        }
        // Diagnostics only: sample five tiny GPU output patches, keeping no image or user media data.
        // Unlike presentation callbacks this detects whether the presented texture's pixels actually change.
        if PlaybackDiagnostics.enabled, ProcessInfo.processInfo.environment["FRAMESCRUB_DIAGNOSTIC_OUTPUT_PROBE"] == "1",
           let storage = device.makeBuffer(length: 5 * 2048, options: .storageModeShared),
           let blit = commandBuffer.makeBlitCommandEncoder() {
            let texture = drawable.texture
            let locations: [(Double, Double)] = [(0.5,0.5), (0.35,0.35), (0.65,0.35), (0.35,0.65), (0.65,0.65)]
            for (index, location) in locations.enumerated() {
                let x = min(max(0, Int(Double(texture.width) * location.0)), max(0, texture.width - 8))
                let y = min(max(0, Int(Double(texture.height) * location.1)), max(0, texture.height - 8))
                blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0,
                          sourceOrigin: MTLOrigin(x: x, y: y, z: 0), sourceSize: MTLSize(width: min(8, texture.width), height: min(8, texture.height), depth: 1),
                          to: storage, destinationOffset: index * 2048, destinationBytesPerRow: 256, destinationBytesPerImage: 2048)
            }
            blit.endEncoding()
            let group = subjectFocusDiagnosticGroup, epoch = diagnosticEpoch
            commandBuffer.addCompletedHandler { [weak self] cb in
                guard cb.status == .completed else {
                    NSLog("output probe GPU failure: %@", String(describing: cb.error))
                    return
                }
                let bytes = storage.contents().assumingMemoryBound(to: UInt8.self)
                var hash: UInt32 = 2166136261
                for patch in 0..<5 { for row in 0..<8 { for byte in 0..<64 {
                    hash = (hash ^ UInt32(bytes[patch * 2048 + row * 256 + byte])) &* 16777619
                } } }
                let result = hash
                DispatchQueue.main.async { [weak self] in
                    guard let self, epoch == self.diagnosticEpoch else { return }
                    PlaybackDiagnostics.shared.record("output_patch_hash", Double(result), group: group)
                    PlaybackDiagnostics.shared.record("output_patch_changed", result == self.lastOutputProbeHash ? 0 : 1, group: group)
                    self.lastOutputProbeHash = result
                }
            }
        }
        if let callback = onBenchPresented, !dropPresentation {
            onBenchPresented = nil
            drawable.addPresentedHandler { drawable in
                let time = drawable.presentedTime
                if time > 0 { DispatchQueue.main.async { callback(time) } }
            }
        }
#if DEBUG
        if let callback = onBenchFramePresented, let frame = currentFrame?.number, !isPreview, !dropPresentation {
            drawable.addPresentedHandler { drawable in
                if drawable.presentedTime > 0 { DispatchQueue.main.async { callback(frame) } }
            }
        }
#endif
        if let trace, let traceRender {
            commandBuffer.addCompletedHandler { buffer in
                trace.record(.gpu(render: traceRender, start: buffer.gpuStartTime, end: buffer.gpuEndTime,
                                  completed: buffer.status == .completed))
            }
            if !dropPresentation {
                drawable.addPresentedHandler { drawable in
                    trace.record(.present(render: traceRender, displayedAt: drawable.presentedTime))
                }
            }
        }
        if !dropPresentation {
            if !isPreview { trackScrubPresentation(frameNumber, drawable: drawable, buffer: commandBuffer) }
            commandBuffer.present(drawable)
        } else {
            failUnsubmittedScrubPresentation()
        }
        if let foreground {
            commandBuffer.addCompletedHandler { _ in foreground.endProjection() }
            submittedForeground = true
        }
        if let trace, let traceRender {
            commandBuffer.addScheduledHandler { _ in trace.record(.scheduled(render: traceRender)) }
            let activeScaler = (llImage == nil ? scaler : llScaler)!
            let metalFX: Bool? = projectedView != nil ? vrUsesScaler && zoomScaler.lastChoice == .metalFX
                : atFit ? activeScaler.lastChoice == .metalFX : nil
            trace.record(.submit(render: traceRender, metalFX: metalFX, requestsPresentation: !dropPresentation))
        }
        commandBuffer.commit()
        submittedSinceDisplayTick = true
        // Sample the existing command buffer. Keep at most one and collect it on the existing display tick.
        if filmSeekRenderSample == nil, isPreview || renderStarted - lastFilmSeekSample >= 0.25 {
            filmSeekRenderSample = (commandBuffer, CACurrentMediaTime() - renderStarted)
            lastFilmSeekSample = renderStarted
        }
        guard !isPreview else { return }
        StartupTrace.markOnce("first picture on screen")
        if let onNextPicture {
            self.onNextPicture = nil
            onNextPicture()
        }
        skipCounter.frameDrawn()
    }

    private func projectForDisplay(_ source: CIImage, view: VRViewSnapshot, hdr: Bool,
                                   colored: (CIImage) -> CIImage, commandBuffer: MTLCommandBuffer) -> CIImage? {
        let size = view.pixelSize
        let input = VRProjectionRenderer.displayProjectionSize(sourceSize: source.extent.size, view: view, mode: scaleMode)
        vrUsesScaler = false
        guard let projection = VRProjectionRenderer.project(source, view: view, size: input) else { return nil }
        let picture = colored(projection)
        guard input != size else { return picture }
        vrUsesScaler = true
        let mode: ScaleMode = size.height / input.height > 4 ? .lanczos : scaleMode
        return zoomScaler.scaled(picture, to: size, mode: mode, sharpen: sharpen, hdr: hdr, commandBuffer: commandBuffer)
    }

    /// The zoomed picture: only the part in view is cut from the frame (with a margin of two pixels, so the filters
    /// see real neighbours at the cut), coloured and scaled to where it lands on screen. In motion it is drawn the cheap
    /// way (one bilinear transform, exact to the sub-pixel); at rest it is refined with the scaler, whose MetalFX cache
    /// then holds while the video plays at that zoom.
    private func placeZoomed(_ full: CIImage, using scaler: DisplayScaler, refine: Bool, hdr: Bool, frameNumber: Int,
                             colored colorCorrected: (CIImage) -> CIImage, commandBuffer: MTLCommandBuffer) -> CIImage {
        let empty = CIImage.empty()
        let t = zoomPan.transform
        let source = geometry.cropped(full)
        let picture = t.imageSize, size = metalLayer.drawableSize
        guard picture.width > 0, picture.height > 0, source.extent.width > 0, source.extent.height > 0 else { return empty }
        // Picture units (square pixels, y down) to source pixels (y up).
        let kx = source.extent.width / picture.width, ky = source.extent.height / picture.height
        let visible = t.visibleRect.intersection(CGRect(origin: .zero, size: picture))
        guard !visible.isNull, visible.width > 0, visible.height > 0 else { return empty }
        let wanted = CGRect(x: visible.minX * kx, y: (picture.height - visible.maxY) * ky,
                            width: visible.width * kx, height: visible.height * ky)
        let cut = wanted.insetBy(dx: -2, dy: -2).integral.intersection(source.extent)
        guard !cut.isNull, cut.width >= 1, cut.height >= 1 else { return empty }
        let s = t.drawnScale, sx = s / kx, sy = s / ky
        let topLeft = t.viewPoint(forImage: CGPoint(x: cut.minX / kx, y: picture.height - cut.maxY / ky))
        let x = topLeft.x, y = size.height - topLeft.y - cut.height * sy
        let piece = source.cropped(to: cut).transformed(by: CGAffineTransform(translationX: -cut.minX, y: -cut.minY))
        let colored = colorCorrected(piece)
        guard refine else { return colored.transformed(by: CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: x, ty: y)) }
        let out = CGSize(width: max(1, (cut.width * sx).rounded()), height: max(1, (cut.height * sy).rounded()))
        // MetalFX only up to 4×: past it the scaler may not be made, which would turn MetalFX off for the zoom.
        let mode = sx > 4 && (scaleMode == .auto || scaleMode == .metalfx) ? ScaleMode.lanczos : scaleMode
        let scaled = scaler.scaled(colored, to: out, mode: mode, sharpen: lowLatency.didUpscale ? 0 : sharpen, hdr: hdr, artifactSettings: artifactSettings, artifactPipelines: artifactPipelines, grainSeed: UInt32(truncatingIfNeeded: frameNumber),
                                   commandBuffer: commandBuffer)
        return scaled.transformed(by: CGAffineTransform(translationX: x.rounded(), y: y.rounded()))
    }

    // MARK: Input

    /// Edit > Undo / Redo (⌘Z / ⇧⌘Z) for the cut marks. Answered here, by the first responder: NSWindow, later in the
    /// chain, takes `undo:` for its own (empty) undo manager. A text field being typed in comes first with its own.
    var onUndo: (() -> Void)?
    var onRedo: (() -> Void)?
    var canUndo: () -> Bool = { false }
    var canRedo: () -> Bool = { false }
    @objc func undo(_ sender: Any?) { onUndo?() }
    @objc func redo(_ sender: Any?) { onRedo?() }

    override func keyDown(with event: NSEvent) { onKeyDown?(event) }
    override func keyUp(with event: NSEvent) { onKeyUp?(event) }
    override func scrollWheel(with event: NSEvent) {
        if event.momentumPhase.isEmpty, event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 {
            threeFingerTap.cancel()
        }
        if event.hasPreciseScrollingDeltas {
            // AppKit reports the fingers' direction with natural scrolling and flips it otherwise.
            let sign = event.isDirectionInvertedFromDevice ? 1.0 : -1.0
            switch heldTrackpadSwipe.scroll(x: sign * event.scrollingDeltaX, y: sign * event.scrollingDeltaY,
                                            begins: event.phase.contains(.began) || event.phase.isEmpty,
                                            momentum: !event.momentumPhase.isEmpty, primaryDown: NSEvent.pressedMouseButtons & 1 != 0) {
            case .pass: break
            case .consume: return
            case .step(let direction):
                onHeldTrackpadStep?(direction)
                return
            }
        }
        // A pointer drag owns its right press through release; a wheel cannot replace it midway.
        if NSEvent.pressedMouseButtons & 0b10 != 0, zoomPan.rmbDragging || vrRightPress?.started == true { return }
        // Only real scrolling cancels the right click: not zero-delta phase events or momentum.
        if NSEvent.pressedMouseButtons & 0b10 != 0, event.momentumPhase.isEmpty,
           event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 {
            rightUsedAsModifier = true
            vrRightPress = nil
            zoomPan.rightUp()   // the held right button scrubs now: it zooms no more
        }
        onScroll?(event)
    }
    override func magnify(with event: NSEvent) {
        threeFingerTap.cancel()
        if !heldTrackpadSwipe.isPressed { onMagnify?(event) }
    }

    override func touchesBegan(with event: NSEvent) { updateTrackpadTouches(event) }
    override func touchesMoved(with event: NSEvent) { updateTrackpadTouches(event) }
    override func touchesEnded(with event: NSEvent) { updateTrackpadTouches(event) }
    override func touchesCancelled(with event: NSEvent) {
        cancelTrackpadTouches()
        videoClick.drag()
    }

    override func viewDidHide() {
        super.viewDidHide()
        cancelTrackpadGestures()
    }

    func cancelTrackpadGestures() {
        cancelTrackpadTouches()
        if vrDrag?.started == true { NSCursor.arrow.set() }
        vrDrag = nil
        vrRightPress = nil
        videoClick = VideoClick()
    }

    private func cancelTrackpadTouches() {
        if heldTrackpadSwipe.isPressed { cancelTrackpadPan() }
        heldTrackpadSwipe = HeldTrackpadSwipe()
        threeFingerTap = ThreeFingerDoubleTap()
    }

    override func pressureChange(with event: NSEvent) {
        guard videoClick.pressure(stage: event.stage),
              zoomAllowed(), heldTrackpadSwipe.touchCount < 2, !heldTrackpadSwipe.ownsPress else { return }
        threeFingerTap.cancel()
        _ = heldTrackpadSwipe.endPress()
        cancelTrackpadPan()
        onForceClick?()
    }

    private func updateTrackpadTouches(_ event: NSEvent) {
        let touches = event.touches(matching: .touching, in: self)
        let center: CGPoint? = touches.count == 3 ? touches.reduce(CGPoint.zero) { sum, touch in
            CGPoint(x: sum.x + touch.normalizedPosition.x / 3, y: sum.y + touch.normalizedPosition.y / 3)
        } : nil
        let alreadyOwned = heldTrackpadSwipe.ownsPress
        let direction = heldTrackpadSwipe.touches(count: touches.count, center: center,
                                                  primaryDown: NSEvent.pressedMouseButtons & 1 != 0)
        if heldTrackpadSwipe.ownsPress, !alreadyOwned {
            cancelTrackpadPan()
            videoClick.drag()
        }
        if let direction { onHeldTrackpadStep?(direction) }
        guard zoomAllowed() else { return }
        let positions = Dictionary(uniqueKeysWithValues: touches.map {
            (TouchIdentity(value: $0.identity), $0.normalizedPosition)
        })
        if threeFingerTap.update(positions, at: event.timestamp, interval: NSEvent.doubleClickInterval) {
            onThreeFingerDoubleTap?()
        }
    }

    private func cancelTrackpadPan() {
        defer { trackpadPanStart = nil }
        if let drag = vrDrag {
            vrDrag = nil
            if drag.started {
                NSCursor.arrow.set()
                onVRRestoreLook?(drag.viewpoint)
            }
            return
        }
        guard panPress else { return }
        panPress = false
        if zoomPan.isDragging { NSCursor.arrow.set() }
        zoomPan.cancelLeftDrag(restoring: trackpadPanStart)
    }

    /// A pinch bound to the continuous zoom (`PINCH_IN/OUT zoom`), about the fingers.
    func zoomMagnify(_ event: NSEvent) {
        if vrActive { onVRZoom?(log2(max(0.01, 1 + Double(event.magnification)))) }
        else { zoomPan.magnify(event, at: drawablePoint(event)) }
    }

    /// Smart Zoom swaps the standard and magnified VR apertures, or toggles Fit for ordinary video.
    override func smartMagnify(with event: NSEvent) {
        threeFingerTap.cancel()
        guard zoomAllowed(), !heldTrackpadSwipe.isPressed else { return }
        if vrActive, let viewpoint = currentVRViewpoint?() {
            let standard = VRViewpoint().verticalFOV
            let aperture = tan(viewpoint.verticalFOV * .pi / 360)
            let standardAperture = tan(standard * .pi / 360)
            onVRZoom?(abs(viewpoint.verticalFOV - standard) < 1e-6 ? 1 : log2(aperture / standardAperture))
        } else if !vrActive {
            zoomPan.smartZoom(at: drawablePoint(event))
        }
    }

    /// `zoom N` (a key, or ⌘+scroll, which zooms about the pointer).
    func zoom(by log2Step: Double, atPointer: Bool) {
        if vrActive { onVRZoom?(log2Step) }
        else { zoomPan.zoom(by: log2Step, at: atPointer ? pointerDrawablePoint : nil) }
    }

    func zoomToFit() {
        if vrActive { onVRReset?() }
        else { zoomPan.zoomToFit() }
    }

    /// Event location in the zoom's space: drawable pixels, origin top-left, y down.
    private func drawablePoint(_ event: NSEvent) -> CGPoint {
        drawablePoint(viewPoint: convert(event.locationInWindow, from: nil))
    }

    private func drawablePoint(viewPoint: CGPoint) -> CGPoint {
        let p = convertToBacking(viewPoint)
        return CGPoint(x: p.x, y: metalLayer.drawableSize.height - p.y)
    }

    /// The pointer, when it is over the view.
    private var pointerDrawablePoint: CGPoint? {
        guard let window else { return nil }
        let p = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        return bounds.contains(p) ? drawablePoint(viewPoint: p) : nil
    }

    /// A right drag up or down zooms about the press point (`ZoomPan`); a click stays `MBTN_RIGHT`.
    override func rightMouseDown(with event: NSEvent) {
        onScrollGestureReset?()
        rightUsedAsModifier = false
        guard zoomAllowed() else { return }
        let point = drawablePoint(event)
        if vrActive { vrRightPress = (point, point, false) }
        else { zoomPan.rightDown(at: point) }
    }

    override func rightMouseDragged(with event: NSEvent) {
        if vrActive {
            guard var drag = vrRightPress, !rightUsedAsModifier || drag.started else { return }
            let point = drawablePoint(event)
            let backing = window?.backingScaleFactor ?? 1
            let dy = (point.y - drag.press.y) / backing
            if !drag.started {
                guard abs(dy) >= RMBZoom.clickSlopPoints, abs(dy) >= abs(point.x - drag.press.x) / backing else { return }
                drag.started = true
            }
            let motion = (point.y - drag.last.y) / backing / RMBZoom.pointsPerDoubling(speed: ZoomPan.rmbZoomSpeed)
            drag.last = point
            vrRightPress = drag
            rightUsedAsModifier = true
            onVRZoom?(-motion)
            return
        }
        guard !rightUsedAsModifier || zoomPan.rmbDragging else { return }
        if zoomPan.rightDragged(to: drawablePoint(event), backing: window?.backingScaleFactor ?? 2) {
            rightUsedAsModifier = true
        }
    }

    /// MBTN_RIGHT fires on release, and not when the button was used as a modifier (scroll, another button, a zoom).
    override func rightMouseUp(with event: NSEvent) {
        vrRightPress = nil
        zoomPan.rightUp()
        if !rightUsedAsModifier { onMouseButton?("MBTN_RIGHT") }
    }
    override func mouseMoved(with event: NSEvent) {
        onMouseMoved?()
    }

    /// A button the Logitech mouse reported went down while the right one is held: like an AppKit button then, the
    /// right release is no `MBTN_RIGHT`.
    func noteRightUsedAsModifier() {
        rightUsedAsModifier = true
        vrRightPress = nil
        zoomPan.rightUp()
    }
    override func mouseEntered(with event: NSEvent) { onEnterExit?() }
    override func mouseExited(with event: NSEvent) { onEnterExit?() }

    override func otherMouseDown(with event: NSEvent) {
        guard let button = MouseButton(appKitButtonNumber: event.buttonNumber) else { return super.otherMouseDown(with: event) }
        let rightHeld = NSEvent.pressedMouseButtons & 0b10 != 0
        if rightHeld { rightUsedAsModifier = true }
        onOtherButton?(button, Modifiers(event.modifierFlags), rightHeld, event.timestamp)
    }

    override func otherMouseUp(with event: NSEvent) {
        guard let button = MouseButton(appKitButtonNumber: event.buttonNumber) else { return super.otherMouseUp(with: event) }
        onOtherButtonUp?(button, event.timestamp)
    }

    override func mouseDown(with event: NSEvent) {
        threeFingerTap.cancel()
        videoClick.begin(count: event.clickCount)
        onScrollGestureReset?()
        let trackpadPress = zoomAllowed() && !event.modifierFlags.contains(.control)
            && NSEvent.pressedMouseButtons == 1 && heldTrackpadSwipe.beginPress()
        if heldTrackpadSwipe.ownsPress {
            videoClick.drag()
            return
        }
        if vrActive, zoomAllowed(), !event.modifierFlags.contains(.control), let viewpoint = currentVRViewpoint?() {
            let point = drawablePoint(event)
            let mode: VRDragMode = event.modifierFlags.contains(.option) ? .tilt : (event.modifierFlags.contains(.shift) ? .height : .look)
            vrDrag = (point, point, viewpoint, mode, false)
            return
        }
        // A zoomed picture larger than the view is grabbed: the drag pans it instead of moving the window.
        panPress = zoomAllowed() && zoomPan.canPan
        if panPress { zoomPan.leftDown(at: drawablePoint(event), time: event.timestamp) }
        trackpadPanStart = panPress && trackpadPress ? zoomPan.transform : nil
        if !trackpadPress, event.clickCount == 1 { onLeftClick?() }
    }

    /// Dragging anywhere on the picture moves the window (like other players), except in full screen; on a zoomed
    /// picture it pans (`ZoomPan`). `performDrag` instead of `isMovableByWindowBackground`, which would swallow the
    /// double click.
    override func mouseDragged(with event: NSEvent) {
        if heldTrackpadSwipe.isPressed, heldTrackpadSwipe.ownsPress || heldTrackpadSwipe.touchCount > 1 {
            videoClick.drag()
            return
        }
        if var drag = vrDrag {
            let point = drawablePoint(event)
            let slop = RMBZoom.clickSlopPoints * (window?.backingScaleFactor ?? 1)
            guard drag.started || hypot(point.x - drag.press.x, point.y - drag.press.y) >= slop else { return }
            if !drag.started { NSCursor.closedHand.set() }
            videoClick.drag()
            drag.started = true
            let delta = CGPoint(x: point.x - drag.last.x, y: point.y - drag.last.y)
            drag.last = point
            vrDrag = drag
            let height = viewportPixels.height
            guard height > 0 else { return }
            switch drag.mode {
            case .look: onVRLook?(delta, height)
            case .tilt: onVRTilt?(delta.x * 90 / height)
            case .height: onVRHeightChange?(-delta.y / height)
            }
            return
        }
        videoClick.drag()
        if panPress {
            if zoomPan.isDragging { NSCursor.closedHand.set() }
            zoomPan.leftDragged(to: drawablePoint(event), time: event.timestamp)
            return
        }
        guard let window, !window.styleMask.contains(.fullScreen) else { return }
        window.performDrag(with: event)
        // AppKit's window drag may consume the mouse-up.
        _ = heldTrackpadSwipe.endPress()
    }

    override func mouseUp(with event: NSEvent) {
        let trackpadPress = heldTrackpadSwipe.isPressed
        _ = heldTrackpadSwipe.endPress()
        trackpadPanStart = nil
        let hadVRPress = vrDrag != nil
        if vrDrag?.started == true { NSCursor.arrow.set() }
        vrDrag = nil
        if panPress {
            panPress = false
            if zoomPan.isDragging { NSCursor.arrow.set() }
            zoomPan.leftUp(time: event.timestamp)
        }
        switch videoClick.end() {
        case 1 where trackpadPress || hadVRPress: onLeftClick?()
        case 2: onMouseButton?("MBTN_LEFT_DBL")
        default: break
        }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        fileURL(from: sender) != nil ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let url = fileURL(from: sender) else { return false }
        onOpenFile?(url)
        return true
    }

    private func fileURL(from info: NSDraggingInfo) -> URL? {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                            options: [.urlReadingFileURLsOnly: true])?.first as? URL
    }
}

extension VideoView: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)): canUndo()
        case #selector(redo(_:)): canRedo()
        default: true
        }
    }
}

/// Only drawable acquisition runs here. AppKit continues to own the layer configuration and video state.
private final class VideoDrawableSource: @unchecked Sendable {
    // The acquired drawable transfers to the main thread before any access to its texture or presentation.
    struct Result: @unchecked Sendable {
        let drawable: CAMetalDrawable?
        let duration: Double
        let traceWait: Int?
    }

    private let layer: CAMetalLayer
    private let queue = DispatchQueue(label: "framescrub.video-drawable", qos: .userInteractive)

    init(layer: CAMetalLayer) { self.layer = layer }

    func acquire(completion: @escaping @MainActor @Sendable (Result) -> Void) {
        queue.async { [self] in
            autoreleasepool {
                let start = CACurrentMediaTime()
                let drawable = layer.nextDrawable()
                let end = CACurrentMediaTime()
                let traceWait = PlaybackFrameTrace.shared?.record(
                    .drawableWait(startedAt: start, acquired: drawable != nil, onMainThread: Thread.isMainThread), at: end)
                let result = Result(drawable: drawable, duration: end - start, traceWait: traceWait)
                DispatchQueue.main.async { completion(result) }
            }
        }
    }
}
