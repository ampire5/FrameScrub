#if !FRAMESCRUB_NO_SUBJECT_FOCUS
import CoreImage
import FrameScrubCore
import Metal
import QuartzCore

/// Per-window masks and the render effect. All mutable presentation state is on the main actor.
@MainActor final class SubjectFocusPresentation: SubjectFocusRendering {
    private weak var video: (any SubjectFocusVideo)?
    private(set) var style: SubjectFocusStyle?
    private var drawnStyle: SubjectFocusStyle?
    private var previousStyle: SubjectFocusStyle?
    private var fadeStart: CFTimeInterval?
    private var fadingIn = true
    // A worker still draining a cancelled Core ML/Vision call can serve a replacement plugin.
    // Both sides are weak, so only a live renderer or in-flight work keeps a worker around.
    private static let workers = NSMapTable<AnyObject, SubjectMasker>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .weakMemory
    )
    private var masker: SubjectMasker?
    private var settingsObserver: NSObjectProtocol?
    private var mask: SubjectMask?
    private var currentStillMaskFrame: Int?
    private var frameShownAt: CFTimeInterval = 0
    private var stillTimer: Timer?
    private static let fadeDuration = 0.25
    /// Balanced Vision took ~10 ms for a 1080p frame on M4 Max. Give the current mask up to 20 ms.
    private static let maskWait = 0.02
    private static let stillDelay = 0.25
    private static let logEnabled = ProcessInfo.processInfo.environment["FRAMESCRUB_FOCUS_LOG"] != nil
    private var stats = (masks: 0, visionMs: 0.0, own: 0, latencyMs: 0.0, frames: 0, waited: 0, cpuMs: 0.0, gpuMs: 0.0, gpuFrames: 0)
    private var change = (sum: 0.0, n: 0, since: 0.0)

    init(video: any SubjectFocusVideo) { self.video = video }

    var affectsPicture: Bool { style != nil || drawnStyle != nil }
    var maskFrame: Int? { mask?.frame }
    var logsDraws: Bool { Self.logEnabled }
#if DEBUG
    var benchWorkerID: ObjectIdentifier? { masker.map(ObjectIdentifier.init) }
#endif
    var diagnosticLabel: String {
        let model = mask.map { "\($0.matte ? "rvm" : "vision")\(Int($0.image.extent.width))" } ?? "no-mask"
        return "\(drawnStyle?.rawValue ?? "off").clean-\(SubjectFocusSettings.shared.cleanEdge).\(model)"
    }

    func stop() {
        stopObservingSettings()
        clearPicture(releaseResources: true)
        masker = nil
        style = nil
        drawnStyle = nil
        previousStyle = nil
        fadeStart = nil
    }

    func clearPicture(releaseResources: Bool) {
        resetMasker(releaseResources: releaseResources)
        mask = nil
    }

    func receivePicture() {
        guard style != nil, let video, !video.vrActive, let picture = video.subjectFocusFrame else { return }
        requestMask(for: picture, video: video, accurate: false)
    }

    func setStyle(_ style: SubjectFocusStyle?) {
        guard style != self.style else { return }
        let wasOn = self.style != nil
        self.style = style
        let now = CACurrentMediaTime()
        if let style {
            previousStyle = wasOn ? drawnStyle : nil
            if !wasOn, drawnStyle != nil {
                // Resume the blend at its current amount when reactivated during a fade out.
                fadeStart = now - (1 - amount(at: now)) * Self.fadeDuration
            } else {
                fadeStart = mask == nil ? nil : now
            }
            drawnStyle = style
            fadingIn = true
            if !wasOn {
                observeSettings()
                receivePicture()
            }
        } else {
            stopObservingSettings()
            resetMasker(releaseResources: true)
            previousStyle = nil
            fadingIn = false
            fadeStart = now - (1 - amount(at: now)) * Self.fadeDuration
        }
        video?.redrawSubjectFocus(immediately: false)
    }

    private func observeSettings() {
        settingsObserver = NotificationCenter.default.addObserver(forName: SubjectFocusSettings.changed, object: nil,
                                                                  queue: .main) { [weak self] note in
            let masks = note.userInfo?["masks"] as? Bool ?? false
            MainActor.assumeIsolated {
                guard let self, self.style != nil else { return }
                self.video?.redrawSubjectFocus(immediately: false)
                if masks {
                    self.resetMasker()
                    self.receivePicture()
                }
            }
        }
    }

    private func stopObservingSettings() {
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
        settingsObserver = nil
    }

    private func resetMasker(releaseResources: Bool = false) {
        stillTimer?.invalidate()
        stillTimer = nil
        currentStillMaskFrame = nil
        masker?.reset(releaseResources: releaseResources)
    }

    private func worker(for video: any SubjectFocusVideo) -> SubjectMasker {
        if let masker { return masker }
        let worker = Self.workers.object(forKey: video) ?? SubjectMasker()
        Self.workers.setObject(worker, forKey: video)
        worker.onMask = { [weak self] mask, ms in self?.maskArrived(mask, visionMs: ms) }
        masker = worker
        return worker
    }

    private func requestMask(for picture: SubjectFocusFrame, video: any SubjectFocusVideo, accurate: Bool) {
        if !accurate { frameShownAt = CACurrentMediaTime() }
        let settings = SubjectFocusSettings.shared
        worker(for: video).submit(.init(pixelBuffer: picture.frame.pixelBuffer, image: picture.rotatedImage,
                                       frame: picture.frame.number, accurate: accurate, vision: settings.visionQuality,
                                       steadiness: settings.steadiness, scrub: !picture.playing, rvm: settings.matting,
                                       mainPeople: settings.mainPeople))
        guard !accurate, settings.stillAccurate else { return }
        let deadline = Date(timeIntervalSinceNow: Self.stillDelay)
        if let stillTimer {
            stillTimer.fireDate = deadline
            return
        }
        let timer = Timer(fire: deadline, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.stillTimer = nil
                guard self.style != nil, let video = self.video, !video.vrActive,
                      let picture = video.subjectFocusFrame else { return }
                self.requestMask(for: picture, video: video, accurate: true)
            }
        }
        stillTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func maskArrived(_ mask: SubjectMask, visionMs: Double) {
        guard style != nil, let video, !video.vrActive else { return }
        let frame = video.subjectFocusFrame?.frame.number
        if mask.accurate, mask.frame != frame { return }
        if currentStillMaskFrame == mask.frame, !mask.accurate { return }
        currentStillMaskFrame = mask.accurate ? mask.frame : nil
        if self.mask == nil, fadeStart == nil, fadingIn { fadeStart = CACurrentMediaTime() }
        self.mask = mask
        if PlaybackDiagnostics.enabled {
            let group = video.subjectFocusDiagnosticGroup
            PlaybackDiagnostics.shared.record("mask_work_ms", visionMs, group: group)
            if let ms = mask.queueMilliseconds { PlaybackDiagnostics.shared.record("mask_queue_ms", ms, group: group) }
        }
        // Draw the picture waiting for this mask now, before the next display tick can replace it.
        video.redrawSubjectFocus(immediately: mask.frame == frame)
        guard Self.logEnabled else { return }
        stats.masks += 1
        stats.visionMs += visionMs
        if let sample = mask.change { change.sum += sample; change.n += 1 }
        if mask.frame == frame, !mask.accurate {
            stats.own += 1
            stats.latencyMs += (CACurrentMediaTime() - frameShownAt) * 1000
        }
        if mask.accurate { NSLog("subject focus: accurate mask for frame \(mask.frame), %.1f ms", visionMs) }
    }

    func hasOlderMask(than frame: Int?) -> Bool {
        guard style != nil, let frame, let mask else { return false }
        return mask.frame < frame
    }

    func isWaitingForMask(for frame: Int?, at now: CFTimeInterval) -> Bool {
        hasOlderMask(than: frame) && now - frameShownAt < Self.maskWait
    }

    func advanceFade(at now: CFTimeInterval) -> Bool {
        guard let fadeStart else { return false }
        if now - fadeStart < Self.fadeDuration { return true }
        self.fadeStart = nil
        if fadingIn {
            previousStyle = nil
        } else {
            drawnStyle = nil
            mask = nil
        }
        return false
    }

    private func amount(at now: CFTimeInterval) -> Double {
        guard drawnStyle != nil else { return 0 }
        guard let fadeStart else { return mask == nil ? 0 : 1 }
        let t = min(1, max(0, (now - fadeStart) / Self.fadeDuration))
        let eased = t * t * (3 - 2 * t)
        return fadingIn ? eased : 1 - eased
    }

    func apply(to image: CIImage, at now: CFTimeInterval) -> CIImage {
        guard let drawnStyle, let mask else { return image }
        let amount = amount(at: now)
        guard amount > 0 else { return image }
        let from = fadeStart == nil ? nil : previousStyle
        let settings = SubjectFocusSettings.shared
        let out = SubjectFocusEffect.apply(to: image, mask: mask.image, matte: mask.matte, look: settings.look(drawnStyle),
                                           amount: from == nil ? amount : 1, cleanEdge: settings.cleanEdge,
                                           overlay: settings.showMask)
        guard let from else { return out }
        let before = SubjectFocusEffect.apply(to: image, mask: mask.image, matte: mask.matte, look: settings.look(from),
                                              amount: 1, cleanEdge: settings.cleanEdge, overlay: settings.showMask)
        return before.applyingFilter("CIDissolveTransition", parameters: [kCIInputTargetImageKey: out, kCIInputTimeKey: amount])
            .cropped(to: image.extent)
    }

    func recordDraw(cpuMilliseconds: Double, waited: Bool, skippedFrames: Int, buffer: any MTLCommandBuffer) {
        stats.frames += 1
        if waited { stats.waited += 1 }
        stats.cpuMs += cpuMilliseconds
        buffer.addCompletedHandler { [weak self] buffer in
            let ms = (buffer.gpuEndTime - buffer.gpuStartTime) * 1000
            DispatchQueue.main.async { self?.stats.gpuMs += ms; self?.stats.gpuFrames += 1 }
        }
        let s = stats
        guard s.frames >= 120 else { return }
        let now = CACurrentMediaTime(), span = change.since > 0 ? now - change.since : 0
        NSLog("subject focus bench: %.1f fps drawn, mask change %.3f/255 per frame", span > 0 ? Double(s.frames) / span : 0,
              change.sum / Double(max(1, change.n)))
        change = (0, 0, now)
        NSLog("subject focus: %d frames drawn (%d with an older mask), masks %d (Vision %.1f ms avg; %d for the shown frame, %.1f ms after it came), draw CPU %.2f ms, GPU %.2f ms per frame; %d frames replaced before drawing so far",
              s.frames, s.waited, s.masks, s.visionMs / Double(max(1, s.masks)), s.own, s.latencyMs / Double(max(1, s.own)),
              s.cpuMs / Double(s.frames), s.gpuMs / Double(max(1, s.gpuFrames)), skippedFrames)
        stats = (0, 0, 0, 0, 0, 0, 0, 0, 0)
    }
}
#endif
