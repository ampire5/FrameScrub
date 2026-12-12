import AppKit
import CoreImage
import FrameScrubCore
import FrameScrubSettings
import HomeChrome
import HomeScreenKit
import InfoPanelKit
import LogiHIDPP
import SettingsKit
import StashKitUI
import MouseContract

extension PlayerWindowController {
    static func runVRPlaybackBench() -> Never {
        setbuf(stdout, nil)
        guard let flag = CommandLine.arguments.firstIndex(of: "--fixture"),
              CommandLine.arguments.indices.contains(flag + 1) else { exit(EXIT_FAILURE) }
        let path = CommandLine.arguments[flag + 1]
        let url = URL(string: path).flatMap { $0.scheme == "http" || $0.scheme == "https" ? $0 : nil }
            ?? URL(fileURLWithPath: path)
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        app.finishLaunching()
        var config = Config()
        config.autoplay = false
        config.volume = 0
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let competitionMode = CommandLine.arguments.firstIndex(of: "--vr-competition").flatMap {
            CommandLine.arguments.dropFirst($0 + 1).first
        }
        let exportDirectory = temporary.appendingPathExtension("frames")
        let checkCaptures = CommandLine.arguments.contains("--check-vr-capture")
        let checkRecovery = CommandLine.arguments.contains("--check-vr-presentation-recovery")
        let checkControls = CommandLine.arguments.contains("--check-vr-controls")
        let expectedProjection = CommandLine.arguments.firstIndex(of: "--expect-vr-projection").flatMap {
            CommandLine.arguments.dropFirst($0 + 1).first
        }
        if checkCaptures {
            config.frameDirectory = exportDirectory.path
            config.frameFormat = .png
        }
        if let competitionMode {
            guard ["foreground", "preview", "export", "both"].contains(competitionMode) else {
                fputs("Expected foreground, preview, export or both for --vr-competition\n", stderr)
                exit(EXIT_FAILURE)
            }
            config.frameDirectory = exportDirectory.path
            config.frameFormat = .png
            config.exportScale = .width(3840)
            config.navigationFilmstrip = false
        }
        let controller = PlayerWindowController(config: config, inputMap: InputMap(),
            preferences: PreferencesStore(config: config, url: temporary.appendingPathExtension("conf")),
            folderColors: FolderColors(url: nil), folderSorts: FolderSorts(url: nil), unreadable: UnreadableFiles(),
            resumeStore: ResumeStore(url: temporary))
        controller.showWindow(nil)
        guard let window = controller.window else { exit(EXIT_FAILURE) }
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        app.activate(ignoringOtherApps: true)

        Task { @MainActor in
            @MainActor func wait(for condition: @MainActor () -> Bool) async -> Bool {
                let deadline = ProcessInfo.processInfo.systemUptime + 8
                repeat {
                    if condition() { return true }
                    try? await Task.sleep(for: .milliseconds(5))
                } while ProcessInfo.processInfo.systemUptime < deadline
                return false
            }
            func require(_ condition: Bool, _ message: String) {
                guard condition else { fputs("VR playback bench: \(message)\n", stderr); exit(EXIT_FAILURE) }
            }
            let view = controller.videoView
            let began = ProcessInfo.processInfo.systemUptime
            view.benchDropNextVRPresentation = checkRecovery
            controller.open(url)
            let decoded = await wait { controller.core.index?.isExact == true && controller.lastFrame != nil }
            require(decoded, "VR fixture did not decode")
            if checkControls {
                // Exercise post-first-picture recognition and the AppKit controls even on a locked display.
                controller.vrViewing.pictureShown()
                let recognized = await wait {
                    guard let projection = controller.vrViewing.source?.format.projection else { return false }
                    return view.vrActive && (expectedProjection == nil || projection.rawValue == expectedProjection)
                }
                require(recognized, "automatic recognition chose the wrong projection")
                let transport = controller.seekBar.transport
                let point = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
                @MainActor func mouse(_ type: NSEvent.EventType, x: CGFloat, y: CGFloat? = nil, modifiers: NSEvent.ModifierFlags = .option) -> NSEvent {
                    NSEvent.mouseEvent(with: type, location: .init(x: x, y: y ?? point.y), modifierFlags: modifiers,
                                      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                      context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                }
                @MainActor func press(_ key: String, code: UInt16) {
                    let event = NSEvent.keyEvent(with: .keyDown, location: point, modifierFlags: [.command, .control],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                        characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)!
                    view.keyDown(with: event)
                }
                let looking = VRViewpoint(yaw: 30, pitch: -15, verticalFOV: 42)
                controller.vrViewing.restore(looking)
                view.mouseDown(with: mouse(.leftMouseDown, x: point.x))
                view.mouseDragged(with: mouse(.leftMouseDragged, x: point.x + 35))
                view.mouseUp(with: mouse(.leftMouseUp, x: point.x + 35))
                let tilted = controller.vrViewing.state.viewpoint
                require(tilted.roll > 0 && tilted.yaw == looking.yaw && tilted.pitch == looking.pitch,
                        "Option drag did not tilt the horizon independently")
                var menuTimes: [Double] = []
                for _ in 0..<5 {
                    let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                    guard let menu = transport.makeVRMenu?() as? VRMenu else { exit(EXIT_FAILURE) }
                    menu.menuNeedsUpdate(menu)
                    menuTimes.append(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1_000_000)
                    require(menu.items.contains { $0.attributedTitle?.string.contains("⌃⌘6") == true },
                            "the transport's VR menu did not show the level shortcut")
                }
                press("6", code: 22)
                require(controller.vrViewing.state.viewpoint == looking, "level changed more than horizon tilt")
                view.mouseDown(with: mouse(.leftMouseDown, x: point.x, modifiers: .shift))
                view.mouseDragged(with: mouse(.leftMouseDragged, x: point.x, y: point.y + 35, modifiers: .shift))
                view.mouseUp(with: mouse(.leftMouseUp, x: point.x, y: point.y + 35, modifiers: .shift))
                var raised = controller.vrViewing.state.viewpoint
                require(raised.viewerHeight > 0, "Shift drag up did not raise the viewer")
                let draggedHeight = raised.viewerHeight
                raised.viewerHeight = 0
                require(raised == looking, "Shift drag changed the orientation or zoom")
                press("8", code: 28)
                require(abs(controller.vrViewing.state.viewpoint.viewerHeight - draggedHeight + VRViewpoint.heightStep) < 1e-9,
                        "Lower viewer shortcut did not move by one step")
                press("7", code: 26)
                require(abs(controller.vrViewing.state.viewpoint.viewerHeight - draggedHeight) < 1e-9,
                        "Raise viewer shortcut did not move by one step")
                guard let heightMenu = transport.makeVRMenu?() as? VRMenu else { exit(EXIT_FAILURE) }
                heightMenu.menuNeedsUpdate(heightMenu)
                guard let resetHeight = heightMenu.items.first(where: { $0.title.hasPrefix("Viewer Height (") })?
                        .submenu?.item(withTitle: "Reset Height"), resetHeight.isEnabled,
                      let resetAction = resetHeight.action else {
                    require(false, "transport did not expose the height reset")
                    return
                }
                require(NSApp.sendAction(resetAction, to: resetHeight.target, from: resetHeight), "height reset menu action failed")
                require(controller.vrViewing.state.viewpoint == looking, "height reset changed the orientation or zoom")
                let initialProjection = controller.vrViewing.source?.format.projection
                _ = transport.fittingWidth(490)
                let controls = transport.keyboardButtons
                require(controls.contains { $0.title == "180°" } && controls.contains { $0.title == "360°" },
                        "wide transport did not expose both VR projections")
                controls.first { $0.accessibilityLabel() == "Reset VR view" }?.performClick(nil)
                require(controller.vrViewing.state.viewpoint == VRViewpoint(), "transport reset did not recenter the view")
                if controller.vrViewing.source?.format.stereoLayout != .mono {
                    let eye = controller.vrViewing.state.eye
                    controls.first { $0.accessibilityLabel()?.hasPrefix("Switch VR eye") == true }?.performClick(nil)
                    require(controller.vrViewing.state.eye != eye, "transport did not switch to the other eye")
                }
                let alternate: VRProjection = initialProjection == .equirectangular180 ? .equirectangular360 : .equirectangular180
                controls.first { $0.title == (alternate == .equirectangular180 ? "180°" : "360°") }?.performClick(nil)
                require(controller.vrViewing.source?.format.projection == alternate, "transport did not switch projection")
                press("0", code: 29)
                require(controller.vrViewing.source?.format.projection == initialProjection, "Auto did not return to the detected projection")
                controller.vrViewing.restore(looking)
                _ = transport.fittingWidth(300)
                require(transport.keyboardButtons.contains { $0.accessibilityLabel() == "VR viewing options" }
                        && !transport.keyboardButtons.contains { $0.title == "180°" }, "compact transport did not preserve its VR menu")
                press("3", code: 20)
                require(!view.vrActive && transport.keyboardButtons.contains { $0.accessibilityLabel() == "VR viewing options" },
                        "ordinary view kept VR active or made its menu unreachable")
                press("0", code: 29)
                require(view.vrActive && controller.vrViewing.state.viewpoint == looking, "Auto did not restore the VR view")
                print("VR format and controls passed. Menu update CPU ms (first, returns): \(menuTimes.map { String(format: "%.3f", $0) }.joined(separator: ", "))")
                controller.shutdown()
                exit(EXIT_SUCCESS)
            }
            if let flag = CommandLine.arguments.firstIndex(of: "--cut-fixture"),
               CommandLine.arguments.indices.contains(flag + 1), url.isFileURL {
                let flatURL = URL(fileURLWithPath: CommandLine.arguments[flag + 1])
                let sources = try? await Task.detached(priority: .utility) {
                    try [url, flatURL].map { source in
                        let cache = try ReadCache(url: source, budgetBytes: 0)
                        defer { cache.close() }
                        return VirtualCutSource(kind: .file, locator: source.path, version: try VirtualCutMediaVersion.read(from: cache))
                    }
                }.value
                guard let sources else { exit(EXIT_FAILURE) }
                let cut = VirtualCut(id: "vr-check", title: "VR check", revision: "1", ranges: [
                    .init(id: "first", source: sources[0], start: 0, end: 1),
                    .init(id: "middle", source: sources[1], start: 0, end: 1),
                    .init(id: "last", source: sources[0], start: 1.25, end: 2.5),
                ])
                guard let timeline = cut.timeline else { exit(EXIT_FAILURE) }
                controller.windowBench.isVirtualCutBench = true
                controller.startVirtualCut(cut, timeline: timeline, key: cut.id, catalog: ("bench", cut.id))
                let first = await wait { controller.virtualCut?.playback.activeSpan == 0 && view.presentedVRView != nil }
                require(first, "initial VR cut source did not activate")
                controller.runInput(.cyclePause, from: .menu)
                controller.vrViewing.restore(.init(yaw: 30, pitch: -12, verticalFOV: 42))
                let cutView = controller.vrViewing.state.viewpoint
                let previousPresentation = controller.windowBench.cutBenchPresented
                _ = controller.seekVirtualCut(to: 1.2)
                let middle = await wait {
                    controller.virtualCut?.playback.activeSpan == 1 && !view.vrActive
                        && controller.windowBench.cutBenchPresented > previousPresentation
                }
                require(middle, "ordinary cut source did not switch out of VR")
                _ = controller.seekVirtualCut(to: 2.2)
                let last = await wait {
                    controller.virtualCut?.playback.activeSpan == 2 && view.vrActive
                        && view.presentedVRView?.view.viewpoint == cutView
                }
                require(last, "returning to the VR source in a cut lost its view")
                _ = controller.seekVirtualCut(to: 1.2)
                _ = controller.seekVirtualCut(to: 2.2)
                let rapid = await wait {
                    controller.virtualCut?.playback.activeSpan == 2 && view.presentedVRView?.view.viewpoint == cutView
                }
                require(rapid, "superseded cut source replaced the latest view")
                print("VR → ordinary → VR cut restored and presented the first source's view after sequential and rapid switches.")
                controller.shutdown()
                exit(EXIT_SUCCESS)
            }
            window.makeKeyAndOrderFront(nil)
            window.orderFrontRegardless()
            app.activate(ignoringOtherApps: true)
            let opened = await wait {
                guard let presented = view.presentedVRView else { return false }
                return expectedProjection == nil || expectedProjection == presented.view.source.format.projection.rawValue
            }
            require(opened, "VR fixture did not present (active \(view.vrActive), occlusion \(window.occlusionState), viewport \(view.viewportPixels), link idle \(view.vrLinkIsIdle))")
            if CommandLine.arguments.contains("--camera-motion") {
                let stabilized = await wait {
                    view.presentedVRView?.view.source.format.projection == .mesh && view.presentedVRView?.view.cameraOrientation != nil
                }
                require(stabilized, "presented mesh frame did not use camera motion")
            }
            let idle = await wait { view.vrLinkIsIdle }
            require(idle, "paused VR display link did not settle")
            let firstReady = (ProcessInfo.processInfo.systemUptime - began) * 1000
            // Exact-index promotion may replace the provisional frame even after its drawable presents.
            // Measure the drag against the buffer the exact timeline is actually retaining.
            let retained = await wait {
                guard controller.core.isPaused, controller.core.displayedFrame == controller.core.position,
                      let cached = controller.core.cache.frame(controller.core.position),
                      let delivered = controller.lastFrame, let presented = view.presentedCapture else { return false }
                return delivered.pixelBuffer === cached.pixelBuffer && presented.frame.pixelBuffer === cached.pixelBuffer
            }
            require(retained, "exact-index picture did not settle before dragging")
            guard let original = controller.lastFrame else { exit(EXIT_FAILURE) }
            let point = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
            @MainActor func event(_ type: NSEvent.EventType, at point: CGPoint) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                                   pressure: 1)!
            }
            if checkRecovery {
                require(!view.benchDropNextVRPresentation, "first projection was not dropped")
                let previous = controller.vrViewing.state
                let hasSecondEye = view.presentedVRView?.view.source.format.stereoLayout != .mono
                if hasSecondEye { controller.vrViewing.chooseEye(.right) }
                let turned = VRViewpoint(yaw: 30, pitch: -15)
                controller.vrViewing.restore(turned)
                let gesture = event(.leftMouseUp, at: point)
                view.smartMagnify(with: gesture)
                let closer = controller.vrViewing.state.viewpoint
                require(closer.yaw == turned.yaw && closer.pitch == turned.pitch && closer.verticalFOV < turned.verticalFOV,
                        "Smart Zoom moved the viewing direction")
                view.smartMagnify(with: gesture)
                let standard = controller.vrViewing.state.viewpoint
                require(standard.yaw == turned.yaw && standard.pitch == turned.pitch && abs(standard.verticalFOV - turned.verticalFOV) < 1e-6,
                        "second Smart Zoom did not restore standard FOV")
                let scaleMode = view.scaleMode
                view.scaleMode = .lanczos
                controller.vrViewing.restore(.init(verticalFOV: 20))
                let upscaled = await wait { view.presentedVRView?.view.viewpoint.verticalFOV == 20 && view.vrLinkIsIdle }
                require(upscaled && view.scalerText.contains("Lanczos"), "VR zoom did not use the configured 2D upscaler")
                view.scaleMode = .bilinear
                let bilinear = await wait { view.scalerText == "VR · Bilinear projection" && view.vrLinkIsIdle }
                require(bilinear, "changing to bilinear did not redraw the paused VR view")
                view.scaleMode = scaleMode
                controller.runInput(.zoomReset, from: .menu)
                require(controller.vrViewing.state.viewpoint == VRViewpoint(), "Command-0 did not restore the forward view")
                require(!hasSecondEye || controller.vrViewing.state.eye == .right, "zoom changed the selected eye")
                let stable = await wait { view.presentedVRView?.view.viewpoint == VRViewpoint() && view.vrLinkIsIdle }
                require(stable, "zoom reset did not present and settle")
                view.benchDropNextVRPresentation = true
                controller.vrViewing.restore(turned)
                let retried = await wait { !view.benchDropNextVRPresentation && view.presentedVRView?.view.viewpoint == turned && view.vrLinkIsIdle }
                require(retried, "visible paused draw did not recover from a dropped presentation")
                window.orderOut(nil)
                let hidden = await wait { !window.occlusionState.contains(.visible) && view.vrLinkIsIdle }
                require(hidden, "window did not become occluded")
                controller.vrViewing.chooseEye(previous.eye)
                controller.vrViewing.restore(previous.viewpoint)
                require(view.vrLinkIsIdle, "pending render woke an occluded paused window")
                window.orderFrontRegardless()
                let revealed = await wait {
                    view.presentedVRView?.view.viewpoint == previous.viewpoint && view.vrLinkIsIdle
                }
                require(revealed && controller.lastFrame?.pixelBuffer === original.pixelBuffer,
                        "revealing the window did not redraw and park the retained frame")
                print("Smart Zoom, Command-0, dropped paused presentation, occlusion recovery and idle link passed.")
            }
            if checkCaptures {
                let captured = await controller.checkPresentedVRCaptures(wait: wait)
                require(captured, "Save/Copy did not reproduce the presented PTS, framing and camera orientation")
                print("Save/Copy matched the confirmed N and N+1 PTS, view and rendered pixels.")
                controller.shutdown()
                exit(EXIT_SUCCESS)
            }
            var cpu: [Double] = []
            var wall: [Double] = []
            for round in 0..<30 {
                let dx: CGFloat = round.isMultiple(of: 2) ? 48 : -48
                let moved = CGPoint(x: point.x + dx, y: point.y + 12)
                let previous = controller.vrViewing.state.viewpoint
                let down = event(.leftMouseDown, at: point)
                let drag = event(.leftMouseDragged, at: moved)
                let up = event(.leftMouseUp, at: moved)
                let start = ProcessInfo.processInfo.systemUptime
                let cpuStart = StartupTrace.threadCPU()
                view.mouseDown(with: down)
                view.mouseDragged(with: drag)
                view.mouseUp(with: up)
                cpu.append(StartupTrace.threadCPU() - cpuStart)
                let current = controller.vrViewing.state.viewpoint
                require(current != previous, "drag did not move the view")
                let displayed = await wait { view.presentedVRView?.view.viewpoint == current }
                require(displayed, "drag did not redraw the paused frame")
                wall.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
                require(controller.lastFrame?.pixelBuffer === original.pixelBuffer, "drag replaced the decoded picture")
            }
            let viewpoint = controller.vrViewing.state.viewpoint
            controller.runInput(.frameStep, from: .menu)
            let stepped = await wait { view.presentedVRView?.pts != original.pts && view.presentedVRView != nil }
            require(stepped && view.presentedVRView?.view.viewpoint == viewpoint, "frame step lost the viewing angle")
            let playbackStart = controller.core.position
            let skipStart = view.skippedFrames
            let sampleCount = CommandLine.arguments.contains("--playback-sample") ? 60 : 3
            let playbackBegan = ProcessInfo.processInfo.systemUptime
            controller.core.play()
            let played = await wait { controller.core.position >= playbackStart + sampleCount }
            require(played, "playback did not wake the paused display link")
            controller.core.pause()
            let playbackDuration = ProcessInfo.processInfo.systemUptime - playbackBegan
            if sampleCount > 3 {
                print(String(format: "VR playback advanced %d frames in %.3f s, %d decoded deliveries superseded before drawing",
                             controller.core.position - playbackStart, playbackDuration, view.skippedFrames - skipStart))
            }
            let settled = await wait { view.vrLinkIsIdle }
            require(settled, "display link kept running after re-pausing")
            let pixelSize = view.viewportPixels
            require(controller.captureVRView(seconds: controller.core.currentSeconds)?.pixelSize == pixelSize,
                    "capture does not use the viewport backing size")

            if let competitionMode {
                guard let index = controller.core.index else { exit(EXIT_FAILURE) }
                let player = controller.core
                let preview = competitionMode == "preview" || competitionMode == "both"
                let exporting = competitionMode == "export" || competitionMode == "both"
                controller.stopBenchFilmstrip()
                player.seek(toFrame: 0)
                let ready = await wait { view.presentedVRView?.pts == index.pts(forFrame: 0) }
                require(ready, "competition start frame did not present")
                if preview {
                    controller.hover(0.1)
                    let available = await wait { controller.previewImage != nil && controller.hoverOriginal != nil }
                    require(available, "competition hover unavailable")
                }
                // Hold the sampled timeline image while the synthetic look events run. The OS pointer
                // can be over another window, which would otherwise dismiss a simulated hover.
                let hoverSample = preview ? controller.hoverOriginal : nil
                let end = min(89, index.frameCount - 1)
                let start = ProcessInfo.processInfo.systemUptime
                if exporting {
                    player.setLoop(seconds: 0...index.seconds(forFrame: end))
                    player.startExport(selection: .all, view: controller.captureVRView(seconds: 0),
                                       cameraOrientation: controller.vrViewing.orientationReader())
                    require(player.isExporting, "competition export did not start")
                }
                var latencies: [Double] = []
                var previewUpdates = 0, overlappingRotations = 0
                let skips = view.skippedFrames
                var previousFrame = 0, presentationGaps = 0
                view.onBenchVRPresentation = { pts in
                    let frame = index.frameNumber(forPTS: pts)
                    if frame > previousFrame { presentationGaps += frame - previousFrame - 1 }
                    previousFrame = frame
                }
                var lastImage = controller.previewImage
                var finishedExportAt: Double?
                player.play()
                for i in 0..<24 {
                    let changedAt = ProcessInfo.processInfo.systemUptime
                    if player.isExporting { overlappingRotations += 1 }
                    else if exporting && finishedExportAt == nil { finishedExportAt = changedAt }
                    var target = viewpoint
                    target.yaw += i.isMultiple(of: 2) ? 8 : -8
                    if let hoverSample { controller.useBenchHover(hoverSample) }
                    controller.vrViewing.restore(target)
                    let targetView = controller.vrViewing.state.viewpoint
                    let presented = await wait { view.presentedVRView?.view.viewpoint == targetView }
                    require(presented, "competition rotation did not present")
                    latencies.append((ProcessInfo.processInfo.systemUptime - changedAt) * 1000)
                    if lastImage !== controller.previewImage { previewUpdates += 1; lastImage = controller.previewImage }
                }
                player.pause()
                view.onBenchVRPresentation = nil
                let sampleSeconds = ProcessInfo.processInfo.systemUptime - start
                require(!preview || previewUpdates > 0, "no completed hover projections during rotation")
                require(!exporting || overlappingRotations > 0, "export finished before sampling began")
                let sorted = latencies.sorted()
                print(String(format: "VR competition %@: %d frame positions in %.3f s, look-to-present p50/p95 %.2f/%.2f ms, %d superseded, %d gaps between presented frames, %d observed hover updates, %d/24 rotations overlapping export",
                             competitionMode, player.position, sampleSeconds, sorted[11], sorted[22],
                             view.skippedFrames - skips, presentationGaps, previewUpdates, overlappingRotations))
                if exporting {
                    let deadline = start + 60
                    while player.isExporting && ProcessInfo.processInfo.systemUptime < deadline {
                        try? await Task.sleep(for: .milliseconds(20))
                    }
                    require(!player.isExporting, "competition export did not finish")
                    let elapsed = (finishedExportAt ?? ProcessInfo.processInfo.systemUptime) - start
                    let (count, width) = await Task.detached(priority: .utility) {
                        let files = (try? FileManager.default.contentsOfDirectory(at: exportDirectory,
                            includingPropertiesForKeys: nil)) ?? []
                        let first = files.first.flatMap { CGImageSourceCreateWithURL($0 as CFURL, nil) }
                        let properties = first.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }
                        try? FileManager.default.removeItem(at: exportDirectory)
                        return (files.count, properties?[kCGImagePropertyPixelWidth] as? Int ?? 0)
                    }.value
                    require(count == end + 1 && width == 3840, "unexpected competition export: \(count) files, width \(width)")
                    print(String(format: "VR competition export: %d files in %.3f s (%.1f frames/s)", count, elapsed, Double(count) / elapsed))
                }
                controller.shutdown()
                exit(EXIT_SUCCESS)
            }
            let fullscreenRequested = CommandLine.arguments.contains("--fullscreen")
            if fullscreenRequested {
                window.level = .normal
                window.collectionBehavior = [.fullScreenPrimary]
                window.toggleFullScreen(nil)
                let entered = await wait {
                    controller.isFullScreen && controller.seekBar.transport.keyboardButtons.last?.toolTip == "Exit Full Screen"
                        && view.presentedVRView?.view.pixelSize == view.viewportPixels
                }
                require(entered && view.presentedVRView?.view.viewpoint == viewpoint, "fullscreen lost the viewing angle")
                window.toggleFullScreen(nil)
                let returned = await wait {
                    !controller.isFullScreen && controller.seekBar.transport.keyboardButtons.last?.toolTip == "Enter Full Screen"
                }
                require(returned, "fullscreen did not exit")
            }

            controller.closeFile()
            controller.open(url)
            let resumed = await wait { view.presentedVRView?.view.viewpoint == viewpoint }
            require(resumed, "reopening did not restore the viewing angle")
            func percentile(_ samples: [Double], _ fraction: Double) -> Double {
                samples.sorted()[Int((Double(samples.count - 1) * fraction).rounded(.up))]
            }
            print(String(format: "VR window %.0f×%.0f, first ready %.1f ms, drag CPU p50 %.3f p95 %.3f ms, presented wall p50 %.2f p95 %.2f ms",
                pixelSize.width, pixelSize.height, firstReady, percentile(cpu, 0.5), percentile(cpu, 0.95),
                percentile(wall, 0.5), percentile(wall, 0.95)))
            print("VR playback checks passed, including paused drag, frame step, capture size, resume\(fullscreenRequested ? ", fullscreen" : "").")
            controller.shutdown()
            exit(EXIT_SUCCESS)
        }
        app.run()
        exit(EXIT_FAILURE)
    }

    private func checkPresentedVRCaptures(wait: (@MainActor () -> Bool) async -> Bool) async -> Bool {
        guard let index = core.index, let url = core.url, index.frameCount > 10 else { return false }
        let checkMotion = CommandLine.arguments.contains("--camera-motion")
        let naming = FrameNaming(directoryTemplate: core.config.frameDirectory, fileTemplate: core.config.frameTemplate)
        let rotation = core.info?.rotationClockwise ?? 0
        var copies: [(data: Data, frame: Int)] = []
        windowBench.onBenchFrameCopy = { copies.append(($0, $1)) }
        defer {
            videoView.benchHoldVRPresentation = false
            windowBench.onBenchFrameCopy = nil
        }
        core.seek(toFrame: 8)
        guard await wait({
            videoView.presentedVRView?.pts == index.pts(forFrame: 8)
                && (!checkMotion || videoView.presentedVRView?.view.cameraOrientation != nil)
        }) else { return false }

        for number in 8...9 {
            guard let presented = videoView.presentedCapture, let view = presented.view,
                  presented.frame.pts == index.pts(forFrame: number) else { return false }
            if number == 8 {
                videoView.benchHoldVRPresentation = true
                core.seek(toFrame: 9)
                guard await wait({ lastFrame?.pts == index.pts(forFrame: 9) }),
                      videoView.presentedVRView?.pts == presented.frame.pts else { return false }
            }
            let count = copies.count + 1
            core.play()
            guard !core.isPaused else { return false }
            core.perform(.screenshot)
            core.perform(.copyFrame)
            core.pause()
            // Change the viewport before the queued captures finish. Both must keep the view at the command.
            vrViewing.restore(.init(yaw: Double(number) * 3, pitch: -10, verticalFOV: 45))
            videoView.benchHoldVRPresentation = false
            videoView.refreshVRView()
            guard await wait({ copies.count == count && core.savedCount == count }),
                  let copy = copies.last, copy.frame == number, let saved = core.lastSavedURL,
                  saved.lastPathComponent == naming.fileName(forVideo: url, frame: number,
                    seconds: index.seconds(forPTS: presented.frame.pts), format: .png) else { return false }

            let matches = await Task.detached(priority: .utility) {
                let renderer = FrameImageRenderer()
                let reference = saved.deletingLastPathComponent().appendingPathComponent("reference.png")
                defer { try? FileManager.default.removeItem(at: reference) }
                do {
                    let png = try renderer.pngData(presented.frame, rotationClockwise: rotation, view: view).data
                    try renderer.write(presented.frame, rotationClockwise: rotation, format: .png,
                                       quality: 95, view: view, to: reference)
                    let expected = try Data(contentsOf: reference)
                    return try copy.data == png && Data(contentsOf: saved) == expected
                } catch { return false }
            }.value
            guard matches else { return false }
            print("VR capture frame \(number) PTS \(presented.frame.pts), orientation \(String(describing: view.cameraOrientation)), \(view.viewpoint)")
            if number == 8 {
                guard await wait({
                    videoView.presentedVRView?.pts == index.pts(forFrame: 9)
                        && (!checkMotion || videoView.presentedVRView?.view.cameraOrientation != nil)
                }) else { return false }
            }
        }
        return true
    }
}
