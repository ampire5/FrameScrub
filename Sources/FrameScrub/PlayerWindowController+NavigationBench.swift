import AppKit
import CoreImage
import FrameScrubCore
import FrameScrubSettings
import HomeChrome
import HomeScreenKit
import InfoPanelKit
import SettingsKit
import StashKitUI
import MouseContract

extension PlayerWindowController {
    static func runNavigationRibbonBench() -> Never {
        setbuf(stdout, nil)
        guard let flag = CommandLine.arguments.firstIndex(of: "--fixture"),
              CommandLine.arguments.indices.contains(flag + 1) else { exit(EXIT_FAILURE) }
        let url = URL(fileURLWithPath: CommandLine.arguments[flag + 1])
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        app.finishLaunching()
        var config = Config()
        config.autoplay = false
        config.volume = 0
        config.preview = false
        config.ontop = true
        config.networkMode = CommandLine.arguments.contains("--network") ? .yes : .no
        let state = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let preferences = PreferencesStore(config: config, url: state.appendingPathExtension("conf"))
        let controller = PlayerWindowController(config: config, inputMap: InputMap(),
            preferences: preferences,
            folderColors: FolderColors(url: nil), folderSorts: FolderSorts(url: nil),
            unreadable: UnreadableFiles(), resumeStore: ResumeStore(url: state))
        preferences.addObserver { [weak controller] in controller?.applyConfig($0) }
        controller.showWindow(nil)
        controller.window?.level = .floating
        controller.window?.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        controller.window?.center()
        controller.window?.makeKeyAndOrderFront(nil)
        controller.window?.orderFrontRegardless()
        app.activate()
        Task { @MainActor in
            controller.openBenchFile(url)
            @MainActor func wait(_ seconds: TimeInterval, for condition: @MainActor () -> Bool) async -> Bool {
                let end = ProcessInfo.processInfo.systemUptime + seconds
                repeat {
                    if condition() { return true }
                    try? await Task.sleep(for: .milliseconds(5))
                } while ProcessInfo.processInfo.systemUptime < end
                return condition()
            }
            let decoded = await wait(8, for: { controller.core.index?.isExact == true && controller.lastFrame != nil })
            if CommandLine.arguments.contains("--verify-osd") {
                precondition(decoded)
                let window = controller.window!
                for width: CGFloat in [960, 640] {
                    window.setContentSize(NSSize(width: width, height: 400))
                    window.layoutIfNeeded()
                    let size = window.frame.size
                    let longName = String(repeating: "Long video name ", count: 12) + ".mp4"
                    for (action, prefix) in [("vibrance", "Vibrance"), ("auto", "Auto colour"),
                                             ("filename", longName), ("aspect", "Aspect")] {
                        if action == "filename" { controller.showMessage(longName) }
                        else { _ = controller.controlSurfaceReply(action) }
                        window.layoutIfNeeded()
                        guard let overlay = window.contentView?.subviews.compactMap({ $0 as? OverlayView })
                            .first(where: { $0.visibleText?.hasPrefix(prefix) == true }),
                            let label = overlay.subviews.compactMap({ $0 as? NSTextField }).first else {
                            print("Missing OSD for \(action)")
                            exit(EXIT_FAILURE)
                        }
                        let required = label.cell!.cellSize(forBounds: NSRect(x: 0, y: 0, width: label.bounds.width,
                                                                              height: 10000))
                        print(action, label.frame.size, required, window.frame.size)
                        guard !label.isHiddenOrHasHiddenAncestor,
                              label.frame.width >= label.intrinsicContentSize.width,
                              label.frame.height >= required.height,
                              overlay.frame.maxX <= controller.visibleArea.frame.maxX - 16,
                              window.frame.size == size else { exit(EXIT_FAILURE) }
                    }
                }
                exit(EXIT_SUCCESS)
            }
            // Opening a video can move and relevel its window. Raise the settled window for the AppKit checks.
            controller.window?.center()
            controller.window?.makeKeyAndOrderFront(nil)
            controller.window?.orderFrontRegardless()
            app.activate(ignoringOtherApps: true)
            if CommandLine.arguments.contains("--verify-voiceover-visibility") {
                precondition(decoded, "The fixture must be decoded before checking the timeline")
                let bar = controller.seekBar
                controller.core.pause()
                controller.applyVoiceOver(true)
                controller.scheduleSeekBarHide(after: 0)
                precondition(!controller.benchSeekBarHidePending && bar.playbackVisible && !bar.isHidden)
                let visible = await wait(1, for: { bar.alphaValue == 1 && bar.transport.alphaValue == 1 })
                precondition(visible)
                controller.applyVoiceOver(false)
                controller.scheduleSeekBarHide(after: 1)
                precondition(controller.benchSeekBarHidePending)
                controller.showHome()
                controller.applyVoiceOver(true)
                precondition(controller.showsHome && bar.isHidden)
                controller.hideHome()
                precondition(!controller.showsHome && !bar.isHidden && bar.playbackVisible)
                controller.showFailure(OpenFailure(reason: "Fixture error", detail: ""), url: url, facts: nil)
                controller.applyVoiceOver(false)
                controller.applyVoiceOver(true)
                precondition(!controller.benchFailureHidden && bar.isHidden)
                print("timeline VoiceOver: paused playback, automatic hiding, Home, return and failure passed")
                exit(EXIT_SUCCESS)
            }
            guard decoded, await wait(3, for: { controller.window?.occlusionState.contains(.visible) == true }) else {
                print("navigation-ribbon: fixture not ready (index=\(controller.core.index?.isExact == true), decoded=\(controller.lastFrame != nil), visible=\(controller.window?.occlusionState.contains(.visible) == true))")
                exit(EXIT_FAILURE)
            }
            if CommandLine.arguments.contains("--verify-built-in-tools"), let window = controller.window {
                await controller.verifyBuiltInTools(in: window, config: config)
                print("built-in tools: lazy activation, independent options, read-only marks and teardown passed")
                exit(EXIT_SUCCESS)
            }
            if CommandLine.arguments.contains("--verify-window-playback-controls"), let window = controller.window {
                let bar = controller.seekBar
                let defaults = UserDefaults.standard
                let saved = defaults.object(forKey: "timeline-controls-always")
                controller.applyVoiceOver(false)
                controller.setAlwaysShowPlaybackControls(false)
                controller.focusVideo()
                controller.core.pause()
                precondition(bar.keepsControlsWhenPaused && bar.playbackVisible)
                controller.core.play()
                precondition(!bar.keepsControlsWhenPaused)
                bar.setPlaybackControlsVisible(false)
                let tab = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, characters: "\t", charactersIgnoringModifiers: "\t",
                    isARepeat: false, keyCode: 48)!
                precondition(controller.handleWindowKey(tab) && bar.playbackVisible && bar.hasKeyboardFocus)
                controller.focusVideo()
                precondition(window.firstResponder === controller.videoView)
                controller.core.pause()
                window.level = .normal
                window.collectionBehavior = [.fullScreenPrimary]
                window.toggleFullScreen(nil)
                let entered = await wait(5, for: { controller.isFullScreen && !bar.keepsControlsWhenPaused })
                precondition(entered && controller.core.isPaused, "Pausing must not hold playback controls in fullscreen")
                bar.setPlaybackControlsVisible(false)
                precondition(!bar.playbackVisible)
                controller.setAlwaysShowPlaybackControls(true)
                precondition(bar.playbackVisible, "Always Show applies in fullscreen")
                controller.setAlwaysShowPlaybackControls(false)
                window.toggleFullScreen(nil)
                let returned = await wait(5, for: { !controller.isFullScreen && bar.keepsControlsWhenPaused })
                precondition(returned && bar.playbackVisible, "Returning to a paused window must restore the controls")
                window.setContentSize(NSSize(width: 512, height: 136))
                bar.setFilmRevealed(true, force: true)
                controller.runInput(.exportRange, from: .menu)
                window.layoutIfNeeded()
                controller.placeTopOverlays()
                window.layoutIfNeeded()
                let pictures = NSRect(x: bar.frame.minX, y: bar.frame.minY, width: bar.frame.width, height: bar.visibleFilmHeight)
                precondition(bar.transport.isHidden && controller.exportPromptFrame?.intersects(pictures) == false,
                             "The compact export prompt must leave the filmstrip and its seek rail usable")
                controller.dismissExportPrompt()
                precondition(!bar.transport.isHidden, "Dismissing the export prompt must restore transport controls")
                controller.runInput(.exportRange, from: .menu)
                precondition(controller.exportPromptFrame != nil)
                controller.dismissExportPrompt()
                precondition(controller.exportPromptFrame == nil && !bar.transport.isHidden)
                defaults.set(saved, forKey: "timeline-controls-always")
                print("window playback controls: pause, play, Tab, fullscreen, override, return and compact export passed")
                exit(EXIT_SUCCESS)
            }
            controller.core.play()
            controller.seekBar.setFilmRevealed(false, force: true)
            controller.configurePreview(force: true)
            let started = ProcessInfo.processInfo.systemUptime
            controller.runInput(.seek(9, .exact), from: .menu)
            guard let target = controller.navigationRibbon.journey?.target, controller.navigationRibbon.isPresenting else {
                print("navigation-ribbon: compact strip did not open")
                exit(EXIT_FAILURE)
            }
            @MainActor func nearbyCount() -> Int {
                let projection = controller.seekBar.navigationProjection(near: target)
                let center = projection.pictures.count / 2
                return projection.pictures[(center - 1)...(center + 2)].compactMap { $0 }.count
            }
            let initial = nearbyCount()
            let arrived = await wait(0.85, for: { nearbyCount() >= 2 })
            let elapsed = (ProcessInfo.processInfo.systemUptime - started) * 1000
            print(String(format: "navigation-ribbon: %d → %d destination pictures in %.1f ms, %d side decodes",
                         initial, nearbyCount(), elapsed, controller.benchFilmstripDecodes))
            if CommandLine.arguments.contains("--verify-mini-keys") {
                controller.core.pause()
                let defaults = UserDefaults.standard
                let savedMini = defaults.object(forKey: miniPinKey)
                let savedFull = defaults.object(forKey: "timeline-film-pinned")
                defer {
                    defaults.set(savedMini, forKey: miniPinKey)
                    defaults.set(savedFull, forKey: "timeline-film-pinned")
                }
                controller.dismissMiniFilmstrip()
                controller.seekBar.foldForMiniFilmstrip()
                AppDelegate.withFilmstripBenchMenu(for: controller) { menu in
                    @MainActor func press(_ flags: NSEvent.ModifierFlags) -> Bool {
                        let text = flags.contains(.shift) ? "L" : "l"
                        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                            windowNumber: controller.window?.windowNumber ?? 0, context: nil,
                            characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: 37)!
                        return menu.performKeyEquivalent(with: event)
                    }
                    precondition(press([.option, .command]) && !controller.benchNavigationFilmstripPreference &&
                                 !controller.navigationRibbon.isPresenting && !controller.miniFilmstripSaved,
                                 "Option-Command-L should disable automatic mini strip reveals and dismiss the current one")
                    precondition(controller.benchOSD == "Mini Filmstrip auto-show off")
                    controller.runInput(.seek(-1, .exact), from: .menu)
                    precondition(!controller.navigationRibbon.isPresenting, "Navigation should respect disabled auto-show")
                    precondition(press([.command]) && controller.filmstripShown && !controller.benchNavigationFilmstripPreference,
                                 "Command-L should open the full strip independently of auto-show")
                    controller.window?.layoutIfNeeded()
                    let visible = controller.visibleArea
                    let frame = visible.frame
                    let bottom = visible.owningView!.convert(NSPoint(x: frame.midX, y: frame.minY), to: nil)
                    let localBottom = controller.seekBar.convert(bottom, from: nil)
                    precondition(localBottom.y == -8 && controller.seekBar.isInRevealZone(bottom),
                                 "The real window's bottom inset must be inside the timeline reveal zone")
                    print("window timeline edge: bottom local y=\(localBottom.y), reveal zone=true")
                    precondition(press([.option, .command]) && controller.benchNavigationFilmstripPreference &&
                                 controller.filmstripShown && !controller.navigationRibbon.isPresenting,
                                 "Turning auto-show on should leave the full strip open")
                    precondition(controller.benchOSD == "Mini Filmstrip auto-show on")
                    precondition(press([.command]) && !controller.filmstripShown &&
                                 controller.benchNavigationFilmstripPreference && !controller.navigationRibbon.isPresenting,
                                 "Command-L should fold the full strip without changing auto-show or revealing the mini strip")
                    controller.runInput(.seek(1, .exact), from: .menu)
                    precondition(controller.navigationRibbon.isPresenting,
                                 "The next navigation should reveal the mini strip after auto-show was enabled")
                    precondition(press([.command]) && controller.filmstripShown && !controller.navigationRibbon.isPresenting,
                                 "Command-L should give the full strip precedence over an active mini strip")
                    precondition(press([.command]) && !controller.filmstripShown && !controller.navigationRibbon.isPresenting,
                                 "Folding the full strip should not bring back the previous automatic reveal")
                    precondition(press([.shift, .option, .command]) && controller.miniFilmstripSaved &&
                                 UserDefaults.standard.bool(forKey: miniPinKey),
                                 "Shift-Option-Command-L should remember the mini strip")
                    controller.openBenchFile(url)
                }
                let restored = await wait(8, for: {
                    controller.lastFrame != nil && controller.navigationRibbon.isPresenting && controller.miniFilmstripSaved
                })
                precondition(restored, "The pin should restore the mini strip after opening another video")
                var config = controller.globalConfig
                config.navigationFilmstripWidth = 75
                controller.applyConfig(config)
                controller.window?.contentView?.layoutSubtreeIfNeeded()
                let width = controller.navigationRibbon.frame.width
                let available = controller.visibleArea.frame.width - 24
                precondition(abs(width - available * 0.75) < 1, "The chosen percentage should size the real mini strip")
                try? await Task.sleep(for: .milliseconds(200))
                AppDelegate.withFilmstripBenchMenu(for: controller) { menu in
                    let full = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command],
                        timestamp: 0, windowNumber: controller.window?.windowNumber ?? 0, context: nil,
                        characters: "l", charactersIgnoringModifiers: "l", isARepeat: false, keyCode: 37)!
                    precondition(menu.performKeyEquivalent(with: full) && controller.filmstripShown &&
                                 controller.miniFilmstripSaved && !controller.navigationRibbon.isPresenting,
                                 "Command-L should temporarily hide a pinned mini strip without forgetting its pin")
                    precondition(controller.seekBar.alphaValue == 1 && !controller.seekBar.subviews.contains {
                        $0.layer?.animation(forKey: "film-reveal") != nil
                    }, "Replacing a visible mini strip must keep the new playhead fully visible")
                    if Chrome.Motion.duration(0.18) > 0 {
                        precondition(controller.seekBar.subviews.contains {
                            $0.layer?.mask?.animation(forKey: "filmstrip-handoff-width") != nil
                        }, "Full film pictures must expand from the mini strip's width")
                    }
                    let previousTarget = controller.navigationRibbon.journey?.target
                    controller.core.goTo(.frame(96))
                    let currentTime = controller.core.currentSeconds
                    precondition(previousTarget != currentTime, "Move while the full filmstrip is open")
                    controller.window?.displayIfNeeded()
                    precondition(menu.performKeyEquivalent(with: full) && !controller.filmstripShown &&
                                 controller.miniFilmstripSaved && controller.navigationRibbon.isPresenting &&
                                 controller.navigationRibbon.journey?.target == currentTime,
                                 "Folding the full strip should restore the pinned mini strip at the current position")
                    precondition(controller.navigationRibbon.alphaValue == 1 &&
                                 controller.navigationRibbon.layer?.animation(forKey: "strip-reveal-opacity") == nil,
                                 "Restoring the mini strip must keep its playhead and caption visible")
                    if Chrome.Motion.duration(0.18) > 0 {
                        precondition(controller.navigationRibbon.subviews.contains {
                            $0.layer?.animation(forKey: "filmstrip-handoff-opacity") != nil
                        }, "Mini pictures must fade in independently of the playhead")
                        precondition(controller.seekBar.subviews.contains {
                            !$0.isHidden && $0.layer?.mask?.animation(forKey: "filmstrip-handoff-width") != nil &&
                                $0.layer?.animation(forKey: "film-fold-opacity") != nil
                        }, "Folding must keep the old pictures visible while their width contracts")
                    }
                    let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.shift, .command],
                        timestamp: 0, windowNumber: controller.window?.windowNumber ?? 0, context: nil,
                        characters: "L", charactersIgnoringModifiers: "L", isARepeat: false, keyCode: 37)!
                    precondition(menu.performKeyEquivalent(with: event) && controller.filmstripPinned &&
                                 !controller.miniFilmstripSaved && !UserDefaults.standard.bool(forKey: miniPinKey),
                                 "Shift-Command-L should switch from a mini pin to the full strip pin")
                    precondition(controller.navigationRibbon.alphaValue == 0 && !controller.seekBar.subviews.contains {
                        $0.layer?.animation(forKey: "film-reveal") != nil
                    }, "Switching the pin must transfer the playhead without fading both strips")
                }
                print("mini-shortcuts: auto-show, full strip independence, persisted pin and percentage width passed")
                if CommandLine.arguments.contains("--demo-filmstrip-handoff"), let window = controller.window {
                    var config = controller.globalConfig
                    config.navigationFilmstripWidth = Config().navigationFilmstripWidth
                    controller.applyConfig(config)
                    window.setContentSize(NSSize(width: 1180, height: 664))
                    window.center()
                    controller.pinMiniFilmstrip()
                    controller.core.goTo(.frame(255))
                    print("filmstrip-handoff-window: \(window.windowNumber)")
                    try? await Task.sleep(for: .seconds(2))
                    controller.toggleFilmstrip()
                    try? await Task.sleep(for: .milliseconds(750))
                    controller.core.goTo(.frame(380))
                    try? await Task.sleep(for: .milliseconds(750))
                    controller.toggleFilmstrip()
                    try? await Task.sleep(for: .seconds(2))
                }
            }
            exit(arrived ? EXIT_SUCCESS : EXIT_FAILURE)
        }
        app.run()
        exit(EXIT_FAILURE)
    }
}
