import AppKit
import FrameScrubCore

/// Viewing state belongs to a source, independently of the playhead and decoded pictures.
@MainActor final class VRPlaybackSession {
    private struct Probe: Sendable {
        let cache: ReadCache
        let trackID: Int
        let videoStartSeconds: Double
        let demuxedSource: VRSource?
        let cancellation: OpenCancellation
    }

    private struct MotionRequest: Sendable {
        let motion: VRCameraMotion
        let seconds: Double
        let cancellation: OpenCancellation?
    }

    private let probe = LatestVideoWork<Probe, VRContainerMetadata?>(priority: .utility) { request in
        guard !request.cancellation.isCancelled else { return nil }
        return VRContainerMetadata.read(cache: request.cache, videoTrackID: request.trackID,
                                        videoStartSeconds: request.videoStartSeconds, demuxedSource: request.demuxedSource,
                                        cancelled: { request.cancellation.isCancelled })
    }
    private let motionWork = LatestVideoWork<MotionRequest, VRCameraMotion.Orientation> { request in
        request.motion.resolveOrientation(at: request.seconds, cancelled: { request.cancellation?.isCancelled == true })
    }
    private var cancellation: OpenCancellation?
    private var pendingProbe: Probe?
    private var firstPictureShown = false
    private var pendingSave: DispatchWorkItem?
    private var saved: VRResumeState?
    private var dirty = false
    private var authored: VRSource?
    private var filenameFallback: VRSource?
    private var motion: VRCameraMotion?
    private var pendingMotionSeconds: Double?
    /// A redraw of the current frame must not depend on the lifetime of a shared worker cache window.
    private var displayMotion: (seconds: Double, orientation: VRCameraMotion.Orientation)?

    private var filenameFormat: VRFormat?
    private(set) var state = VRResumeState()
    private(set) var isOpen = false
    var hasStabilization: Bool { source?.format.projection == .mesh && motion?.hasKnownOrientation == true }
    var source: VRSource? {
        switch state.mode {
        case .automatic: authored ?? filenameFallback
        case .ordinary: nil
        case .manual(let format): VRSource(format: format)
        }
    }
    var onChange: ((_ previewIdentityChanged: Bool) -> Void)?
    var onSave: ((VRResumeState) -> Void)?
    var onMotion: (() -> Void)?

    init() {
        probe.onResult = { [weak self] _, result in
            guard let self else { return }
            let previous = source
            if let result {
                // A selected-track V2 declaration is authoritative, including an unsupported projection.
                authored = result.source
                motion = result.motion
            } else if authored == nil, let filenameFormat {
                filenameFallback = VRSource(format: filenameFormat)
            }
            guard state.mode == .automatic else { return }
            let needsUpdate = source != previous || motion != nil || state.formatForViewpoint?.projection != source?.format.projection
            reconcileViewpoint()
            if needsUpdate { onChange?(true) }
        }
        motionWork.onResult = { [weak self] request, result in
            guard let self else { return }
            pendingMotionSeconds = nil
            guard result != .pending else { return } // a later frame request may retry transient I/O
            displayMotion = (request.seconds, result)
            if state.stabilized, result.rotation != nil { onMotion?() }
        }
    }

    func open(url: URL, authored: VRSource?, trackID: Int?, cache: ReadCache?, videoStartSeconds: Double,
              resume: VRResumeState?, restoreViewpoint: Bool) {
        self.authored = authored
        isOpen = true
        saved = resume
        state = resume ?? VRResumeState()
        if !restoreViewpoint { state.viewpoint = VRViewpoint() }
        filenameFormat = VRFormat.filenameHint(url.lastPathComponent)
        if let cache, let trackID, trackID > 0 {
            let cancellation = OpenCancellation()
            self.cancellation = cancellation
            pendingProbe = Probe(cache: cache, trackID: trackID, videoStartSeconds: videoStartSeconds,
                                 demuxedSource: authored, cancellation: cancellation)
        } else if self.authored == nil, let filenameFormat {
            filenameFallback = VRSource(format: filenameFormat)
        }
        // Keep a restored angle intact until the final projection is known.
        if pendingProbe == nil || state.formatForViewpoint?.projection == source?.format.projection {
            reconcileViewpoint()
        }
    }

    func pictureShown() {
        firstPictureShown = true
        submitProbeIfNeeded()
    }

    private func submitProbeIfNeeded() {
        guard firstPictureShown, state.mode == .automatic, let pendingProbe else { return }
        self.pendingProbe = nil
        probe.submit(pendingProbe)
    }

    func close() {
        save()
        cancellation?.cancel()
        cancellation = nil
        pendingProbe = nil
        firstPictureShown = false
        probe.invalidate()
        clearDisplayMotion()
        motion = nil
        filenameFormat = nil
        filenameFallback = nil
        authored = nil
        saved = nil
        isOpen = false
        state = VRResumeState()
    }

    func choose(_ mode: VRResumeState.Mode) {
        guard isOpen, state.mode != mode else { return }
        state.mode = mode
        clearDisplayMotion()
        reconcileViewpoint()
        changed(previews: true)
        submitProbeIfNeeded()
    }

    func chooseEye(_ eye: VREye) {
        guard let format = source?.format, format.stereoLayout != .mono, state.eye != eye else { return }
        state.eye = eye
        changed(previews: true)
    }

    func chooseProjection(_ projection: VRProjection) {
        let previous = source?.format ?? state.formatForViewpoint ?? filenameFormat
        choose(.manual(.init(projection: projection, stereoLayout: previous?.stereoLayout ?? .mono,
                             reversedEyes: previous?.reversedEyes ?? false)))
    }

    func toggleStabilization() {
        guard hasStabilization else { return }
        state.stabilized.toggle()
        clearDisplayMotion()
        changed(previews: true)
    }

    func look(delta: CGPoint, height: CGFloat) {
        guard height > 0 else { return }
        var view = state.viewpoint
        let degreesPerPixel = view.verticalFOV / height
        // Follow screen axes after the viewer tilts the horizon.
        let angle = view.roll * .pi / 180
        let x = delta.x * cos(angle) + delta.y * sin(angle)
        let y = delta.y * cos(angle) - delta.x * sin(angle)
        view.yaw -= x * degreesPerPixel
        view.pitch += y * degreesPerPixel
        setViewpoint(view)
    }

    func zoom(by log2Step: Double) {
        var view = state.viewpoint
        let scale = exp2(log2Step)
        guard scale > 0, scale.isFinite else { return }
        // Scale the perspective aperture, so reversing a zoom exactly restores its field of view.
        view.verticalFOV = atan(tan(view.verticalFOV * .pi / 360) / scale) * 360 / .pi
        setViewpoint(view)
    }

    func tilt(by degrees: Double) {
        var view = state.viewpoint
        view.roll += degrees
        setViewpoint(view)
    }

    func changeHeight(by amount: Double) {
        var view = state.viewpoint
        view.viewerHeight += amount
        setViewpoint(view)
    }

    func resetHeight() {
        var view = state.viewpoint
        view.viewerHeight = 0
        setViewpoint(view)
    }

    func level() {
        var view = state.viewpoint
        view.roll = 0
        setViewpoint(view)
    }

    func reset() { setViewpoint(VRViewpoint()) }

    func restore(_ viewpoint: VRViewpoint) { setViewpoint(viewpoint) }

    func snapshot(size: CGSize, seconds: Double, forward: Bool = false) -> VRViewSnapshot? {
        guard let source, size.width >= 1, size.height >= 1 else { return nil }
        var orientation: SIMD4<Float>?
        if source.format.projection == .mesh, state.stabilized {
            if let displayMotion, displayMotion.seconds == seconds { orientation = displayMotion.orientation.rotation }
            else { orientation = motion?.cachedOrientation(at: seconds) }
        }
        return VRViewSnapshot(source: source, viewpoint: forward ? VRViewpoint() : state.viewpoint,
                              eye: state.eye, pixelSize: size, cameraOrientation: orientation)
    }

    func requestMotion(at seconds: Double) {
        guard source?.format.projection == .mesh, let motion, seconds.isFinite,
              state.stabilized || !motion.hasKnownOrientation,
              pendingMotionSeconds != seconds else { return }
        if pendingMotionSeconds != nil {
            motionWork.invalidate()
            pendingMotionSeconds = nil
        }
        guard displayMotion?.seconds != seconds else { return }
        let cached = motion.cachedOrientationState(at: seconds)
        if cached != .pending {
            displayMotion = (seconds, cached)
            return
        }
        pendingMotionSeconds = seconds
        motionWork.submit(MotionRequest(motion: motion, seconds: seconds, cancellation: cancellation))
    }

    func orientationReader() -> (@Sendable (Double) -> SIMD4<Float>?)? {
        guard let read = orientationStateReader(cachedOnly: false) else { return nil }
        return { read($0).rotation }
    }

    func orientationStateReader(cachedOnly: Bool) -> (@Sendable (Double) -> VRCameraMotion.Orientation)? {
        guard source?.format.projection == .mesh, state.stabilized, let motion else { return nil }
        let cancellation = cancellation
        return { seconds in
            guard cancellation?.isCancelled != true else { return .pending }
            if cachedOnly { return motion.cachedOrientationState(at: seconds) }
            return motion.resolveOrientation(at: seconds, cancelled: { cancellation?.isCancelled == true })
        }
    }

    private func clearDisplayMotion() {
        motionWork.invalidate()
        pendingMotionSeconds = nil
        displayMotion = nil
    }

    private func reconcileViewpoint() {
        guard let source else { return }
        let format = source.format
        if state.formatForViewpoint?.projection != format.projection { state.viewpoint = VRViewpoint() }
        state.viewpoint = state.viewpoint.constrained(to: source)
        state.formatForViewpoint = format
    }

    private func setViewpoint(_ viewpoint: VRViewpoint) {
        guard let source else { return }
        let value = viewpoint.constrained(to: source)
        guard value != state.viewpoint else { return }
        state.viewpoint = value
        state.formatForViewpoint = source.format
        changed(previews: false)
    }

    private func changed(previews: Bool) {
        onChange?(previews)
        dirty = true
        pendingSave?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.save() }
        pendingSave = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: item)
    }

    func save() {
        pendingSave?.cancel()
        pendingSave = nil
        guard dirty else { return }
        dirty = false
        guard state != saved else { return }
        onSave?(state)
        saved = state
    }
}
