import AppKit
import FrameScrubCore

/// Per-window command and panel lifecycle. VideoView owns presentation and masks.
@MainActor final class SubjectFocusController {
    private let video: VideoView
    private let showMessage: (String) -> Void
    private weak var slots: SlotsController?
    private weak var panel: SubjectFocusPanelView?

    init(video: VideoView, showMessage: @escaping (String) -> Void) {
        self.video = video
        self.showMessage = showMessage
    }

    /// The slots host creates and retains the native tab only on first use.
    func register(in slots: SlotsController) {
        self.slots = slots
        slots.makeSubjectFocusPanel = { [weak self] in
            let panel = SubjectFocusPanelView()
            panel.currentStyle = { [weak self] in self?.video.subjectFocus }
            panel.setStyle = { [weak self] in self?.setStyle($0) }
            panel.lastStyle = { SubjectFocusSettings.shared.lastStyle }
            self?.panel = panel
            return panel
        }
    }

    func togglePanel() { slots?.toggleSubjectFocusPanel() }

    func toggle() {
        setStyle(video.subjectFocus == nil ? SubjectFocusSettings.shared.lastStyle : nil)
    }

    func cycle() {
        let settings = SubjectFocusSettings.shared
        setStyle(settings.select(settings.next(after: video.subjectFocus ?? settings.lastStyle)))
    }

    /// The style on screen; nil: off.
    var currentStyle: SubjectFocusStyle? { video.vrActive ? nil : video.subjectFocus }

    /// On in `style`, or off (nil), with its OSD line.
    func setStyle(_ style: SubjectFocusStyle?) {
        guard !video.vrActive else { showMessage("Subject Focus is available in Ordinary View"); return }
        if let style { SubjectFocusSettings.shared.lastStyle = style }
        video.setSubjectFocus(style)
        panel?.refresh()
        let settings = SubjectFocusSettings.shared
        showMessage(style.map { "Subject Focus: \(settings.title(of: settings.choice(for: $0)))" } ?? "Subject Focus: off")
    }

    /// View › Subject Focus › Subject: All People / Main People, for every window.
    func setMainPeople(_ on: Bool) {
        SubjectFocusSettings.shared.mainPeople = on
        showMessage(on ? "Subject Focus: main people" : "Subject Focus: all people")
    }

    /// View › Subject Focus › Mask: RVM (the user's models) or Vision, for every window.
    func setMatting(_ rvm: Bool) {
        SubjectFocusSettings.shared.matting = rvm
        showMessage(rvm ? "Subject Focus mask: RVM" : "Subject Focus mask: Vision")
    }

    // MARK: Opt-in diagnostics

    // Resolve the launch flag once, including the ordinary case where it is absent.
    private static var launchStyle = ProcessInfo.processInfo.environment["FRAMESCRUB_FOCUS"]

    func startDiagnosticsIfRequested(core: PlayerCore) {
        guard let name = Self.launchStyle else { return }
        Self.launchStyle = nil
        if let style = SubjectFocusStyle(rawValue: name) { setStyle(style) }
        startScrubBench(core: core)
        switch ProcessInfo.processInfo.environment["FRAMESCRUB_FOCUS_PANEL"] {
        case "1": togglePanel()
        case "bench":
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.benchPanel() }
        default: break
        }
    }

    /// Bench (`FRAMESCRUB_FOCUS_PANEL=bench`): the main thread's CPU time (`CLOCK_THREAD_CPUTIME_ID`) for ⌥H showing
    /// the panel's tab (the first time builds it), a slider step and ⌥H hiding it, 5 rounds, logged.
    private func benchPanel(round: Int = 1) {
        guard round <= 5 else { return }
        let start = StartupTrace.threadCPU()
        togglePanel()
        let shown = StartupTrace.threadCPU() - start
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self, let panel else { return }
            var slides: [Double] = []
            for k in 0..<10 {
                let step = StartupTrace.threadCPU()
                panel.benchSlide(to: -1 + Double(k) * 0.2)
                slides.append(StartupTrace.threadCPU() - step)
            }
            let t = StartupTrace.threadCPU()
            togglePanel()
            NSLog("subject focus panel bench: round %d, show %.2f ms, slider step %.2f ms (max %.2f), hide %.2f ms", round,
                  shown, slides.reduce(0, +) / Double(slides.count), slides.max()!, StartupTrace.threadCPU() - t)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.benchPanel(round: round + 1) }
        }
    }

    /// Bench: `FRAMESCRUB_FOCUS_SCRUB=<frames a step>,<steps a second>` pauses and scrubs like the wheel, 40 steps
    /// forward and 20 back, round, for a minute (Subject Focus's scrub masks, `FRAMESCRUB_FOCUS_LOG=1`).
    private var scrubBenchStep = 0
    private func startScrubBench(core: PlayerCore) {
        let parts = (ProcessInfo.processInfo.environment["FRAMESCRUB_FOCUS_SCRUB"] ?? "").split(separator: ",").compactMap { Int($0) }
        guard parts.count == 2, parts[1] > 0 else { return }
        let step = parts[0], interval = 1 / Double(parts[1])
        let requestedDuration = ProcessInfo.processInfo.environment["FRAMESCRUB_FOCUS_SCRUB_SECONDS"].flatMap(Double.init)
        let duration = requestedDuration.flatMap { $0.isFinite && (1...60).contains($0) ? $0 : nil } ?? 60
        scrubBenchStep = 0
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self, weak core] in
            guard let self, let core else { return }
            if !core.isPaused { core.pause() }
            Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self, weak core] timer in
                let keepGoing = MainActor.assumeIsolated {
                    guard let self, let core, self.scrubBenchStep < Int(duration / interval) else { return false }
                    core.scrub(by: self.scrubBenchStep % 60 < 40 ? step : -step, ticks: false)
                    self.scrubBenchStep += 1
                    return true
                }
                if !keepGoing { timer.invalidate() }
            }
        }
    }
}
