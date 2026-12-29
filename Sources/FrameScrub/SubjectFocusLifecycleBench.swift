#if DEBUG
import FrameScrubCore

/// Exercises normal commands and configuration on the actual player window. Checks the admission
/// of real inference work without depending on the installed models or the time that inference takes.
@MainActor enum SubjectFocusLifecycleBench {
    static func verify(_ player: PlayerWindowController) {
        let config = player.globalConfig
        defer { player.applyConfig(config) }
        guard !player.benchSubjectFocusLoaded, player.videoView.benchSubjectFocusWorker == nil,
              !player.slots.benchSubjectFocusTab else {
            WindowLifecycleBench.fail("Subject Focus initialized before its first command")
        }
        var focusConfig = config
        focusConfig.subjectFocusEnabled = true
        player.applyConfig(focusConfig)
        player.runCommand(.toggleSubjectFocusPanel)
        if SubjectFocusRegistration.make == nil {
            player.runCommand(.toggleSubjectFocus)
            guard !player.canUseSubjectFocus, !player.benchSubjectFocusLoaded,
                  !player.slots.benchSubjectFocusTab, player.videoView.benchSubjectFocusWorker == nil else {
                WindowLifecycleBench.fail("omitted Subject Focus appeared in the window")
            }
            print("subject-focus: compiled out")
            return
        }
        guard player.benchSubjectFocusLoaded, player.slots.benchSubjectFocusTab,
              player.videoView.benchSubjectFocusWorker == nil else {
            WindowLifecycleBench.fail("opening the Focus panel did not stay ML-free")
        }
        player.runCommand(.toggleSubjectFocus)
        guard player.currentSubjectFocusStyle != nil, let worker = player.videoView.benchSubjectFocusWorker else {
            WindowLifecycleBench.fail("Focus command did not request a mask for the current video frame")
        }
        focusConfig.subjectFocusEnabled = false
        player.applyConfig(focusConfig)
        player.runCommand(.toggleSubjectFocusPanel)
        player.runCommand(.toggleSubjectFocus)
        guard !player.benchSubjectFocusLoaded, !player.slots.benchSubjectFocusTab,
              player.currentSubjectFocusStyle == nil, player.videoView.benchSubjectFocusWorker == nil else {
            WindowLifecycleBench.fail("disabled Subject Focus retained a tab or renderer")
        }
        focusConfig.subjectFocusEnabled = true
        player.applyConfig(focusConfig)
        guard !player.benchSubjectFocusLoaded, !player.slots.benchSubjectFocusTab,
              player.videoView.benchSubjectFocusWorker == nil else {
            WindowLifecycleBench.fail("re-enabling Subject Focus started it eagerly")
        }
        player.runCommand(.toggleSubjectFocus)
        guard player.currentSubjectFocusStyle != nil, player.videoView.benchSubjectFocusWorker == worker else {
            WindowLifecycleBench.fail("replacement plugin failed to reuse the draining mask worker")
        }
        focusConfig.subjectFocusEnabled = false
        player.applyConfig(focusConfig)
        print("subject-focus: lazy startup, ML-free panel, first mask, disable and re-enable passed")
    }
}
#endif
