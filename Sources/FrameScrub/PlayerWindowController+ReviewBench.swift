import AppKit
import FrameScrubCore
import HomeScreenKit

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
                controller.highlightsUnavailable == nil && (scenario == "01-grid-offscreen" || window.occlusionState.contains(.visible))
            }
            HighlightsBench.require(loaded, "window visible=\(window.occlusionState.contains(.visible)) source=\(controller.highlightsUnavailable ?? "ready")")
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
            case "09-replay": await controller.measureInstantReplay(window: window)
            case "10-atlas": await controller.measureSceneAtlas(window: window)
            case "07-mosaic": await controller.measureCameraMosaic(window: window)
            case "08-activity-cache": await controller.measureActivityReuse()
            case "01-grid-3": await controller.measureLivingGrid(window: window)
            case "01-grid-offscreen": await controller.measureIsolatedGrid()
            case "01-grid-density": await controller.measureGridDensity(window: window)
            case "01-grid-modes": await controller.measureGridMotionModes()
            case "02-pulse-3", "03-map-3", "04-flow-3":
                await controller.measureHighlightsProgram(scenario, window: window)
            case "05-conveyor-2": await controller.measureConveyor(window: window)
            case "06-director-2": await controller.measureDirector(window: window)
            case "06-director-timing": await controller.measureDirectorTiming(window: window)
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
        @MainActor func press(_ key: String, _ code: UInt16, flags: NSEvent.ModifierFlags = [], repeated: Bool = false) {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: HighlightsBench.now, windowNumber: window.windowNumber, context: nil, characters: key,
                charactersIgnoringModifiers: key, isARepeat: repeated, keyCode: code) else { exit(EXIT_FAILURE) }
            // Direct NSWindow delivery bypasses the app's local key monitor.
            if !handleWindowKey(event) { window.sendEvent(event) }
        }
        focusVideo()
        let start = HighlightsBench.now
        let cpu = StartupTrace.threadCPU()
        press("k", 40, flags: .command)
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
        let side = grid.selectedSample.map { max($0.image.width, $0.image.height) } ?? 0
        print("grid moving_side=\(side)")
        if let click = NSEvent.mouseEvent(with: .rightMouseDown, location: grid.convert(NSPoint(x: 80, y: 100), to: nil),
            modifierFlags: [], timestamp: HighlightsBench.now, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 0) {
            window.sendEvent(click)
        }
        press(" ", 49, repeated: true)
        HighlightsBench.require(grid.motion == .posters && grid.simultaneousMovingTiles == 0, "right-click did not stop motion")
        press("d", 2)
        let dense = await HighlightsBench.wait { grid.visibleTileCount > 12 && grid.readyTileCount == grid.visibleTileCount }
        HighlightsBench.require(dense, "dense stills did not fill")
        press("d", 2)
        press(" ", 49)
        HighlightsBench.require(grid.motion == .hover && grid.movingSlots.isEmpty, "hover moved without a pointer")
        grid.updatePointer(NSPoint(x: 80, y: 100))
        let hovered = await HighlightsBench.wait { grid.movingSlots == [0] }
        HighlightsBench.require(hovered, "first tile did not animate on hover")
        grid.updatePointer(NSPoint(x: 320, y: 100))
        HighlightsBench.require(grid.movingSlots.isEmpty, "old hover did not stop")
        let changed = await HighlightsBench.wait { grid.movingSlots == [1] }
        HighlightsBench.require(changed, "hover did not follow pointer")
        grid.updatePointer(nil)
        HighlightsBench.require(grid.movingSlots.isEmpty, "motion continued after exit")
        press(" ", 49)
        HighlightsBench.require(grid.motion == .all, "Space did not restore all previews")
        let initialRange = grid.visibleSourceRange
        for _ in 0..<2 { pointingCommand("seekForward") }
        HighlightsBench.require(grid.visibleSourceRange == initialRange, "roller zoomed too early")
        pointingCommand("seekForward")
        HighlightsBench.require(grid.visibleSourceRange != initialRange, "trackball roller did not zoom")
        let full = await HighlightsBench.wait { grid.simultaneousMovingTiles == 12 }
        HighlightsBench.require(full, "all previews did not animate after zoom (\(grid.benchState))")
        pointingCommand("frameNext")
        HighlightsBench.require(grid.simultaneousMovingTiles == 8, "scroll lost overlapping previews")
        print("grid carried=\(grid.simultaneousMovingTiles)")
        grid.updatePointer(NSPoint(x: 80, y: 100))
        press("2", 19)
        pointingCommand("framePrevious")
        let followed = await HighlightsBench.wait { grid.movingSlots == [0] }
        HighlightsBench.require(followed && grid.motion == .hover, "stationary pointer lost its preview after scroll")
        for _ in 0..<3 { pointingCommand("seekBackward") }
        HighlightsBench.require(grid.visibleSourceRange == initialRange, "trackball roller did not restore range")
        press("1", 18)
        HighlightsBench.require(grid.motion == .posters && grid.movingSlots.isEmpty, "stills shortcut")
        press("3", 20)
        HighlightsBench.require(grid.motion == .all, "all shortcut")
        for _ in 0..<2 { grid.zoomSelected() }
        press("k", 40, flags: .command)
        HighlightsBench.require(grid.isHidden, "Command-K did not close the sheet")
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

    // Explicit test driver for machines without a visible WindowServer surface.
    // The isolated grid gets visibility transitions from the test, never the player.
    private func measureIsolatedGrid() async {
        guard let source = makeHighlightsPreviewSource() else { exit(EXIT_FAILURE) }
        let size = NSRect(x: 0, y: 0, width: 1600, height: 1000)
        let host = NSWindow(contentRect: size, styleMask: [.borderless], backing: .buffered, defer: false)
        let grid = LivingGridView(frame: size)
        host.contentView = grid
        grid.acceptsPointerPreview = false
        grid.setMotion(.posters)
        grid.open(source: source, duration: core.durationSeconds, at: 0)
        await measureGridDensity(window: host, isolated: grid)
        for width in [340, 420, 560, 960] {
            host.setContentSize(NSSize(width: width, height: 640))
            for inset in [0.0, 48.0, 0.0] {
                grid.topClearance = inset
                grid.layoutSubtreeIfNeeded()
                HighlightsBench.require(grid.toolbarVisible, "toolbar width=\(width) inset=\(inset)")
            }
        }
        let initial = grid.visibleSourceRange
        for _ in 0..<2 { grid.handlePointing(.seekForward) }
        HighlightsBench.require(initial == grid.visibleSourceRange, "roller sensitivity")
        grid.handlePointing(.seekForward)
        HighlightsBench.require(initial != grid.visibleSourceRange, "roller zoom")
        let zoomed = grid.visibleSourceRange
        let zoomReady = await HighlightsBench.wait { grid.readyTileCount == grid.visibleTileCount }
        HighlightsBench.require(zoomReady, "zoomed page failed to load")
        let panCPU = StartupTrace.threadCPU()
        grid.handlePointing(.frameNext)
        let cost = StartupTrace.threadCPU() - panCPU
        HighlightsBench.require(grid.visibleSourceRange != zoomed, "ring pan")
        if grid.allowsSmoothScroll {
            let start = grid.scrollOffset
            try? await Task.sleep(for: .milliseconds(48))
            let middle = grid.scrollOffset
            HighlightsBench.require(middle > 0 && middle < start && grid.toolbarVisible, "row did not slide")
            await HighlightsBench.screenshot("grid-slide", window: host)
            let stopped = await HighlightsBench.wait { !grid.scrolling }
            HighlightsBench.require(stopped && grid.scrollOffset == 0, "row did not settle")
            let page = grid.visibleSourceRange
            grid.dragScroll(by: 12)
            let partial = grid.scrollOffset
            grid.dragScroll(by: 8)
            HighlightsBench.require(grid.scrollOffset == partial + 8, "trackpad lost points")
            grid.snapScroll()
            let snapped = await HighlightsBench.wait { !grid.scrolling }
            HighlightsBench.require(snapped && page == grid.visibleSourceRange, "short gesture changed page")
            grid.movePage(-1)
            grid.movePage(1)
            let reversed = await HighlightsBench.wait { !grid.scrolling }
            HighlightsBench.require(reversed && page == grid.visibleSourceRange, "ring reversal")
            print(String(format: "scroll main_cpu_ms=%.3f start=%.1f middle=%.1f", cost, start, middle))
        }
        let full = await HighlightsBench.wait { grid.readyTileCount == grid.visibleTileCount }
        HighlightsBench.require(full, "zoomed grid did not fill")
        await HighlightsBench.screenshot("grid-position", window: host)
        grid.setMotion(.hover)
        grid.updatePointer(NSPoint(x: 80, y: 120))
        grid.handlePointing(.framePrevious)
        let followed = await HighlightsBench.wait { !grid.scrolling && grid.movingSlots == [0] }
        HighlightsBench.require(followed, "hover did not follow a stationary pointer")
        grid.updatePointer(nil)
        grid.setMotion(.posters)
        for _ in 0..<3 { grid.handlePointing(.seekBackward) }
        HighlightsBench.require(initial == grid.visibleSourceRange, "roller reversal")
        await measureGridMotionModes(isolated: grid)
        grid.setMotion(.all)
        let playing = await HighlightsBench.wait { grid.simultaneousMovingTiles > 0 }
        HighlightsBench.require(playing, "play before hide")
        grid.setWorkAllowed(false)
        HighlightsBench.require(grid.simultaneousMovingTiles == 0, "hidden grid still moving")
        grid.setWorkAllowed(true)
        let resumed = await HighlightsBench.wait { grid.simultaneousMovingTiles > 0 }
        HighlightsBench.require(resumed, "grid did not resume")
        grid.close()
        HighlightsBench.require(grid.retainedImageBytes == 0, "cache retained after close")
        print("grid toolbar, roller, looping, visibility and release passed")
    }

    private func measureGridDensity(window: NSWindow, isolated: LivingGridView? = nil) async {
        if isolated == nil {
            window.setContentSize(NSSize(width: 1600, height: 1000))
            prepareLivingGrid()?.setMotion(.posters)
            openLivingGrid()
        }
        window.contentView?.layoutSubtreeIfNeeded()
        guard let grid = isolated ?? livingGrid else { exit(EXIT_FAILURE) }
        let ready = await HighlightsBench.wait(15) { grid.readyTileCount == 12 }
        HighlightsBench.require(ready, "initial posters")
        for visit in 1...6 {
            let start = HighlightsBench.now
            let cpu = StartupTrace.threadCPU()
            let bytes = core.readCache?.stats.bytesFromFile ?? 0
            guard let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: start, windowNumber: window.windowNumber, context: nil, characters: "d",
                charactersIgnoringModifiers: "d", isARepeat: false, keyCode: 2) else { exit(EXIT_FAILURE) }
            if visit <= 2 { _ = grid.handleKey(key) }
            else if let isolated { isolated.handlePointing(.speedHoldDown) }
            else { pointingCommand("speedHoldDown"); pointingCommand("speedHoldUp") }
            window.contentView?.layoutSubtreeIfNeeded()
            HighlightsBench.require(grid.dense == (visit % 2 == 1), "density toggle")
            let cost = StartupTrace.threadCPU() - cpu
            let immediate = grid.readyTileCount
            if visit > 2 { HighlightsBench.require(immediate == grid.visibleTileCount, "rebuilt cached page") }
            let filled = await HighlightsBench.wait(30) { grid.readyTileCount == grid.visibleTileCount }
            HighlightsBench.require(filled, grid.benchState)
            print(String(format: "density visit=%d immediate=%d/%d cpu_ms=%.2f filled_ms=%.2f read=%lld images=%d",
                visit, immediate, grid.visibleTileCount, cost, (HighlightsBench.now - start) * 1000,
                Int64(core.readCache?.stats.bytesFromFile ?? 0) - Int64(bytes), grid.retainedImageBytes))
            if visit == 3, isolated != nil { await HighlightsBench.screenshot("grid-dense", window: window) }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    private func measureGridMotionModes(isolated: LivingGridView? = nil) async {
        if isolated == nil {
            prepareLivingGrid()?.setMotion(.posters)
            openLivingGrid()
        }
        guard let grid = isolated ?? livingGrid else { exit(EXIT_FAILURE) }
        grid.updatePointer(NSPoint(x: 80, y: 100))
        for mode: GridPreviewScheduler.Motion in [.posters, .hover, .all] {
            let beforeBytes = core.readCache?.stats.bytesFromFile ?? 0
            let beforeUpdates = grid.pictureUpdates
            let beforeCPU = StartupTrace.threadCPU()
            let beforeProcess = HighlightsBench.resources
            let before = HighlightsBench.now
            grid.setMotion(mode)
            let ready = await HighlightsBench.wait { grid.readyTileCount >= 12 }
            HighlightsBench.require(ready, "missing posters for \(mode.title) (\(grid.benchState))")
            let wanted = mode == .posters ? 0 : mode == .hover ? 1 : 12
            let began = await HighlightsBench.wait { grid.simultaneousMovingTiles >= wanted }
            HighlightsBench.require(began, "motion mode did not reach \(wanted) tiles (\(grid.benchState))")
            let bytes = grid.retainedImageBytes
            let after = HighlightsBench.now
            if let host = isolated?.window, mode == .all { await HighlightsBench.screenshot("grid-all", window: host) }
            if wanted > 0 {
                try? await Task.sleep(for: .milliseconds(4250))
                let transitions = grid.motionTransitions
                try? await Task.sleep(for: .milliseconds(400))
                HighlightsBench.require(grid.simultaneousMovingTiles == wanted && grid.motionTransitions > transitions,
                                        "preview stopped after four seconds")
                if mode == .hover { grid.updatePointer(nil) }
                else {
                    grid.handlePointing(.speedHoldDown)
                    HighlightsBench.require(grid.dense && grid.movingSlots.isEmpty, "dense view still animated")
                    print("grid borrowed=\(grid.readyTileCount)/\(grid.visibleTileCount)")
                    grid.handlePointing(.speedHoldDown)
                    HighlightsBench.require(!grid.dense && grid.movingSlots.count == wanted, "loop cache not restored")
                    grid.setMotion(.posters)
                }
            }
            HighlightsBench.require(grid.simultaneousMovingTiles == 0, "preview did not stop")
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
            if !pending || !presented {
                print("pulse target=\(target) pending_seen=\(pending) active=\(review.playback.activeSpan ?? -1) "
                    + "waiting=\(review.playback.pending?.location.spanIndex ?? -1) paused=\(core.isPaused) "
                    + "finished=\(review.finished) position=\(core.position) displayed=\(core.displayedFrame ?? -1)")
            }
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
        @MainActor func press(repeats: Bool = false) { pressHighlightsShortcut("C", keyCode: 8, in: window, repeats: repeats) }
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

    private func measureDirectorTiming(window: NSWindow) async {
        guard let entry = core.sourceIdentity, let index = core.index else {
            HighlightsBench.require(false, "missing initial camera and index")
            return
        }
        focusVideo()
        let frame = index.frameNumber(forSeconds: 7.6)
        core.seekReviewFrame(frame)
        let initial = await HighlightsBench.wait { lastFrame?.pts == index.pts(forFrame: frame) }
        HighlightsBench.require(initial, "initial camera picture unavailable")

        for trial in 0..<8 {
            guard let source = core.sourceIdentity, let sourceIndex = core.index else { return }
            // Repeat at the visible time, then move to an unprepared point and repeat there.
            if trial == 4 {
                let moved = sourceIndex.frameNumber(forSeconds: 12.32)
                core.seekReviewFrame(moved)
                let ready = await HighlightsBench.wait { lastFrame?.pts == sourceIndex.pts(forFrame: moved) }
                HighlightsBench.require(ready, "could not change the active camera time")
            }
            let sourceTime = sourceIndex.seconds(forPTS: lastFrame?.pts ?? sourceIndex.zeroPTS)
            let started = HighlightsBench.now
            let cpu = StartupTrace.threadCPU()
            pressHighlightsShortcut("C", keyCode: 8, in: window)
            let commandCPU = StartupTrace.threadCPU() - cpu
            let adopted = await HighlightsBench.wait { core.sourceIdentity != source }
            let adoption = (HighlightsBench.now - started) * 1000
            let presented = await HighlightsBench.wait { highlightsLanding == nil && highlights == nil }
            let presentation = (HighlightsBench.now - started) * 1000
            guard adopted, presented, let alternate = core.sourceIdentity, let alternateIndex = core.index,
                  let picture = lastFrame else {
                HighlightsBench.require(false, "camera switch \(trial + 1) did not present a picture")
                return
            }
            let expected = alternateIndex.frameNumber(before: sourceTime.nextUp)
            let delta = abs(alternateIndex.seconds(forPTS: picture.pts) - sourceTime)
            let nearestDelta = [expected, min(expected + 1, alternateIndex.frameCount - 1)].map {
                abs(alternateIndex.seconds(forFrame: $0) - sourceTime)
            }.min() ?? .infinity
            HighlightsBench.require((alternate == entry) == (trial % 2 == 1) && core.isPaused && delta <= nearestDelta + 1e-9,
                                    "camera switch \(trial + 1) landed at the wrong presentation time")
            print(String(format: "director timing trial=%d command_cpu_ms=%.3f adoption_ms=%.2f presentation_ms=%.2f pts_delta_ms=%.2f",
                         trial + 1, commandCPU, adoption, presentation, delta * 1000))
        }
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

extension PlayerWindowController {
    func measureCameraMosaic(window: NSWindow) async {
        guard let entry = core.sourceIdentity, let index = core.index else { exit(EXIT_FAILURE) }
        let frame = index.frameNumber(forSeconds: 7.6)
        core.seekReviewFrame(frame)
        let settled = await HighlightsBench.wait { core.displayedFrame == frame }
        HighlightsBench.require(settled, "initial mosaic frame")
        focusVideo()
        let start = HighlightsBench.now
        pressHighlightsShortcut("M", keyCode: 46, in: window)
        let paired = await HighlightsBench.wait(15) { cameraMosaic?.selectedSample != nil }
        guard paired, let grid = cameraMosaic else {
            HighlightsBench.require(false, cameraMosaic?.benchState ?? "no paired mosaic")
            return
        }
        let first = HighlightsBench.now - start
        let current = grid.selectedCamera
        let other = 1 - current
        let initialTime = grid.selectedTime
        let ready = await HighlightsBench.wait(12) {
            grid.readyTileCount >= 4 && (grid.motionTransitions > 0 || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        }
        HighlightsBench.require(ready, grid.benchState)
        print(String(format: "mosaic first_ms=%.1f elapsed_ms=%.1f ", first * 1000, (HighlightsBench.now-start)*1000) + grid.benchState)
        await HighlightsBench.screenshot("mosaic", window: window)
        grid.select(camera: other)
        HighlightsBench.require(grid.selectedTime == initialTime && grid.selectedSample != nil, "camera selection changed column")
        grid.setComparing(true)
        await HighlightsBench.screenshot("mosaic-compare", window: window)
        grid.setComparing(false)
        grid.move(by: 1)
        grid.move(by: -1)
        grid.move(by: 1)
        let updated = await HighlightsBench.wait { grid.selectedSample != nil && grid.selectedTime > initialTime }
        HighlightsBench.require(updated, grid.benchState)
        window.setContentSize(NSSize(width: 520, height: 380))
        window.contentView?.layoutSubtreeIfNeeded()
        let narrow = await HighlightsBench.wait { grid.readyTileCount >= 6 }
        HighlightsBench.require(narrow, grid.benchState)
        await HighlightsBench.screenshot("mosaic-small", window: window)
        grid.confirmSelected()
        guard let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\u{1B}",
            charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53) else { exit(EXIT_FAILURE) }
        window.sendEvent(escape)
        let canceled = await HighlightsBench.wait { highlightsLanding == nil && highlights == nil }
        HighlightsBench.require(canceled && cameraMosaic == nil && core.sourceIdentity == entry &&
                                core.position == frame && core.isPaused, "cancel restored wrong source or frame")
        window.setContentSize(NSSize(width: 960, height: 640))
        let cpu = StartupTrace.threadCPU()
        openCameraMosaic()
        window.contentView?.layoutSubtreeIfNeeded()
        print(String(format: "mosaic return_cpu_ms=%.3f", StartupTrace.threadCPU() - cpu))
        guard let second = cameraMosaic, second === grid else { exit(EXIT_FAILURE) }
        second.select(camera: other)
        let loaded = await HighlightsBench.wait(12) { second.selectedSample != nil }
        guard loaded, let selected = second.selectedSample else {
            HighlightsBench.require(false, second.benchState)
            return
        }
        second.confirmSelected()
        let landed = await HighlightsBench.wait(12) {
            self.cameraMosaic == nil && self.highlightsLanding == nil && self.core.sourceIdentity != entry
        }
        HighlightsBench.require(landed && core.isPaused && lastFrame?.pts == selected.pts,
                                "selection did not land on the pictured PTS: \(second.benchState)")
        print("mosaic verified cancellation, short window and alternate PTS \(selected.pts)")
    }
}

extension PlayerWindowController {
    func measureInstantReplay(window: NSWindow) async {
        guard let entry = core.sourceIdentity, let index = core.index else { exit(EXIT_FAILURE) }
        focusVideo()
        @MainActor func press() { pressHighlightsShortcut("R", keyCode: 15, in: window) }
        @MainActor func key(_ code: UInt16, _ characters: String) {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) else { exit(EXIT_FAILURE) }
            window.sendEvent(event)
        }
        @MainActor func restored() -> Bool { highlights == nil && highlightsLanding == nil && core.sourceIdentity == entry }
        let frame = index.frameNumber(forSeconds: 7.6)
        core.pause()
        core.seekReviewFrame(frame)
        let settled = await HighlightsBench.wait { lastFrame?.number == frame && core.displayedFrame == frame }
        HighlightsBench.require(settled, "replay entry picture")
        setActivityVisible(true)
        let start = HighlightsBench.now
        press()
        let playing = await HighlightsBench.wait(12) {
            highlights?.instantReplay == .playing && core.sourceIdentity != entry && !core.isPaused
        }
        HighlightsBench.require(playing, "alternate replay playback")
        let elapsed = HighlightsBench.now - start
        let span = highlights?.review?.plan.spans.first
        HighlightsBench.require(span?.end == index.seconds(forFrame: frame) && (span?.start ?? 0) >= 2.59,
                                "wrong alternate interval")
        let advancing = await HighlightsBench.wait(4) {
            highlights?.instantReplay == .playing && (highlights?.review?.playback.position ?? 0) >= 1.25
                && videoView.shownPicture != nil
        }
        HighlightsBench.require(advancing, "alternate picture did not advance")
        key(49, " ")
        HighlightsBench.require(core.isPaused && highlights?.instantReplay == .playing, "pause replay")
        key(49, " ")
        let restarted = await HighlightsBench.wait { !core.isPaused && highlights?.instantReplay == .playing }
        HighlightsBench.require(restarted, "resume replay")
        await HighlightsBench.screenshot("instant-replay", window: window, picture: videoView.shownPicture.map { ($0, videoView) })
        let returned = await HighlightsBench.wait(12) { restored() }
        HighlightsBench.require(returned && core.isPaused && core.position == frame &&
                                lastFrame?.pts == index.pts(forFrame: frame), "automatic replay return")
        HighlightsBench.require(showsActivity, "replay lost the activity rail")
        setActivityVisible(false)
        press()
        HighlightsBench.require(highlights?.instantReplay == .preparing, "replay request")
        key(53, "\u{1B}")
        let canceled = await HighlightsBench.wait { restored() && !core.isHighlightReview }
        HighlightsBench.require(canceled && core.isPaused && core.position == frame, "cancel during preparation")
        core.play()
        let moved = await HighlightsBench.wait { !core.isPaused && core.displayedFrame != frame }
        HighlightsBench.require(moved, "start playing before replay")
        press()
        let resumed = await HighlightsBench.wait { highlights?.instantReplay == .playing && !core.isPaused }
        HighlightsBench.require(resumed, "playing replay")
        key(53, "\u{1B}")
        let continued = await HighlightsBench.wait { restored() && !core.isPaused }
        HighlightsBench.require(continued, "Esc did not resume playback")
        core.pause()
        let uncovered = index.frameNumber(forSeconds: max(0, core.durationSeconds - 2))
        core.seekReviewFrame(uncovered)
        let ready = await HighlightsBench.wait { lastFrame?.number == uncovered && core.displayedFrame == uncovered }
        HighlightsBench.require(ready, "prepare uncovered replay")
        press()
        let refused = await HighlightsBench.wait { restored() }
        HighlightsBench.require(refused && core.isPaused && core.position == uncovered, "uncovered camera displaced source")
        print(String(format: "replay first_ms=%.1f exact_return=1 canceled=1 resumed=1 uncovered=1", elapsed * 1000))
    }
}
