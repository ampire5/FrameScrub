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

#if DEBUG
extension PlayerWindowController {
    func runWindowLifecycleBench(_ bench: WindowLifecycleBench) {
        Task { @MainActor in
            guard await benchWait({ self.window?.isVisible == true && self.window?.screen != nil }) else {
                WindowLifecycleBench.fail("window never became visible on a display")
            }
            switch bench.mode {
            case .toolbar: await benchFullScreenToolbar(bench.urls[0])
            case .trackball: await benchTrackball(bench.urls[0])
            case .autoCrop:
                // A 960×540 grey picture padded with 32 black columns on each side.
                openBenchFile(bench.urls[0])
                let expected = CGRect(x: 32, y: 0, width: 960, height: 540)
                let size = CGSize(width: 1024, height: 540)
                guard await benchWait({ core.displayGeometry.cropRect(in: size) == expected }),
                      core.isPaused, videoView.geometry == core.displayGeometry else {
                    WindowLifecycleBench.fail("no early crop on the paused network picture")
                }
                runInput(.cycleAspect, from: .keyboard)
                guard videoView.geometry.crop == DisplayGeometry.identity.crop else {
                    WindowLifecycleBench.fail("No Crop did not restore the whole picture")
                }
                print("Paused network picture cropped to 960×540 before the delayed scan, No Crop restored 1024×540")
            case .localCut: await benchLocalCut(bench.urls)
            case .home: await benchHomeReturn(bench)
            case .picture:
                var firstPicture: Double?
                let start = PlaybackDiagnostics.now()
                videoView.onBenchPresented = { firstPicture = $0 }
                openBenchFile(bench.urls[0])
                guard await benchWait({ firstPicture != nil }), let firstPicture else {
                    WindowLifecycleBench.fail("first drawable was not presented")
                }
                print(String(format: "open to first presented video frame: %.1f ms", (firstPicture - start) * 1000))
            case .launch, .infoPanel:
                showInitialHome()
                guard let home, let window, window.firstResponder === home.browser,
                      window.toolbar === home.browser.nsToolbar else {
                    WindowLifecycleBench.fail("launch lost the Recent browser or its keyboard focus")
                }
                window.displayIfNeeded()
                StartupTrace.mark("initial Home on screen")
                let checkInfoPanel = bench.mode == .infoPanel
                if checkInfoPanel {
                    let defaults = UserDefaults.standard
                    var arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
                    arguments["statsPanelVisible"] = true
                    defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
                }
                await benchHomeFolderReturn(bench.urls[0], checkInfoPanel: checkInfoPanel)
            case .open, .close: await benchOpenRequests(bench)
            case .hover: await benchHover(bench)
            case .sequentialScrub: await benchSequentialScrub(bench.urls[0], replacement: bench.urls.dropFirst().first)
            case .precisionScroll: await benchPrecisionScroll(bench.urls[0])
            case .frameCapture: await benchFrameCapture(bench.urls[0])
            case .timelineUpdates: await benchTimelineUpdates(bench.urls[0], replacement: bench.urls.dropFirst().first)
            case .cursor:
                if let failure = await benchViewingCursor(bench.urls[0]) { WindowLifecycleBench.fail(failure) }
            }
            await withCheckedContinuation { answer in PlaybackDiagnostics.shared.flush { answer.resume() } }
            exit(EXIT_SUCCESS)
        }
    }

    private func benchFullScreenToolbar(_ url: URL) async {
        showInitialHome()
        openBenchFile(url)
        guard let window, let home, await benchWait({ !showsHome && videoView.displayedImage != nil }) else {
            WindowLifecycleBench.fail("toolbar test needs a video")
        }
        window.level = .normal
        window.collectionBehavior = [.fullScreenPrimary]
        let toolbar = home.browser.nsToolbar
        func visible() -> Bool {
            window.layoutIfNeeded()
            let views = (toolbar.visibleItems ?? []).compactMap(\.view)
            let drawn = views.filter { view in
                guard let host = view.window, host.isVisible, !view.isHiddenOrHasHiddenAncestor,
                      !view.visibleRect.isEmpty else { return false }
                let rect = host.convertToScreen(view.convert(view.visibleRect, to: nil))
                return window.frame.intersection(rect).height > 5
            }
            print("Toolbar full=\(isFullScreen) attached=\(window.toolbar === toolbar) visible=\(toolbar.isVisible) controls=\(views.count) drawn=\(drawn.count) inset=\(home.browser.safeAreaInsets.top) layout=\(window.contentLayoutRect.height) height=\(window.frame.height)")
            return window.toolbar === toolbar && toolbar.isVisible && !drawn.isEmpty
        }
        func toggle(_ entering: Bool) async {
            window.toggleFullScreen(nil)
            guard await benchWait({ isFullScreen == entering }) else { WindowLifecycleBench.fail("full screen transition") }
            try? await Task.sleep(for: .milliseconds(850))
        }
        await toggle(true)
        let videoInset = window.frame.height - window.contentLayoutRect.height
        showHome()
        try? await Task.sleep(for: .milliseconds(100))
        let during = visible()
        toolbar.isVisible = false
        try? await Task.sleep(for: .milliseconds(250))
        let recoveredFull = visible()
        window.toolbar = nil
        try? await Task.sleep(for: .milliseconds(250))
        let reattachedFull = visible()
        _ = returnFromHome()
        try? await Task.sleep(for: .milliseconds(100))
        showHome()
        try? await Task.sleep(for: .milliseconds(400))
        let again = visible()
        await toggle(false)
        let after = visible()
        await toggle(true)
        var fromGrid = visible()
        for round in 0..<4 {
            if round == 0 { _ = returnFromHome() }
            else { openBenchFile(url) }
            guard await benchWait({ !showsHome && videoView.displayedImage != nil }) else {
                WindowLifecycleBench.fail("could not reopen the video from full-screen Grid")
            }
            try? await Task.sleep(for: .milliseconds(350))
            guard window.toolbar === toolbar, !toolbar.isVisible,
                  window.frame.height - window.contentLayoutRect.height <= videoInset + 1 else {
                WindowLifecycleBench.fail("toolbar covers the full-screen video")
            }
            if round == 3 { showHome() } else { closeFile() }
            try? await Task.sleep(for: .milliseconds(350))
            fromGrid = visible() && fromGrid
        }
        _ = returnFromHome()
        await toggle(false)
        showHome()
        try? await Task.sleep(for: .milliseconds(250))
        let afterVideo = visible()
        // Simulate AppKit retaining a collapsed toolbar or restoring the player's nil toolbar.
        toolbar.isVisible = false
        _ = returnFromHome()
        showHome()
        let reused = visible()
        // A late change after the delegate callback and its queued work have both run.
        try? await Task.sleep(for: .milliseconds(100))
        window.toolbar = nil
        try? await Task.sleep(for: .milliseconds(150))
        let restored = visible()
        window.toolbar = toolbar
        toolbar.isVisible = false
        try? await Task.sleep(for: .milliseconds(150))
        let uncollapsed = visible()
        print("Grid toolbar full screen=\(during && again && fromGrid) after exit=\(after && afterVideo) " +
              "late attach=\(restored && reattachedFull) late show=\(uncollapsed && recoveredFull)")
        guard during && recoveredFull && reattachedFull && again && after && fromGrid && afterVideo && reused && restored && uncollapsed else { WindowLifecycleBench.fail("Grid toolbar missing") }
    }

    private func benchTrackball(_ url: URL) async {
        showInitialHome()
        openBenchFile(url)
        guard let window, let home, await benchWait({ !showsHome && core.index != nil && videoView.displayedImage != nil }) else {
            WindowLifecycleBench.fail("no player for trackball test home=\(showsHome) file=\(core.index != nil) frame=\(videoView.displayedImage != nil)")
        }
        func button(_ type: NSEvent.EventType, _ count: Int) {
            window.sendEvent(NSEvent.mouseEvent(with: type, location: NSPoint(x: 110, y: 110), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: count, pressure: 0)!)
        }
        func key(_ text: String, _ code: UInt16, repeatKey: Bool = false) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: repeatKey, keyCode: code)!
        }
        window.orderOut(nil)
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.level = .floating
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
        guard await benchWait({ window.occlusionState.contains(.visible) }) else {
            WindowLifecycleBench.fail("mini strip needs a visible window active=\(NSApp.isActive) space=\(window.isOnActiveSpace) ordered=\(window.isVisible)")
        }
        benchSetMiniPin(false)
        let savedConfig = globalConfig
        var jumps = savedConfig
        jumps.navigationFilmstrip = true
        jumps.navigationFilmstripSeeksOnly = true
        applyConfig(jumps)
        seekBar.foldForMiniFilmstrip()
        core.seek(toFrame: 10)
        runInput(.seek(1, .exact), from: .keyboard)
        guard navigationRibbon.isPresenting else { WindowLifecycleBench.fail("time jump did not reveal mini strip full=\(filmstripShown) frame=\(core.position) visible=\(window.occlusionState.contains(.visible))") }
        perform([.scrubFrames(-2, ticks: false)], from: .mouse, fresh: true)
        guard !navigationRibbon.isPresenting else { WindowLifecycleBench.fail("scrub kept time jump strip pinned=\(miniFilmstripSaved) full=\(filmstripShown) seeks=\(globalConfig.navigationFilmstripSeeksOnly) frame=\(core.position)") }
        perform([.scrubFrames(1, ticks: false)], from: .mouse, fresh: true)
        runInput(.frameStep, from: .keyboard)
        guard !navigationRibbon.isPresenting else { WindowLifecycleBench.fail("scrub or step revealed mini strip") }
        runInput(.seek(-1, .exact), from: .keyboard)
        guard navigationRibbon.isPresenting else { WindowLifecycleBench.fail("reverse seek lost mini strip") }
        benchSetMiniPin(true)
        perform([.scrubFrames(1, ticks: false)], from: .mouse, fresh: true)
        guard navigationRibbon.isPresenting else { WindowLifecycleBench.fail("scrub hid pinned strip") }
        benchSetMiniPin(false)
        applyConfig(savedConfig)
        print("Mini filmstrip time jumps=true scrub=false frame step=false pinned=true")
        core.seek(toFrame: 10)
        button(.leftMouseDown, 1)
        pointingCommand("modifierDown")
        for n in 1...20 {
            pointingCommand("shuttleLater")
            guard core.direction == 1, core.speed == Double(n) / 20 else {
                WindowLifecycleBench.fail("lost forward shuttle step at \(n)")
            }
        }
        for _ in 0..<20 { pointingCommand("shuttleEarlier") }
        guard core.isPaused else { WindowLifecycleBench.fail("shuttle missed neutral") }
        pointingCommand("shuttleEarlier")
        button(.rightMouseDown, 1)
        button(.rightMouseUp, 1)
        button(.leftMouseUp, 1)
        pointingCommand("modifierUp")
        guard !core.isPaused, core.direction == -1, core.speed == 0.05, !showsHome else {
            WindowLifecycleBench.fail("ring failed to keep reverse playback")
        }
        pointingCommand("modifierDown")
        pointingCommand("shuttleLater")
        pointingCommand("modifierUp")
        guard core.isPaused, core.direction == 1, core.speed == 1 else {
            WindowLifecycleBench.fail("one-shot release leaked into the next gesture")
        }
        pointingCommand("modifierDown")
        pointingCommand("shuttleLater")
        button(.rightMouseDown, 1)
        button(.rightMouseUp, 1)
        windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: window))
        pointingCommand("modifierUp")
        guard core.isPaused, core.speed == 1 else { WindowLifecycleBench.fail("focus loss kept shuttle active") }
        button(.leftMouseDown, 1)
        guard benchFineScrub else { WindowLifecycleBench.fail("left hold lost fine scrub") }
        benchBallMovement()
        button(.leftMouseUp, 1)
        button(.leftMouseDown, 2)
        button(.leftMouseUp, 2)
        guard !showsHome && !benchFineScrub else { WindowLifecycleBench.fail("fine scrub became a click") }
        button(.leftMouseDown, 1)
        button(.leftMouseUp, 1)
        windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: window))
        button(.leftMouseDown, 2)
        button(.leftMouseUp, 2)
        guard !showsHome else { WindowLifecycleBench.fail("click survived focus loss") }
        for count in 1...2 {
            button(.leftMouseDown, count)
            button(.leftMouseUp, count)
        }
        let opened = showsHome && window.firstResponder === home.browser
        guard opened else { WindowLifecycleBench.fail("double click missed Grid") }
        // A repeat exercises routing without actually switching the window to full screen.
        guard handleWindowKey(key("f", 3, repeatKey: true)) else { WindowLifecycleBench.fail("Grid swallowed F") }
        guard await benchWait({ home.browser.selection != nil }),
              home.browser.handleKey(key("s", 1)), home.browser.isTypingName(at: ProcessInfo.processInfo.systemUptime),
              !handleWindowKey(key("f", 3, repeatKey: true)) else { WindowLifecycleBench.fail("Grid name search lost F") }
        guard returnFromHome() else { WindowLifecycleBench.fail("could not return to video") }
        // Simulate a late browser focus request from the previous page.
        window.makeFirstResponder(home.browser)
        let wasMuted = core.isMuted
        let event = key("m", 46)
        if !handleWindowKey(event) { window.sendEvent(event) }
        let focused = window.firstResponder === videoView
        let muted = core.isMuted != wasMuted
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 120, height: 24))
        window.contentView?.addSubview(editor)
        guard window.makeFirstResponder(editor), !handleWindowKey(key("m", 46)),
              !window.makeFirstResponder(home.browser), window.firstResponder === editor else {
            WindowLifecycleBench.fail("hidden browser or video took the editor's focus")
        }
        focusVideo()
        editor.removeFromSuperview()
        print("Trackball double click=\(opened) video focus=\(focused) mute key=\(muted)")
        guard opened && focused && muted else { WindowLifecycleBench.fail("trackball routing") }
    }

    private func benchWait(_ condition: @MainActor () -> Bool) async -> Bool {
        let end = PlaybackDiagnostics.now() + 6
        repeat {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        } while PlaybackDiagnostics.now() < end
        return false
    }

    private func benchTimelineUpdates(_ clip: URL, replacement: URL?) async {
        let environment = ProcessInfo.processInfo.environment
        let coldPlayback = environment["FRAMESCRUB_TIMELINE_BENCH_COLD_PLAYBACK"] == "1"
        guard let raw = environment["FRAMESCRUB_TIMELINE_BENCH_MARKS"],
              let markCount = Int(raw), [0, 100, 1000].contains(markCount) else {
            WindowLifecycleBench.fail("set FRAMESCRUB_TIMELINE_BENCH_MARKS to 0, 100, or 1000")
        }
        let fileBytes = await Task.detached(priority: .utility) {
            try? clip.resourceValues(forKeys: [.fileSizeKey]).fileSize.map(Int64.init)
        }.value
        guard let fileBytes else { WindowLifecycleBench.fail("cannot stat timeline test clip") }
        let marks = (0..<markCount).map { offset -> [Double] in
            let start = 4 * offset + 1
            let startTime = Double(start) / 24.0
            let endTime = Double(start + 1) / 24.0
            return [startTime, endTime]
        }
        resumeStore.save(.init(position: 15, marks: marks), for: clip, size: fileBytes)
        await benchOpenPicture(clip)
        guard await benchWait({ core.index?.isExact == true &&
            core.displayedFrame == core.position && window?.occlusionState.contains(.visible) == true }),
              core.frameCount >= 4000, core.marks.segments.count == markCount else {
            WindowLifecycleBench.fail("timeline fixture must be indexed, visible, 24 fps and 4000+ frames; got \(core.marks.segments.count) marks")
        }
        print("timeline-updates: pid=\(getpid()) marks=\(markCount) size=\(seekBar.bounds.size) frames=\(core.frameCount)")
        for visible in [true, false] {
            setAlwaysShowPlaybackControls(visible)
            if seekBar.filmPinned != visible { seekBar.toggleFilmPin() }
            for phase in ["paused", "scrub", "playback"] {
                core.pause()
                let origin = 360 + (visible ? 0 : 1400)
                core.seek(toFrame: origin)
                guard await benchWait({ core.displayedFrame == origin }) else {
                    WindowLifecycleBench.fail("timeline phase did not reach starting frame")
                }
                cancelBenchSeekBarHide()
                seekBar.keepsControlsWhenPaused = visible
                seekBar.setFilmRevealed(visible, force: true)
                seekBar.setPlaybackControlsVisible(visible)
                seekBar.alphaValue = visible ? 1 : 0
                seekBar.refreshVisibility()
                try? await Task.sleep(for: .milliseconds(700))
                let clearsCache = coldPlayback && phase == "playback"
                if clearsCache { core.cache.removeAll() }
                let measured = TimelineWorkBench(startFrame: core.position)
                seekBar.timelineWorkBench = measured
                switch phase {
                case "scrub":
                    for turn in 0..<72 {
                        perform([.scrubFrames(turn < 36 ? 10 : -10, ticks: false)], from: .menu, fresh: turn == 0)
                        try? await Task.sleep(for: .milliseconds(16))
                    }
                case "playback":
                    core.play()
                    try? await Task.sleep(for: .seconds(3))
                default:
                    try? await Task.sleep(for: .seconds(1))
                }
                seekBar.timelineWorkBench = nil
                guard (seekBar.alphaValue > 0.01) == visible, seekBar.showsFilmstrip == visible else {
                    WindowLifecycleBench.fail("timeline visibility changed during \(phase)")
                }
                if clearsCache, core.position <= measured.startFrame || (visible && measured.cacheRebuilds.count < 2) {
                    WindowLifecycleBench.fail("cold playback must advance while the cache changes")
                }
                measured.lines(marks: markCount, phase: clearsCache ? "playback-cold" : phase,
                               visible: visible, endFrame: core.position)
                    .forEach { print($0) }
            }
        }
        if markCount == 1000 { await verifyTimelineMarkGeometry(replacement: replacement) }
    }

    private func verifyTimelineMarkGeometry(replacement: URL?) async {
        core.pause()
        setAlwaysShowPlaybackControls(true)
        if !seekBar.filmPinned { seekBar.toggleFilmPin() }
        updateSeekBar()

        func check(_ step: String) {
            let actual = seekBar.benchMarkGeometry
            let expected = core.marks.segments.map { $0.start...$0.end }
            let expectedLeadIns: [ClosedRange<Int>]
            if let index = core.index, index.isExact {
                expectedLeadIns = expected.compactMap { mark in
                    let key = index.keyframe(atOrBefore: mark.lowerBound)
                    return key < mark.lowerBound ? key...(mark.lowerBound - 1) : nil
                }
            } else {
                expectedLeadIns = []
            }
            guard actual.marks == expected, actual.leadIns == expectedLeadIns, actual.open == core.marks.open else {
                WindowLifecycleBench.fail("stale mark ranges or keyframe lead-ins after \(step)")
            }
        }

        check("opening with an exact index")
        guard let first = core.marks.segments.first, first.start > 0 else {
            WindowLifecycleBench.fail("first mark is unavailable for projection regression")
        }
        let handle = MarkEdgeHandle.segment(frame: first.start, edge: .start)
        guard core.beginMarkEdgeDrag(handle) else { WindowLifecycleBench.fail("could not begin first mark drag") }
        core.moveMarkEdge(toFrame: 0)
        guard core.marks.segments.first?.start == 0 else { WindowLifecycleBench.fail("the mark did not move") }
        check("drag")
        core.cancelEdgeDrag()
        guard core.marks.segments.first == first else { WindowLifecycleBench.fail("cancel did not restore mark") }
        check("cancel")
        guard core.beginMarkEdgeDrag(handle) else { WindowLifecycleBench.fail("could not begin second mark drag") }
        core.moveMarkEdge(toFrame: 0)
        core.endEdgeDrag()
        check("commit")
        core.undoMarks()
        guard core.marks.segments.first == first else { WindowLifecycleBench.fail("undo did not restore mark") }
        check("undo")
        core.redoMarks()
        guard core.marks.segments.first?.start == 0 else { WindowLifecycleBench.fail("redo did not move mark") }
        check("redo")

        if let replacement {
            await benchOpenPicture(replacement)
            guard core.marks.isEmpty else { WindowLifecycleBench.fail("replacement retained old marks") }
            check("replacing the file")
        }
        print("timeline-updates: mark geometry passed for exact index, drag, cancel, commit, undo, redo\(replacement != nil ? ", and file replacement" : "")")
    }

    private func benchPressClose() {
        guard let window, let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "w",
                charactersIgnoringModifiers: "w", isARepeat: false, keyCode: 13),
              NSApp.mainMenu?.performKeyEquivalent(with: event) == true
        else { WindowLifecycleBench.fail("Close key equivalent was not handled") }
    }

    private func benchOpenPicture(_ url: URL) async {
        openBenchFile(url)
        guard await benchWait({ self.core.url == url && self.videoView.displayedImage != nil }) else {
            WindowLifecycleBench.fail("fixture picture did not arrive")
        }
    }

    private func benchFrameCapture(_ url: URL) async {
        await benchOpenPicture(url)
        guard await benchWait({ core.index?.isExact == true && core.frameCount > 921 }) else {
            WindowLifecycleBench.fail("frame capture requires a numbered, indexed fixture")
        }
        var shown: Int?
        var copied: [(Data, Int)] = []
        videoView.onBenchFramePresented = { shown = $0 }
        windowBench.onBenchFrameCopy = { copied.append(($0, $1)) }
        defer { videoView.onBenchFramePresented = nil; windowBench.onBenchFrameCopy = nil }
        setAlwaysShowPlaybackControls(true)
        func select(_ frame: Int, cold: Bool = false) {
            positionWillMove()
            if cold { core.cache.removeAll() }
            core.seek(toFrame: frame)
        }
        func prepareColdSeek() async {
            select(100)
            guard await benchWait({ shown == 100 }) else { WindowLifecycleBench.fail("frame 100 never appeared") }
            select(900, cold: true)
            guard core.position == 900, shown == 100, !core.cache.hasReadyFrame(900) else {
                WindowLifecycleBench.fail("seek did not leave frame 900 pending")
            }
        }
        func imageNumber(_ data: Data) -> Int? {
            guard let image = NSBitmapImageRep(data: data), image.pixelsWide == 320, image.pixelsHigh == 180 else { return nil }
            return (0..<10).reduce(0) { number, bit in
                let white = image.colorAt(x: 40 + bit * 26, y: 133)?.usingColorSpace(.deviceRGB)?.redComponent ?? 0
                return number + (white > 0.5 ? 1 << bit : 0)
            }
        }

        await prepareColdSeek()
        let label = NSAccessibility.unignoredChildren(from: [seekBar]).compactMap { $0 as? NSView }
            .first { $0.accessibilityRole() == .slider }?.accessibilityValueDescription()
        guard seekBar.pendingPicture == 900, label?.contains("Waiting for picture") == true else {
            WindowLifecycleBench.fail("the timeline did not distinguish the pending frame from the displayed frame")
        }
        print("frame capture pending: shown=\(shown ?? -1), selected=\(core.position), AX=\(label ?? "nil")")
        if let directory = ProcessInfo.processInfo.environment["FRAMESCRUB_FRAME_CAPTURE_SHOTS"] {
            func capture(_ name: String) {
                window?.layoutIfNeeded()
                seekBar.layoutSubtreeIfNeeded()
                seekBar.displayIfNeeded()
                guard let image = seekBar.bitmapImageRepForCachingDisplay(in: seekBar.bounds) else {
                    WindowLifecycleBench.fail("could not capture the timeline")
                }
                seekBar.cacheDisplay(in: seekBar.bounds, to: image)
                guard let png = image.representation(using: .png, properties: [:]) else {
                    WindowLifecycleBench.fail("could not encode the timeline")
                }
                let path = URL(filePath: directory, directoryHint: .isDirectory).appending(path: name + ".png")
                do { try png.write(to: path) }
                catch { WindowLifecycleBench.fail("could not write the timeline capture: \(error)") }
            }
            for (name, revealed) in [("folded", false), ("filmstrip", true)] {
                seekBar.setFilmRevealed(revealed)
                seekBar.setPendingPicture(nil)
                capture("\(name)-before")
                seekBar.setPendingPicture(900)
                capture("\(name)-pending")
            }
        }
        runInput(.copyFrame, from: .menu)
        guard await benchWait({ copied.count == 1 && shown == 900 && seekBar.pendingPicture == nil }),
              copied[0].1 == 900, imageNumber(copied[0].0) == 900 else {
            WindowLifecycleBench.fail("copy did not produce the numbered target, got \(copied.map { ($0.1, imageNumber($0.0)) })")
        }
        await prepareColdSeek()
        runInput(.screenshot, from: .menu)
        guard await benchWait({ core.lastSavedURL != nil && shown == 900 }), let saved = core.lastSavedURL,
              saved.lastPathComponent.contains("f000900"), let data = try? Data(contentsOf: saved), imageNumber(data) == 900 else {
            WindowLifecycleBench.fail("save did not produce the numbered target")
        }
        print("frame capture paused: copy=900 save=\(saved.lastPathComponent)")

        await prepareColdSeek()
        runInput(.copyFrame, from: .menu)
        runInput(.screenshot, from: .menu)
        select(400)
        guard await benchWait({ shown == 400 }), copied.count == 1, core.lastSavedURL == saved else {
            WindowLifecycleBench.fail("superseded capture was delivered or sought to the wrong frame")
        }
        await prepareColdSeek()
        runInput(.markIn, from: .menu)
        guard core.marks.open == 900 else { WindowLifecycleBench.fail("mark used a frame other than 900") }
        await prepareColdSeek()
        runInput(.abLoop, from: .menu)
        select(920)
        runInput(.abLoop, from: .menu)
        guard core.loopA == 900, core.loopB == 920 else { WindowLifecycleBench.fail("A–B used frames other than 900–920") }
        print("frame capture paused: replacement=400 mark=900 A–B=900–920")

        runInput(.abLoop, from: .menu)
        select(100)
        guard await benchWait({ shown == 100 }) else { WindowLifecycleBench.fail("could not reset the playback sample") }
        var consecutive = 0
        videoView.onBenchFramePresented = { frame in
            if let previous = shown, previous == frame { return }
            consecutive = shown.map { (1...3).contains(frame - $0) } == true ? consecutive + 1 : 0
            shown = frame
        }
        core.play()
        guard await benchWait({ consecutive >= 4 && !core.isPaused }),
              let delivered = core.displayedFrame else { WindowLifecycleBench.fail("playback did not present a picture") }
        let shownAtCommand = shown
        runInput(.copyFrame, from: .menu)
        guard await benchWait({ copied.count == 2 }), copied[1].1 == delivered,
              imageNumber(copied[1].0) == delivered else { WindowLifecycleBench.fail("playing capture did not match the delivered frame") }
        core.pause()
        print("frame capture playing: shown=\(shownAtCommand ?? -1), delivered=\(delivered), copied=\(copied[1].1)")
    }

    private func benchSequentialScrub(_ url: URL, replacement: URL?) async {
        await benchOpenPicture(url)
        guard await benchWait({ core.index?.isExact == true && window?.occlusionState.contains(.visible) == true }) else {
            WindowLifecycleBench.fail("sequential scrub needs a visible window and an indexed fixture")
        }
        let slots = max(1, (window?.screen?.maximumFramesPerSecond ?? 60) / 20)
        for frame in 20...(21 + slots) {
            core.seek(toFrame: frame)
            guard await benchWait({ core.displayedFrame == frame && core.cache.hasReadyFrame(frame) }) else {
                WindowLifecycleBench.fail("frame \(frame) did not warm up")
            }
        }
        core.seek(toFrame: 20)
        guard await benchWait({ core.displayedFrame == 20 }) else { WindowLifecycleBench.fail("frame 20 did not decode") }

        var frames: [Int] = []
        windowBench.onBenchSequentialScrubPresented = { frames.append($0) }
        if slots >= 3 { await benchFailedSequentialScrub() }
        let started = CACurrentMediaTime()
        perform([.scrubFrames(slots, ticks: false)], from: .menu, fresh: true)
        guard await benchWait({ videoView.awaitingScrubFrame == nil }), frames == Array(21...(20 + slots)) else {
            WindowLifecycleBench.fail("forward burst presented \(frames), expected \(slots) consecutive frames")
        }
        let elapsed = (CACurrentMediaTime() - started) * 1_000
        let origin = core.position
        guard await benchWait({ core.cache.hasReadyFrame(origin + 1) }) else {
            WindowLifecycleBench.fail("the first reversal frame did not warm up")
        }
        frames.removeAll()
        perform([.scrubFrames(slots, ticks: false)], from: .menu, fresh: true)
        perform([.scrubFrames(-1, ticks: false)], from: .menu, fresh: false)
        guard await benchWait({ videoView.awaitingScrubFrame == nil }), frames == [origin + 1, origin] else {
            WindowLifecycleBench.fail("direction change presented \(frames)")
        }
        let coldOrigin = core.frameCount - 20
        core.cache.removeAll()
        guard !core.cache.hasReadyFrame(coldOrigin + 1) else { WindowLifecycleBench.fail("cold range is already cached") }
        core.seek(toFrame: coldOrigin)
        let coldStep = min(2, slots)
        perform([.scrubFrames(coldStep, ticks: false)], from: .menu, fresh: true)
        guard core.position == coldOrigin + coldStep, videoView.awaitingScrubFrame == nil else {
            WindowLifecycleBench.fail("a cache miss did not jump by the full input distance")
        }
        print(String(format: "sequential-scrub: %d consecutive presentations in %.1f ms. Reversal %d → %d. Cold jump %d → %d.",
                     slots, elapsed, origin + 1, origin, coldOrigin, core.position))
        windowBench.onBenchSequentialScrubPresented = nil
        if slots >= 3 { await benchCancelledSequentialScrub(replacement: replacement) }
    }

    private func benchPendingSequentialScrub(beforeInput: () -> Void = {}) async -> (Bool) -> Void {
        core.seek(toFrame: 20)
        guard await benchWait({ core.displayedFrame == 20 && core.cache.hasReadyFrame(21) }) else {
            WindowLifecycleBench.fail("sequential scrub could not warm frame 21")
        }
        var reply: ((Bool) -> Void)?
        videoView.interceptBenchScrubPresentation = { reply = $0 }
        defer { videoView.interceptBenchScrubPresentation = nil }
        beforeInput()
        perform([.scrubFrames(3, ticks: false)], from: .menu, fresh: true)
        guard core.position == 21, videoView.awaitingScrubFrame == 21, let reply else {
            WindowLifecycleBench.fail("frame 21 was not awaiting presentation")
        }
        return reply
    }

    private func benchFailedSequentialScrub() async {
        var presented: [Int] = []
        let reply = await benchPendingSequentialScrub {
            videoView.onBenchFramePresented = { presented.append($0) }
        }
        defer { videoView.onBenchFramePresented = nil }
        reply(false)
        guard core.position == 23, videoView.awaitingScrubFrame == nil else {
            WindowLifecycleBench.fail("failed presentation of 21 landed on \(core.position), expected 23")
        }
        guard await benchWait({ presented.contains(23) }), !presented.contains(21), !presented.contains(22) else {
            WindowLifecycleBench.fail("failed presentation drew \(presented), expected only the target")
        }
        print("sequential-scrub failed presentation: applied 21, landed \(core.position), drawn \(presented)")
        core.seek(toFrame: 20)
        guard await benchWait({ core.displayedFrame == 20 }) else { WindowLifecycleBench.fail("could not reset origin") }
    }

    private func benchCancelledSequentialScrub(replacement: URL?) async {
        let lostFocus = await benchPendingSequentialScrub()
        windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: window))
        lostFocus(false)
        guard core.position == 21, videoView.awaitingScrubFrame == nil else {
            WindowLifecycleBench.fail("late response moved the playhead after loss of focus")
        }
        let newer = await benchPendingSequentialScrub()
        lostFocus(false)
        guard core.position == 21, videoView.awaitingScrubFrame == 21 else {
            WindowLifecycleBench.fail("an old reply disturbed a newer request for the same frame")
        }
        newer(false)
        guard core.position == 23, videoView.awaitingScrubFrame == nil else {
            WindowLifecycleBench.fail("the newer request did not retain its remaining distance")
        }

        let showedHome = await benchPendingSequentialScrub()
        showHome()
        showedHome(false)
        guard core.position == 21, videoView.awaitingScrubFrame == nil else {
            WindowLifecycleBench.fail("late response moved the playhead in Home")
        }
        hideHome()

        let sought = await benchPendingSequentialScrub()
        runInput(.seek(3, .exact), from: .menu)
        let target = core.position
        sought(false)
        guard target != 21, core.position == target, videoView.awaitingScrubFrame == nil else {
            WindowLifecycleBench.fail("late response moved the playhead after another seek")
        }

        let reversed = await benchPendingSequentialScrub()
        perform([.scrubFrames(-1, ticks: false)], from: .menu, fresh: false)
        reversed(false)
        guard core.position == 20, videoView.awaitingScrubFrame == nil else {
            WindowLifecycleBench.fail("failure after reversal kept the previous forward distance")
        }
        print("sequential-scrub cancellation: focus, Home, seek and reversal passed")

        if let replacement {
            let changedFile = await benchPendingSequentialScrub()
            let previous = core.url
            let previousTime = core.currentSeconds
            await benchOpenPicture(replacement)
            let landing = core.position
            changedFile(false)
            guard let previous, let remembered = resumeStore.entry(for: previous)?.position,
                  abs(remembered - previousTime) < 0.000_001, core.position == landing, videoView.awaitingScrubFrame == nil else {
                WindowLifecycleBench.fail("stale response changed the position of the previous or new file")
            }
            print("sequential-scrub cancellation: replacement file passed")
        }
    }

    private func benchPrecisionScroll(_ url: URL) async {
        await benchOpenPicture(url)
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()
        NSApp.activate()
        guard await benchWait({ core.index?.isExact == true && window?.occlusionState.contains(.visible) == true }),
              let info = core.info, core.frameCount > 265 else {
            let visible = window?.occlusionState.contains(.visible) == true
            WindowLifecycleBench.fail("Precision Scroll setup: visible=\(visible), index=\(core.indexStatus), frames=\(core.frameCount)")
        }
        let origin = 20
        for frame in origin...265 where !core.cache.hasReadyFrame(frame) {
            core.seek(toFrame: frame)
            guard await benchWait({ core.cache.hasReadyFrame(frame) }) else {
                WindowLifecycleBench.fail("could not warm frame \(frame)")
            }
        }

        var config = core.config
        config.scrub.accelerate = false
        config.scrub.precisionMode = .fps
        config.scrub.precisionMsPerNotch = 100
        let router = GestureRouter(inputMap: inputMap, scrubSettings: config.scrub)
        router.scrubber.videoFPS = info.frameRate
        router.wheelEventsPerNotch = GestureRouter.precisionEventsPerNotch
        let clock = ContinuousClock()
        var lostDistance = false
        for (rate, sequential) in [(120, false), (120, true), (36, true)] {
            router.resetScroll()
            config.scrub.sequential = sequential
            core.apply(config)
            core.seek(toFrame: origin)
            guard await benchWait({ core.displayedFrame == origin }) else { WindowLifecycleBench.fail("could not reset origin") }
            let start = clock.now
            var input = 0, cold = 0, presented = 0
            windowBench.onBenchSequentialScrubPresented = { _ in presented += 1 }
            print("precision-scroll: start \(rate) events/s sequential=\(sequential)")
            fflush(nil)
            for event in 0..<(2 * rate) {
                try? await clock.sleep(until: start + .seconds(Double(event) / Double(rate)))
                let sample = ScrollSample(deltaX: 0, deltaY: -1, precise: false, momentum: false,
                                          began: event == 0, time: Double(event) / Double(rate),
                                          modifiers: [], rightButton: false)
                let actions = router.route(sample)
                for case let .scrubFrames(frames, _) in actions {
                    input += frames
                    if !core.cache.hasReadyFrame(core.position + frames.signum()) { cold += 1 }
                }
                perform(actions, from: .mouse, fresh: event == 0)
            }
            guard await benchWait({ videoView.awaitingScrubFrame == nil && core.displayedFrame == core.position }) else {
                WindowLifecycleBench.fail("Precision Scroll did not settle")
            }
            let moved = core.position - origin
            print("precision-scroll: requested=\(input) moved=\(moved) cold=\(cold) sequentialPresentations=\(presented)")
            fflush(nil)
            lostDistance = lostDistance || moved != input
        }
        windowBench.onBenchSequentialScrubPresented = nil
        if lostDistance { WindowLifecycleBench.fail("Precision Scroll lost input distance") }
    }

    private func benchViewingCursor(_ url: URL) async -> String? {
        guard let window else { return "missing player window" }
        await benchOpenPicture(url)
        let simulated = CommandLine.arguments.contains("--simulate-cursor")
        if !simulated {
            window.makeKeyAndOrderFront(nil)
            window.orderFrontRegardless()
            NSApp.activate()
            guard await benchWait({ NSApp.isActive && window.isKeyWindow && window.occlusionState.contains(.visible) }) else {
                return "cursor check needs an active and visible player window"
            }
        }
        window.layoutIfNeeded()
        guard let originalPointer = CGEvent(source: nil)?.location else { return "could not read the cursor position" }
        stopViewingCursorHide()
        if simulated { windowBench.benchPointer = (.zero, 0) }
        defer {
            windowBench.benchDidHideViewingCursor = nil
            showCursorAfterScrub()
            stopViewingCursorHide()
            if !simulated { CGWarpMouseCursorPosition(originalPointer) }
            windowBench.benchPointer = nil
        }
        var hides = 0
        var hiddenAt: Double?
        windowBench.benchDidHideViewingCursor = {
            hides += 1
            hiddenAt = PlaybackDiagnostics.now()
        }

        func cursorState() -> String {
            let at = window.mouseLocationOutsideOfEventStream
            let hit = window.contentView.flatMap { view in view.superview.flatMap { view.hitTest($0.convert(at, from: nil)) } }
            let front = NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0)
            return "active=\(NSApp.isActive), key=\(window.isKeyWindow), eligible=\(canHideViewingCursor), hit=\(String(describing: hit.map { type(of: $0) })), front=\(front == window.windowNumber), at=\(at), buttons=\(NSEvent.pressedMouseButtons), timer=\(benchCursorTimerPending), hides=\(hides)"
        }

        func movePointer(to point: CGPoint) -> Bool {
            let screen = window.convertPoint(toScreen: point)
            let quartz = CGPoint(x: screen.x, y: CGDisplayBounds(CGMainDisplayID()).height - screen.y)
            if simulated { windowBench.benchPointer = (point, 0) }
            guard simulated || CGWarpMouseCursorPosition(quartz) == .success,
                  let event = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [],
                      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                      context: nil, eventNumber: 0, clickCount: 0, pressure: 0) else { return false }
            window.sendEvent(event)
            return true
        }

        let picture = videoView.convert(CGPoint(x: videoView.bounds.midX, y: videoView.bounds.height * 2 / 3), to: nil)
        for offset in [-16.0, -8.0, 0.0, 8.0, 16.0] {
            let point = CGPoint(x: picture.x + offset, y: picture.y)
            guard movePointer(to: point) else { return "could not move the cursor over the video" }
            try? await Task.sleep(for: .milliseconds(400))
            guard hides == 0 else { return "the viewing cursor hid during repeated movement" }
        }
        let lastMotion = PlaybackDiagnostics.now()
        guard movePointer(to: picture) else { return "could not move the cursor over the video" }
        guard await benchWait({ hides == 1 }), let idleTime = hiddenAt.map({ $0 - lastMotion }) else {
            return "cursor after movement: \(cursorState())"
        }
        guard idleTime >= 1.5 else { return "the viewing cursor hid less than 1.5 seconds after the last movement" }
        print(String(format: "viewing cursor hid %.2f seconds after the final movement", idleTime))

        guard let control = seekBar.transport.keyboardButtons.first else { return "missing playback controls" }
        let timeline = control.convert(CGPoint(x: control.bounds.midX, y: control.bounds.midY), to: nil)
        guard movePointer(to: timeline) else { return "could not move the cursor to the timeline" }
        try? await Task.sleep(for: .seconds(2))
        guard hides == 1, !viewingCursorHidden else { return "the cursor hid over the timeline" }

        core.play()
        guard movePointer(to: picture), await benchWait({ hides == 2 }), !core.isPaused else {
            return "cursor during playback: \(cursorState()), paused=\(core.isPaused)"
        }
        func button(_ type: NSEvent.EventType) -> Bool {
            if simulated { windowBench.benchPointer = (picture, type == .leftMouseDown ? 1 : 0) }
            guard let event = NSEvent.mouseEvent(with: type, location: picture, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) else { return false }
            window.sendEvent(event)
            return true
        }
        for paused in [true, false] {
            if paused { core.pause() } else { core.play() }
            guard button(.leftMouseDown) else { return "could not press over the picture" }
            try? await Task.sleep(for: .milliseconds(1750))
            guard !viewingCursorHidden else { return "cursor hid while the button was held" }
            let released = PlaybackDiagnostics.now()
            guard button(.leftMouseUp) else { return "could not release over the picture" }
            guard await benchWait({ viewingCursorHidden }) else {
                return "release while paused=\(paused): \(cursorState())"
            }
            guard let hiddenAt, hiddenAt - released >= 1.5 else { return "cursor hid too early after release" }

            setShortcutHelp(open: true)
            guard !viewingCursorHidden else { return "cursor remained hidden over shortcut help" }
            setShortcutHelp(open: false)
            guard await benchWait({ viewingCursorHidden }) else { return "cursor stayed visible after closing help" }
        }
        let hidesBeforeHome = hides
        hideCursorForScrub()
        guard cursorHiddenForScrub, movePointer(to: picture), !cursorHiddenForScrub else {
            return "scrubbing did not hide the cursor until pointer movement"
        }
        showHome()
        try? await Task.sleep(for: .seconds(2))
        guard hides == hidesBeforeHome else { return "the cursor hid after entering Home" }
        print("paused and playing cursor autohide, timeline, scrub cursor release and Home cancellation passed")
        return nil
    }

    private func benchHomeReturn(_ bench: WindowLifecycleBench) async {
        for round in 0..<3 {
            var order = round == 1 ? Array(bench.urls.reversed()) : bench.urls
            if round == 0, bench.immediateHome, bench.delay == 0 { order = [bench.urls[0]] }
            var expectedHeights: [URL: Int] = [:]
            for (index, url) in order.enumerated() {
                await benchOpenPicture(url)
                videoView.geometry = DisplayGeometry(crop: .init(x: 0, y: 0.16, width: 1, height: 0.68),
                                                      pixelAspect: 0.6 + Double(index + round) * 0.09)
                expectedHeights[url] = benchThumbnailHeight()
            }
            let url = order[order.count - 1], expectedHeight = expectedHeights[url]
            var cardAt: Double?
            windowBench.benchRecentPicture = { id, image in
                if id == "recent:" + url.path, image.height == expectedHeight, cardAt == nil {
                    cardAt = PlaybackDiagnostics.now()
                }
            }
            let listings = homeSource?.benchRecentListings ?? 0
            let cpu = StartupTrace.threadCPU()
            let start = PlaybackDiagnostics.now()
            let playerFrame = window?.frame
            benchPressClose()
            let closed = PlaybackDiagnostics.now()
            let closeCPU = StartupTrace.threadCPU() - cpu
            await Task.yield()
            guard showsHome, let window, let home, !home.isHidden else { WindowLifecycleBench.fail("Home did not appear") }
            let resumed = PlaybackDiagnostics.now()
            window.displayIfNeeded()
            let visible = (PlaybackDiagnostics.now() - start) * 1000
            let input = window.firstResponder === home.browser
            guard window.frame == playerFrame, window.toolbar === home.browser.nsToolbar, window.toolbar?.isVisible == true else {
                WindowLifecycleBench.fail("return changed the outer frame or lost the Home toolbar")
            }
            if round == 0, let toolbar = window.toolbar,
               let expected = toolbar.delegate?.toolbarDefaultItemIdentifiers?(toolbar),
               toolbar.items.map(\.itemIdentifier) != expected {
                WindowLifecycleBench.fail("first Home toolbar has missing, duplicated or misplaced controls")
            }
            let updated = await benchWait { cardAt != nil }
            let card = cardAt.map { ($0 - start) * 1000 } ?? -1
            let peak = bench.work.withLock { $0.peakPending }
            print(String(format: "home round=%d visible_ms=%.1f main_cpu_ms=%.1f card_ms=%.1f input=%@ peak_pending=%d rss_mib=%d close_ms=%.1f queue_ms=%.1f draw_ms=%.1f",
                round + 1, visible, closeCPU, card, String(input), peak, WindowLifecycleBench.rssMiB(),
                (closed - start) * 1000, (resumed - closed) * 1000, visible - (resumed - start) * 1000))
            if round == 0, let limit = bench.firstHomeLimit, visible > limit {
                WindowLifecycleBench.fail("first Home exceeded the requested \(limit) ms display budget")
            }
            guard updated, input, let listCount = homeSource?.benchRecentListings, listCount <= listings + 1 else {
                WindowLifecycleBench.fail("Home did not accept focus and update the visible card through its existing listing")
            }
            if bench.delay > 0, visible >= bench.delay * 1000 || peak > 2 {
                WindowLifecycleBench.fail("Home waited for the delayed write or retained too many pictures")
            }
            if bench.delay > 0 {
                let previous = order[order.count - 2], expected = expectedHeights[previous], store = thumbnails
                let previousSaved = await Task.detached(priority: .utility) { store.image(for: previous)?.height == expected }.value
                guard previousSaved else { WindowLifecycleBench.fail("the previous distinct video's thumbnail was lost") }
            }
        }
        if bench.delay > 0 { await benchReopenDuringWrite(bench) }
        await benchHomeFolderReturn(bench.urls[0])
    }

    private func benchHomeFolderReturn(_ fixture: URL, checkInfoPanel: Bool = false) async {
        let url = fixture.resolvingSymlinksInPath()
        guard let home, let window else { WindowLifecycleBench.fail("missing Home or player window") }
        let folder = folder(of: url)
        let tab = FileTabSession.Tab(id: UUID(), folder: folder, selection: url.path, anchor: nil)
        let places = FileTabSession.Tab(id: UUID(), folder: nil, selection: nil, anchor: nil)
        benchPresentHome(restoring: FileTabSession(tabs: [places, tab], selectedID: tab.id))
        open(url, homeFolder: folder, homeFileTabID: tab.id)
        guard await benchWait({ self.core.url == url && self.videoView.displayedImage != nil }) else {
            WindowLifecycleBench.fail("could not open the clip from its file tab")
        }
        if checkInfoPanel {
            guard statsPanel.isShown else { WindowLifecycleBench.fail("Stats panel did not appear over the video") }
            showHome()
            guard home.browser.location == .folder(folder), showsHome else { WindowLifecycleBench.fail("File View did not appear") }
            guard !statsPanel.isShown else { WindowLifecycleBench.fail("Stats panel remained visible in File View") }
            guard returnFromHome(), statsPanel.isShown else { WindowLifecycleBench.fail("Stats panel did not return with the video") }
            print("Stats panel hides in File View and returns with the video")
            return
        }
        var playerFrame = window.frame
        playerFrame.size.width = 512
        window.setFrame(playerFrame, display: false)
        guard window.frame == playerFrame, home.isSidebarVisible else {
            WindowLifecycleBench.fail("could not prepare a narrow window with the sidebar shown")
        }
        showHome()
        window.layoutIfNeeded()
        guard home.selectedFileTabID == tab.id, home.browser.location == .folder(folder),
              home.browser.selection == url.path, window.frame == playerFrame,
              window.firstResponder === home.browser, window.toolbar === home.browser.nsToolbar else {
            WindowLifecycleBench.fail("Home overlay tab=\(home.selectedFileTabID == tab.id) location=\(home.browser.location == .folder(folder)) selection=\(home.browser.selection == url.path) frame=\(window.frame) expected=\(playerFrame) focus=\(window.firstResponder === home.browser) toolbar=\(window.toolbar === home.browser.nsToolbar)")
        }
        guard returnFromHome() else { WindowLifecycleBench.fail("could not return to the player") }
        window.layoutIfNeeded()
        guard window.frame == playerFrame, window.toolbar == nil, window.firstResponder === videoView else {
            WindowLifecycleBench.fail("returning to the player changed the frame, toolbar or keyboard focus")
        }
        benchPressClose()
        window.layoutIfNeeded()
        guard home.selectedFileTabID == tab.id, home.fileTabSession()?.tabs.map(\.id) == [places.id, tab.id],
              home.browser.location == .folder(folder), home.browser.selection == url.path, window.frame == playerFrame else {
            WindowLifecycleBench.fail("closing the video lost its file tab, selection or outer frame")
        }
        print("home folder tabs, selection, toolbar, outer frame and first responder passed")
        guard ProcessInfo.processInfo.environment["FRAMESCRUB_BENCH_HOME_GRID"] == "1" else { return }
        window.setContentSize(NSSize(width: 1120, height: 720))
        window.layoutIfNeeded()
        let pinned = FileTabSession(tabs: [places, tab], selectedID: tab.id, pinnedIDs: [tab.id])
        benchPresentHome(restoring: pinned)
        guard await benchWait({
            let visible = window.occlusionState.contains(.visible)
            return home.browser.selectedCardPicture != nil && home.browser.selectedEntry?.url == url
                && home.browser.isShowingMetalPosters == visible
        }),
              home.fileTabSession()?.pinsOnly?.selectedID == tab.id,
              let entry = home.browser.selectedEntry, let source = homeSource,
              source.menu(for: entry, in: home.browser.location).contains(where: { $0.id == "contact-sheet" }) else {
            await HighlightsBench.screenshot("grid-failed", window: window)
            WindowLifecycleBench.fail("grid image=\(home.browser.selectedCardPicture != nil) style=\(home.browser.shownStyle) occluded=\(!window.occlusionState.contains(.visible)) metal=\(home.browser.isShowingMetalPosters) pinned=\(home.fileTabSession()?.pinsOnly?.selectedID == tab.id) selected=\(home.browser.selectedEntry?.url == url) visible=\(home.browser.visibleIDs.count) focus=\(window.firstResponder === home.browser)")
        }
        print("home posters mode=\(home.browser.isShowingMetalPosters ? "Metal" : "occluded native fallback")")
        await HighlightsBench.screenshot("home-grid", window: window)
        let initialMode = storyboards.mode
        let batch = home.browser.pilotEntries.filter { source.canShowContactSheet($0, in: home.browser.location) }
        if !window.occlusionState.contains(.visible) { storyboards.update(batch) }
        guard let modes = home.browser.subviews.first(where: { $0.identifier?.rawValue == "home.previews" }) as? NSGlassEffectView,
              let buttons = modes.contentView?.subviews.compactMap({ $0 as? NSButton }),
              buttons.count == HomeStoryboards.Mode.allCases.count, buttons[initialMode.index].isBordered else {
            WindowLifecycleBench.fail("video card switch unavailable")
        }
        for width in [720, 512, 1120] {
            window.setContentSize(NSSize(width: width, height: 720))
            window.layoutIfNeeded()
            try? await Task.sleep(for: .milliseconds(160))
            let shown = !modes.isHiddenOrHasHiddenAncestor && modes.visibleRect.width >= modes.bounds.width - 1
            print("home mode buttons width=\(width) visible=\(shown)")
            guard shown, buttons.allSatisfy({ !$0.isHidden }) else {
                WindowLifecycleBench.fail("unexpected video card switch at width \(width)")
            }
            if width < 1120 { await HighlightsBench.screenshot("home-width-\(width)", window: window) }
        }
        guard let menu = home.browser.subviews.first(where: { $0.identifier?.rawValue == "home.details" })?.menu else {
            WindowLifecycleBench.fail("missing card details")
        }
        let defaults = UserDefaults.standard
        let keys = ["homeGridNames", "homeVideoMetadata", "homeHideDuration"]
        let saved = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) } }
        func chooseDetail(_ title: String) {
            menu.delegate?.menuNeedsUpdate?(menu)
            menu.update()
            guard let item = menu.item(withTitle: title), let action = item.action,
                  NSApp.sendAction(action, to: item.target, from: item) else {
                WindowLifecycleBench.fail("missing card detail option " + title)
            }
        }
        chooseDetail("Hide Names")
        chooseDetail("Hide Metadata")
        if home.browser.showsVideoDuration { chooseDetail("Show Duration and Progress") }
        guard home.browser.names == .off, !home.browser.showsCardData, !home.browser.showsVideoDuration else {
            WindowLifecycleBench.fail("card visibility options")
        }
        window.layoutIfNeeded()
        await HighlightsBench.screenshot("home-clean", window: window)
        chooseDetail("Show Metadata on Hover")
        guard home.browser.videoMetadataOnHover else { WindowLifecycleBench.fail("metadata hover option") }
        chooseDetail("Show Duration and Progress")
        chooseDetail("Always Show Metadata")
        chooseDetail("Automatic")
        print("home card details menu passed")
        storyboards.choose(.posters, persist: false)
        storyboards.stop()
        storyboards.update(batch)
        window.layoutIfNeeded()
        try? await Task.sleep(for: .milliseconds(180))
        await HighlightsBench.screenshot("home-auto", window: window)
        chooseDetail("On Picture")
        window.layoutIfNeeded()
        try? await Task.sleep(for: .milliseconds(180))
        await HighlightsBench.screenshot("home-overlay-Posters", window: window)
        chooseDetail("Automatic")
        let previous = UserDefaults.standard.object(forKey: "homeStoryboardMode")
        defer { UserDefaults.standard.set(previous, forKey: "homeStoryboardMode") }
        for mode in [HomeStoryboards.Mode.cover, .strips, .sheets, .scenes, .cover] {
            let cpu = StartupTrace.threadCPU(), wall = PlaybackDiagnostics.now()
            let button = buttons[mode.index]
            guard let action = button.action, NSApp.sendAction(action, to: button.target, from: button), storyboards.mode == mode else {
                WindowLifecycleBench.fail("video card switch did not choose \(mode)")
            }
            let cost = StartupTrace.threadCPU() - cpu
            if !window.occlusionState.contains(.visible) { storyboards.update(batch) }
            let immediate = storyboards.shownCount
            print("home immediate \(mode) layers=\(immediate)")
            guard await benchWait({ storyboards.shownCount == min(batch.count, 48) && !storyboards.hasPreviewWork }) else {
                WindowLifecycleBench.fail("missing storyboard overlays in \(mode) count=\(storyboards.shownCount)")
            }
            print("home storyboard \(mode) command_cpu=\(cost) ready_ms=\((PlaybackDiagnostics.now() - wall) * 1000)")
            try? await Task.sleep(for: .milliseconds(320))
            await HighlightsBench.screenshot("home-\(mode.rawValue)", window: window)
            chooseDetail("On Picture")
            window.layoutIfNeeded()
            try? await Task.sleep(for: .milliseconds(180))
            await HighlightsBench.screenshot("home-overlay-\(mode.rawValue)", window: window)
            chooseDetail("Automatic")
            if mode == .strips {
                let size = home.browser.cardSize
                home.browser.cardSize = 150
                window.setContentSize(NSSize(width: 1360, height: 720))
                window.layoutIfNeeded()
                if !window.occlusionState.contains(.visible) { storyboards.update(batch) }
                try? await Task.sleep(for: .milliseconds(420))
                await HighlightsBench.screenshot("home-columns", window: window)
                window.setContentSize(NSSize(width: 1680, height: 720))
                window.layoutIfNeeded()
                if !window.occlusionState.contains(.visible) { storyboards.update(batch) }
                try? await Task.sleep(for: .milliseconds(350))
                await HighlightsBench.screenshot("home-three", window: window)
                window.setContentSize(NSSize(width: 1120, height: 720))
                home.browser.cardSize = size
                window.layoutIfNeeded()
                guard immediate == min(batch.count, 48) else { WindowLifecycleBench.fail("empty strips after cached cover") }
            }
        }
        for mode in [HomeStoryboards.Mode.strips, .sheets, .cover] {
            storyboards.choose(mode, persist: false)
            if !window.occlusionState.contains(.visible) { storyboards.update(batch) }
            guard !storyboards.hasPreviewWork, storyboards.shownCount == min(batch.count, 48) else {
                WindowLifecycleBench.fail("warm mode requested more frames in \(mode)")
            }
        }
        print("home warm modes reused all visible frames")
        storyboards.choose(.cinema, persist: false)
        window.layoutIfNeeded()
        guard storyboards.shownCount == 0, home.browser.previewRect(entry.id) != nil else {
            WindowLifecycleBench.fail("cinema failed to return to original pictures")
        }
        try? await Task.sleep(for: .milliseconds(300))
        await HighlightsBench.screenshot("home-Cinema", window: window)
        storyboards.choose(.posters, persist: false)
        storyboards.peek(true)
        window.layoutIfNeeded()
        guard storyboards.shownCount > 0, buttons[HomeStoryboards.Mode.sheets.index].isBordered else { WindowLifecycleBench.fail("Option peek failed") }
        storyboards.peek(false)
        guard storyboards.shownCount == 0 else { WindowLifecycleBench.fail("Option peek stuck") }
        home.browser.onPreviewPointer?(entry.id, 0.15)
        home.browser.onPreviewPointer?(entry.id, 0.65)
        guard await benchWait({ storyboards.shownCount == 1 }) else { WindowLifecycleBench.fail("hover preview missing") }
        home.browser.onPreviewPointer?(entry.id, 0.8)
        try? await Task.sleep(for: .milliseconds(320))
        await HighlightsBench.screenshot("home-Skim", window: window)
        let originalSize = home.browser.cardSize
        for size: CGFloat in [70, 115, 154, 220, 340, 640, 70, 220] {
            let start = StartupTrace.threadCPU()
            home.browser.cardSize = size
            window.layoutIfNeeded()
            let cpu = StartupTrace.threadCPU() - start
            guard let frame = home.browser.previewRect(entry.id) else { WindowLifecycleBench.fail("missing video card") }
            let level = VideoCardScale(frame.size)
            if !window.occlusionState.contains(.visible) { storyboards.update(batch) }
            if size == 70 {
                guard await benchWait({ storyboards.shownCount == 0 && !storyboards.hasPreviewWork }) else {
                    WindowLifecycleBench.fail("preview survived zoom out")
                }
                storyboards.choose(.cover, persist: false)
            }
            if level.allowsMosaic {
                guard await benchWait({ storyboards.shownCount > 0 }) else { WindowLifecycleBench.fail("missing cover") }
            }
            if !level.allowsSkim {
                home.browser.onPreviewPointer?(entry.id, 0.12)
                home.browser.onPreviewPointer?(entry.id, 0.9)
                guard await benchWait({ !storyboards.hasPreviewWork }),
                      level.allowsMosaic || storyboards.shownCount == 0 else { WindowLifecycleBench.fail("small preview work") }
            }
            print("home scale target=\(size) width=\(level.width) cpu=\(cpu)")
            try? await Task.sleep(for: .milliseconds(250))
            await HighlightsBench.screenshot("home-size-\(Int(size))", window: window)
        }
        storyboards.choose(.posters, persist: false)
        home.browser.cardSize = originalSize
        window.layoutIfNeeded()
        home.browser.onPreviewPointer?(entry.id, nil)
        guard storyboards.shownCount == 0 else { WindowLifecycleBench.fail("hover preview stuck") }
        storyboards.choose(initialMode, persist: false)
        guard let rect = home.browser.previewRect(entry.id), let host = window.contentView,
              let doubleClick = NSEvent.mouseEvent(with: .leftMouseUp, location: NSPoint(x: rect.midX, y: rect.midY),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 2, pressure: 0),
              let card = host.hitTest(host.convert(doubleClick.locationInWindow, from: nil)) else {
            WindowLifecycleBench.fail("missing poster hit target")
        }
        card.mouseUp(with: doubleClick)
        guard await benchWait({ core.url == url && core.index?.isExact == true && !showsHome && openingURL == nil }),
              livingGrid?.isHidden != false, sheetReturnTab == nil else {
            WindowLifecycleBench.fail("double click should open the player directly")
        }
        print("home double click opened video directly")
        showHome(tab: .folders)
        guard await benchWait({ home.browser.selectedEntry?.url == url && home.browser.previewRect(entry.id) != nil }),
              let nextRect = home.browser.previewRect(entry.id),
              let optionClick = NSEvent.mouseEvent(with: .leftMouseUp, location: NSPoint(x: nextRect.midX, y: nextRect.midY),
                modifierFlags: .option, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 0),
              let target = host.hitTest(host.convert(optionClick.locationInWindow, from: nil)) else {
            WindowLifecycleBench.fail("missing card after direct playback")
        }
        let start = PlaybackDiagnostics.now()
        target.mouseUp(with: optionClick)
        guard await benchWait({ livingGrid?.isHidden == false }), core.isPaused, core.url == url else {
            WindowLifecycleBench.fail("contact sheet did not open on the selected video")
        }
        let elapsed = (PlaybackDiagnostics.now() - start) * 1000
        if batch.count > 1, let index = batch.firstIndex(where: { $0.url == url }) {
            let direction = index == 0 ? 1 : -1
            stepHomeSheet(direction)
            guard await benchWait({ livingGrid?.isHidden == false && core.url == batch[index + direction].url }) else {
                WindowLifecycleBench.fail("cannot step to adjacent video in sheet")
            }
            stepHomeSheet(-direction)
            guard await benchWait({ livingGrid?.isHidden == false && core.url == url }) else {
                WindowLifecycleBench.fail("cannot step back in sheet")
            }
        }
        guard let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53),
              handleWindowKey(escape), showsHome, home.selectedFileTabID == tab.id, home.browser.selection == url.path,
              window.firstResponder === home.browser else { WindowLifecycleBench.fail("sheet lost its opening card") }
        for action in ["cancel", "hold", "tap"] {
            let now = ProcessInfo.processInfo.systemUptime
            guard let space = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: now, windowNumber: window.windowNumber, context: nil, characters: " ",
                    charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49), handleWindowKey(space) else {
                WindowLifecycleBench.fail("space did not start a preview")
            }
            if action == "hold" {
                guard await benchWait({ gridPeek != nil && showsHome }) else { WindowLifecycleBench.fail("space preview missing") }
            }
            releaseSheetPreview(at: now + (action == "tap" ? 0.1 : 0.4))
            if action == "tap" {
                guard await benchWait({ livingGrid?.isHidden == false }), handleWindowKey(escape) else { WindowLifecycleBench.fail("tap closed sheet") }
            }
            guard showsHome, await benchWait({ home.browser.selection == url.path && window.firstResponder === home.browser })
                else { WindowLifecycleBench.fail("space lost card on \(action)") }
        }
        print(String(format: "home pinned tab, contact sheet and return passed, sheet_ms=%.1f", elapsed))
    }

    private func benchReopenDuringWrite(_ bench: WindowLifecycleBench) async {
        let url = bench.urls[0], next = bench.urls[1]
        await benchOpenPicture(url)
        videoView.geometry = DisplayGeometry(crop: .init(x: 0, y: 0, width: 1, height: 0.50), pixelAspect: 1)
        benchPressClose()
        await benchOpenPicture(url)
        videoView.geometry = DisplayGeometry(crop: .init(x: 0, y: 0, width: 1, height: 0.34), pixelAspect: 1)
        let newestHeight = benchThumbnailHeight()
        var updated = false
        windowBench.benchRecentPicture = { id, picture in
            if id == "recent:" + url.path, picture.height == newestHeight { updated = true }
        }
        benchPressClose()
        guard await benchWait({ updated }) else { WindowLifecycleBench.fail("reopened file's latest thumbnail was lost") }

        await benchOpenPicture(url)
        videoView.geometry = DisplayGeometry(crop: .init(x: 0, y: 0, width: 1, height: 0.27), pixelAspect: 1)
        let hiddenHeight = benchThumbnailHeight()
        var deliveredWhileHidden = false
        windowBench.benchRecentPicture = { [weak self] _, _ in
            if self?.showsHome == false { deliveredWhileHidden = true }
        }
        benchPressClose()
        await benchOpenPicture(next)
        let store = thumbnails
        let deadline = PlaybackDiagnostics.now() + 6
        var saved = false
        repeat {
            saved = await Task.detached(priority: .utility) { store.image(for: url)?.height == hiddenHeight }.value
            if saved { break }
            try? await Task.sleep(for: .milliseconds(50))
        } while PlaybackDiagnostics.now() < deadline
        guard saved, !deliveredWhileHidden, !showsHome, core.url == next else {
            WindowLifecycleBench.fail("leave during write: saved=\(saved), hidden delivery=\(deliveredWhileHidden), Home visible=\(showsHome)")
        }
        print("home same-file reopen and leave-during-write passed")
    }

    private func benchThumbnailHeight() -> Int {
        guard let image = videoView.displayedImage else { WindowLifecycleBench.fail("missing displayed picture") }
        let size = videoView.geometry.displaySize(of: image.extent.size)
        return Int((size.height * min(1, thumbnails.maxSide / max(size.width, size.height))).rounded())
    }

    /// Exercise actual source opens without requiring an external catalog or credentials.
    private func benchLocalCut(_ urls: [URL]) async {
        guard urls.count >= 2, urls[0] != urls[1] else {
            WindowLifecycleBench.fail("local-cut requires two distinct fixture paths")
        }
        let ranges = try? await Task.detached(priority: .utility) {
            try urls.prefix(2).enumerated().map { id, url in
                let cache = try ReadCache(url: url, budgetBytes: 0)
                let version = try VirtualCutMediaVersion.read(from: cache)
                let source = VirtualCutSource(kind: .file, locator: url.path, version: version)
                return VirtualCutRange(id: String(id), source: source, start: 1, end: 5)
            }
        }.value
        guard let ranges else { WindowLifecycleBench.fail("could not fingerprint cut fixtures") }
        let cut = VirtualCut(id: "local", title: "Local cut", revision: "1", ranges: ranges)
        guard let timeline = cut.timeline else { WindowLifecycleBench.fail("invalid local timeline") }
        await benchOpenPicture(urls[0])
        SubjectFocusLifecycleBench.verify(self)
        windowBench.isVirtualCutBench = true
        let endpoint = URL(string: "https://fixture.invalid/catalog")!
        let origin = PluginOrigin(url: endpoint)!
        let catalog = PluginCatalogSource(descriptor: PluginCutCatalog(id: "local", title: "Local", endpoint: endpoint)!,
                                          origin: origin, page: 42)
        var config = globalConfig
        config.cutEditor = false
        config.externalCatalogs = true
        config.pluginStartup = .onDemand
        config.plugins = [PluginEntry(name: "Fixture", url: endpoint)]
        config.pluginOpenAllowed = origin.description
        applyConfig(config)
        restoreBenchCatalog(catalog)
        let request = PluginRequest(page: 42, message: .openOriginalFragment(rangeID: "0"))
        startVirtualCut(cut, timeline: timeline, key: "local", catalog: (catalog.locationID, "local"))
        guard let session = virtualCut, await benchWait({
            session.playback.activeSpan == 0 && core.url == urls[0] && core.displayedFrame != nil
        }) else { WindowLifecycleBench.fail("first cut source did not open") }
        runInput(.cyclePause, from: .menu)
        guard !session.playback.wantsPlayback else { WindowLifecycleBench.fail("cut did not pause") }
        pluginMessage(request, from: origin)
        guard !benchEditorLoaded, seekBar.onEditFragment == nil, virtualCut === session else {
            WindowLifecycleBench.fail("disabled editor intercepted playback")
        }
        config.externalCatalogs = false
        applyConfig(config)
        guard pluginCatalogs.isEmpty, virtualCut === session else {
            WindowLifecycleBench.fail("disabling external catalogs cleared the playing snapshot")
        }
        let before = windowBench.cutBenchOpenStarts
        for i in 0..<20 { seekVirtualCut(to: 4.5 + Double(i) / 20, continuous: true) }
        flushVirtualScrubOpen()
        guard await benchWait({
            session.playback.activeSpan == 1 && session.playback.pending == nil && core.url == urls[1]
                && core.displayedFrame == core.position && core.position == core.index?.frameNumber(forSeconds: 2.45)
        }), windowBench.cutBenchOpenStarts == before + 1 else {
            WindowLifecycleBench.fail("cross-source scrub did not coalesce or land on the final target")
        }
        seekVirtualCut(to: 1, continuous: true)
        await benchOpenPicture(urls[0])
        try? await Task.sleep(for: .milliseconds(100))
        guard virtualCut == nil, session.deferredScrub == nil, session.warm == nil,
              session.openingSource == nil, core.url == urls[0], windowBench.cutBenchOpenStarts == before + 1 else {
            WindowLifecycleBench.fail("obsolete virtual work survived a plain file open")
        }
        print("local-cut: pause, 20 seeks, one source open, exact landing and pending scrub cancellation passed")
#if !FRAMESCRUB_NO_CUT_EDITOR && !FRAMESCRUB_NO_EXTERNAL_CATALOGS
        config.cutEditor = true
        config.externalCatalogs = true
        applyConfig(config)
        restoreBenchCatalog(catalog)
        startVirtualCut(cut, timeline: timeline, key: "local", catalog: (catalog.locationID, "local"))
        guard await benchWait({ virtualCut?.playback.activeSpan == 0 && core.displayedFrame != nil }),
              !benchEditorLoaded else { WindowLifecycleBench.fail("editor loaded during playback") }
        pluginMessage(request, from: PluginOrigin(string: "https://other.invalid")!)
        guard virtualCut != nil else { WindowLifecycleBench.fail("wrong origin opened an original") }
        pluginMessage(request, from: origin)
        guard await benchWait({ benchOriginalReady && virtualCut == nil && core.url == urls[0] }) else {
            WindowLifecycleBench.fail("editor failed to open the original")
        }
        pluginMessage(PluginRequest(page: 42, message: .returnToVirtualCut(revision: nil)), from: origin)
        guard await benchWait({ virtualCut?.playback.activeSpan == 0 && virtualCut?.playback.pending == nil && core.isPaused }) else {
            WindowLifecycleBench.fail("editor failed to return")
        }
        pluginMessage(request, from: origin)
        guard virtualCut == nil else { WindowLifecycleBench.fail("second original was refused") }
        config.cutEditor = false
        applyConfig(config)
        try? await Task.sleep(for: .milliseconds(150))
        guard openingURL == nil, !benchEditorLoaded, seekBar.onEditFragment == nil else {
            WindowLifecycleBench.fail("disabling editing retained an open or editor")
        }
        print("local-cut: disabled playback, lazy editor, origin, return and cancellation passed")
#endif
    }

    private func benchOpenRequests(_ bench: WindowLifecycleBench) async {
        // A path is not a request ID. A late handoff for an identical URL
        // must leave the replacement live, and a completed reader stays usable.
        var ended = 0
        let lifecycle = FileOpenCoordinator(showProgress: { _ in
            WindowLifecycleBench.fail("a synchronous handoff showed progress")
        }, didEnd: { _ in ended += 1 })
        let first = lifecycle.begin(bench.urls[0])
        let second = lifecycle.begin(bench.urls[0])
        guard first.isCancelled, !lifecycle.finish(first), lifecycle.cancellation === second,
              lifecycle.finish(second), lifecycle.url == nil, !second.isCancelled, ended == 2 else {
            WindowLifecycleBench.fail("same-file supersession broke reader ownership")
        }
        var results: [URL: [String]] = [:]
        var latestAt: Double?
        func request(_ url: URL) {
            openBenchFile(url) { outcome in
                let status: String
                switch outcome {
                case .opened: status = "opened"
                case .superseded: status = "superseded"
                case .failed: status = "failed"
                }
                results[url, default: []].append(status)
                if url == bench.urls.last { latestAt = PlaybackDiagnostics.now() }
            }
        }
        request(bench.urls[0])
        guard await benchWait({ bench.work.withLock { $0.started.contains(bench.urls[0]) } }) else {
            WindowLifecycleBench.fail("A did not reach its gate")
        }
        for url in bench.urls.dropFirst().dropLast() { request(url) }
        let latestStart = PlaybackDiagnostics.now()
        request(bench.urls[9])
        if bench.mode == .close { window?.performClose(nil) }
        try? await Task.sleep(for: .milliseconds(600))
        let latestBeforeRelease = latestAt != nil
        let latestStartedBeforeRelease = bench.work.withLock { $0.started.contains(bench.urls[9]) }
        let aCompletedBeforeRelease = results[bench.urls[0]] == ["superseded"]
        bench.gate.signal()
        guard await benchWait({ results.count == 10 && bench.work.withLock { $0.active == 0 } }) else {
            WindowLifecycleBench.fail("open completions were lost")
        }
        let work = bench.work.withLock { $0 }
        let latest = results[bench.urls[9]] ?? []
        let exactlyOnce = results.values.allSatisfy { $0.count == 1 }
        let superseded = results.values.filter { $0 == ["superseded"] }.count
        print(String(format: "open mode=%@ active=%d started=%d metadata_reads=%d cancelled_metadata=%d J=%@ J_ms=%.1f J_before_release=%@ completions=%d superseded=%d exactly_once=%@",
            bench.mode.rawValue, work.peakActive, work.started.count, work.metadataReads, work.cancelledMetadata, latest.joined(separator: ","),
            ((latestAt ?? latestStart) - latestStart) * 1000, String(latestBeforeRelease), results.count, superseded, String(exactlyOnce)))
        guard openingURL == nil, exactlyOnce, aCompletedBeforeRelease, superseded == (bench.mode == .close ? 10 : 9),
              latest == (bench.mode == .close ? ["superseded"] : ["opened"])
        else { WindowLifecycleBench.fail("unexpected open completion") }
        guard work.peakActive <= bench.openLimit, work.cancelledMetadata == 0 else {
            WindowLifecycleBench.fail("an open exceeded the limit or started metadata I/O after cancellation")
        }
        if bench.mode == .open, latestStartedBeforeRelease != (bench.openLimit == 2) {
            WindowLifecycleBench.fail("unexpected scheduling of J while A was gated")
        }
    }

    private func benchSkimSweep() async {
        guard let index = core.index else { WindowLifecycleBench.fail("no index") }
        seekBar.benchVisibleFilm = true
        showTimelineControls(animated: false)
        let origin = core.position
        func send(_ fraction: Double, _ type: NSEvent.EventType) {
            let p = NSPoint(x: 12 + fraction * (seekBar.bounds.width - 24), y: 25)
            let event = NSEvent.mouseEvent(with: type, location: seekBar.convert(p, to: nil),
                modifierFlags: [], timestamp: 0, windowNumber: window!.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 0)!
            if type == .leftMouseDown { seekBar.mouseDown(with: event) }
            else { seekBar.mouseDragged(with: event) }
        }
        for above in [false, true] {
            seekBar.configureSkim(above: above, height: 128, save: false)
            seekBar.setFilmRevealed(true, force: true)
            window?.layoutIfNeeded()
            let start = PlaybackDiagnostics.now()
            send(0.135, .leftMouseDown)
            let first = await benchWait { self.displayedSkim != nil }
            let firstMS = Int((PlaybackDiagnostics.now() - start) * 1000)
            var gaps = 0, pictures = Set<Int>()
            for i in 1...96 {
                send(0.135 + Double(i) * 0.008, .leftMouseDragged)
                window?.layoutIfNeeded()
                if above ? previewView.frame.height < 128 : skimOverlay.isHidden { gaps += 1 }
                try? await Task.sleep(for: .milliseconds(12))
                if let shown = displayedSkim {
                    pictures.insert(index.frameNumber(forSeconds: shown.seconds))
                }
            }
            guard let seconds = seekBar.skimSeconds else { WindowLifecycleBench.fail("lost pointer") }
            let target = index.frameNumber(forSeconds: seconds)
            let settled = await benchWait { self.previewImage != nil && self.hoverOriginal.map {
                index.frameNumber(forSeconds: $0.frameSeconds) == target
            } == true }
            try? await Task.sleep(for: .milliseconds(500))
            print("sweep above=\(above) first=\(first) ms=\(firstMS) gaps=\(gaps) pictures=\(pictures.count) target=\(target) settled=\(settled) film=\(seekBar.benchFilmCoverage) visible=\(window?.occlusionState.contains(.visible) == true) ready=\(seekBar.allowsReadyFilmstripRequests) alpha=\(seekBar.alphaValue) playback=\(core.allowsBackgroundPreview)")
            guard first, settled, gaps == 0 else { WindowLifecycleBench.fail("unstable skim preview") }
            seekBar.cancelSkim()
            guard core.position == origin else { WindowLifecycleBench.fail("skim moved playback") }
        }
    }

    private func benchHover(_ bench: WindowLifecycleBench) async {
        await benchOpenPicture(bench.urls[0])
        guard await benchWait({ self.core.index?.isExact == true }) else { WindowLifecycleBench.fail("exact index did not arrive") }
        let originalPosition = core.position
        let savedPlacement = seekBar.previewAboveFilm, savedHeight = seekBar.previewHeight
        seekBar.setFilmMode(.overview, save: false)
        seekBar.setFilmRevealed(true, force: true)
        window?.layoutIfNeeded()
        if ProcessInfo.processInfo.environment["FRAMESCRUB_RAIL_TEST"] != nil {
            guard let index = core.index else { WindowLifecycleBench.fail("missing index") }
            // Synthetic events do not move the system cursor. Do not schedule a fold
            // from its unrelated location while waiting for the preview decoder.
            let kept = seekBar.keepsControlsForVoiceOver
            let pinned = seekBar.filmPinned
            seekBar.benchVisibleFilm = true
            applyVoiceOver(true)
            if !pinned { seekBar.toggleFilmPin() }
            defer {
                if !pinned { seekBar.toggleFilmPin() }
                seekBar.benchVisibleFilm = false
                applyVoiceOver(kept)
            }
            func send(_ kind: NSEvent.EventType, _ fraction: Double, y: CGFloat) {
                let local = NSPoint(x: 12 + fraction * (seekBar.bounds.width - 24), y: y)
                let event = NSEvent.mouseEvent(with: kind, location: seekBar.convert(local, to: nil),
                    modifierFlags: [], timestamp: 0, windowNumber: window!.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 1, pressure: 0)!
                switch kind {
                case .mouseMoved: seekBar.mouseMoved(with: event)
                case .leftMouseDown: seekBar.mouseDown(with: event)
                case .leftMouseDragged: seekBar.mouseDragged(with: event)
                default: seekBar.mouseUp(with: event)
                }
            }
            core.play()
            guard await benchWait({ !self.core.isPaused && self.core.position != originalPosition }) else {
                WindowLifecycleBench.fail("playback did not advance")
            }
            send(.mouseMoved, 0.135, y: 25)
            let first = seekBar.filmCursorX != nil && seekBar.skimSeconds != nil
            let start = core.position
            let retained = await benchWait {
                self.core.position != start && self.seekBar.skimSeconds != nil && self.previewImage != nil
            }
            print("playing hover before first click=\(first) retained=\(retained)")
            core.pause()
            seekBar.cancelSkim()
            var accurate = true
            for mode in [TimelineFilmMode.overview, .lens] {
                seekBar.setFilmMode(mode, save: false)
                seekBar.setFilmRevealed(true, force: true)
                send(.mouseMoved, 0.135, y: 6)
                guard seekBar.overviewHoverFraction != nil else { WindowLifecycleBench.fail("no rail hover") }
                let target = index.frameNumber(forSeconds: 0.135 * core.durationSeconds)
                guard await benchWait({ self.hoverOriginal?.frameSeconds == index.seconds(forFrame: target)
                    && self.previewImage != nil }) else { WindowLifecycleBench.fail("rail hover missed \(target), received \(String(describing: hoverOriginal?.frameSeconds)), visible=\(seekBar.showsFilmstrip)") }
                for (kind, fraction) in [(NSEvent.EventType.leftMouseDown, 0.135), (.leftMouseDragged, 0.59), (.leftMouseUp, 0.59)] {
                    send(kind, fraction, y: 6)
                    let expected = index.frameNumber(forSeconds: fraction * core.durationSeconds)
                    print("rail \(mode) expected=\(expected) actual=\(core.position)")
                    accurate = accurate && core.position == expected
                }
            }
            guard first, retained, accurate else { WindowLifecycleBench.fail("hover or rail target mismatch") }
            return
        }
        if ProcessInfo.processInfo.environment["FRAMESCRUB_SKIM_SWEEP"] != nil {
            await benchSkimSweep()
            return
        }
        for above in [false, true] {
            seekBar.configureSkim(above: above, height: 128, save: false)
            for fraction in [0.64, 0.87, 0.135] {
                let point = NSPoint(x: 12 + fraction * (seekBar.bounds.width - 24), y: 25)
                let event = NSEvent.mouseEvent(with: .mouseMoved, location: seekBar.convert(point, to: nil),
                    modifierFlags: [], timestamp: 0, windowNumber: window!.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 0, pressure: 0)!
                seekBar.mouseMoved(with: event)
            }
            guard let seconds = seekBar.skimSeconds, let index = core.index else { WindowLifecycleBench.fail("no skim") }
            let target = index.frameNumber(forSeconds: seconds)
            guard await benchWait({ self.previewImage != nil && self.hoverOriginal.map {
                index.frameNumber(forSeconds: $0.frameSeconds) == target
            } == true }) else { WindowLifecycleBench.fail("skim did not resolve the latest indexed frame") }
            window?.layoutIfNeeded()
            guard core.position == originalPosition, skimOverlay.isHidden == above, !previewView.isHidden,
                  above ? previewView.frame.height >= 128 : previewView.frame.height < 128 else {
                WindowLifecycleBench.fail("wrong preview placement, height or playback position")
            }
            print("skim above=\(above) target=\(target) key=\(index.keyframe(atOrBefore: target)) height=\(previewView.frame.height)")
            seekBar.cancelSkim()
            guard skimOverlay.isHidden, previewView.isHidden else { WindowLifecycleBench.fail("stale skim") }
        }
        seekBar.configureSkim(above: savedPlacement, height: savedHeight, save: false)
        let samples = (0..<24).map { 0.03 + Double($0) * 0.039 }
        for label in ["warmup", "identity", "crop-sar"] {
            videoView.geometry = label == "crop-sar"
                ? DisplayGeometry(crop: .init(x: 0.08, y: 0.15, width: 0.84, height: 0.7), pixelAspect: 1.42)
                : .identity
            var ui = DiagnosticSamples(), ready = DiagnosticSamples()
            windowBench.benchPreviewCallback = { ui.add($0) }
            windowBench.benchPreviewReady = { ready.add($0) }
            let decodesBefore = previewProvider?.decodeCount ?? 0
            let cpu = StartupTrace.threadCPU()
            let repeats = label == "warmup" ? 1 : 4
            for _ in 0..<repeats {
                for fraction in samples {
                    hover(fraction)
                    try? await Task.sleep(for: .milliseconds(label == "warmup" ? 80 : 30))
                }
            }
            hover(nil)
            print(String(format: "hover %@ callbacks=%d decodes=%d callback_p95_ms=%.3f ready_p95_ms=%.3f main_cpu_ms=%.1f",
                label, ui.summary().count, (previewProvider?.decodeCount ?? 0) - decodesBefore,
                ui.summary().p95, ready.summary().p95, StartupTrace.threadCPU() - cpu))
        }
        hover(0.58)
        guard await benchWait({ self.hoverOriginal != nil && self.previewImage != nil }), let original = hoverOriginal else {
            WindowLifecycleBench.fail("hover picture did not arrive")
        }
        benchChangeAspect()
        let size = videoView.geometry.displaySize(of: CGSize(width: original.image.width, height: original.image.height))
        let height = Int((CGFloat(original.image.width) * size.height / size.width).rounded())
        guard await benchWait({ self.previewImage?.height == height }) else {
            WindowLifecycleBench.fail("hover picture did not adopt the new geometry")
        }
        renderHoverPicture()
        hover(nil)
        try? await Task.sleep(for: .milliseconds(150))
        guard previewImage == nil, previewView.isHidden else { WindowLifecycleBench.fail("stale hover picture appeared") }
        print("hover geometry change and pointer exit passed")
    }
}
#endif
