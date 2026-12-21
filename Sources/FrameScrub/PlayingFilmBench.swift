import AppKit
import FrameScrubCore

/// Actual PlayerCore + film decoder: uninterrupted initial playback, then cached sample-wheel navigation.
@MainActor enum PlayingFilmBench {
    static func run() -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular); app.finishLaunching()
        let arg = CommandLine.arguments.firstIndex(of: "--fixture")!
        let url = URL(fileURLWithPath: CommandLine.arguments[arg + 1])
        let savedHeight = UserDefaults.standard.object(forKey: "timeline-film-height")
        UserDefaults.standard.set(48, forKey: "timeline-film-height")
        let window = FilmBenchWindow(contentRect: NSRect(x: 100, y: 100, width: 900, height: 200),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.autorecalculatesKeyViewLoop = true
        let bar = SeekBarView(frame: NSRect(x: 0, y: 0, width: 900, height: 124))
        window.contentView!.addSubview(bar)
        window.orderFrontRegardless()
        bar.setFilmMode(.lens, save: false)
        bar.setFilmRevealed(true)
        let checksScrub = CommandLine.arguments.contains("--expect-scrub")
        var config = Config(); config.autoplay = !checksScrub; config.cacheSizeMiB = 400
        if checksScrub { config.hwdec = .no }
        let core = PlayerCore(config: config, enableAudio: false)
        let observer = FilmBenchObserver()
        core.delegate = observer
        try! core.open(url)
        let loader = FilmstripPreviewLoader(url: url, index: core.index!, rotation: 0, width: 320,
            cache: core.readCache, policy: .network, frameCache: core.cache, exactIndexedTimes: true)
        loader.mayRead = {
            bar.allowsVisibleFilmstripRequests && core.allowsBackgroundPreview
        }
        var images: [Double] = []
        let start = ProcessInfo.processInfo.systemUptime
        loader.onImage = { image, seconds in
            precondition(checksScrub || !core.isPaused, "Fixture must fill while still playing")
            bar.setFilmstripImage(image, seconds: seconds)
            images.append(seconds)
            print(String(format: "playing-film-image\t%.3f s\t%.1f ms", seconds,
                (ProcessInfo.processInfo.systemUptime - start) * 1000))
        }
        bar.onFilmstripRequest = { loader.request($0) }
        func refresh() {
            bar.updateTimeline(index: core.index, duration: core.durationSeconds, paused: core.isPaused,
                uprightSize: CGSize(width: 1920, height: 1080), previewSettle: 0.25)
            bar.update(frameCount: core.frameCount, position: core.position, cached: [], loopA: nil, loopB: nil, text: "playing bench")
            loader.resume()
        }
        observer.onChange = { refresh() }
        core.onIndexReady = { loader.updateIndex($0); refresh() }
        refresh()
        if checksScrub {
            bar.onFilmDrag = { time in core.dragFilm(toFrame: core.index!.frameNumber(forSeconds: time)) }
            let dragStart = core.position
            func dragEvent(_ type: NSEvent.EventType, x: CGFloat) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: bar.convert(NSPoint(x: x, y: 24), to: nil),
                    modifierFlags: [.option], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            }
            bar.mouseDown(with: dragEvent(.leftMouseDown, x: 450))
            bar.mouseDragged(with: dragEvent(.leftMouseDragged, x: 430))
            let firstTarget = core.position
            bar.mouseDragged(with: dragEvent(.leftMouseDragged, x: 390))
            let dragDeadline = Date().addingTimeInterval(3)
            while images.isEmpty, Date() < dragDeadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            }
            precondition(firstTarget != dragStart && core.position != firstTarget && bar.isContinuousSeek,
                         "The held drag must move through successive playhead positions")
            precondition(core.allowsBackgroundPreview, "The fixture's foreground frame must resolve during the drag")
            precondition(!images.isEmpty, "The moving filmstrip must receive thumbnails before mouse-up")
            bar.mouseUp(with: dragEvent(.leftMouseUp, x: 390))
            print("drag-thumbnail-check\tpassed: thumbnails delivered during a held drag")
            loader.stop(); core.close(); window.orderOut(nil)
            if let savedHeight { UserDefaults.standard.set(savedHeight, forKey: "timeline-film-height") }
            else { UserDefaults.standard.removeObject(forKey: "timeline-film-height") }
            exit(0)
        }
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            core.tick()
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        let expected = [0.0, 250.0 / 30, 500.0 / 30]
        precondition(!core.isPaused && core.position > 0, "Playback must advance without pausing")
        precondition(expected.allSatisfy { time in images.contains { abs($0 - time) < 1e-9 } },
            "All three visible fixture keyframes must arrive without pause or pointer input")
        precondition(Set(images).count == images.count, "Playing must not repeatedly replace the same thumbnail")
        let cached = images.count
        for (magnification, area) in [(1.0, 0.08), (3.8, 0.75)] {
            bar.configureLens(seconds: 1, focus: area, crop: 0.7, magnification: magnification, density: 2.75, save: false)
            let until = Date().addingTimeInterval(0.3)
            while Date() < until { core.tick(); RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        }
        precondition(Set(images).count == images.count, "Updated samples should reuse every cached timestamp")
        print("lens-cache-check\tpassed: strength and area changed without repeated deliveries")
        bar.modeControl.onSettings?()
        precondition(bar.isInteracting && !bar.isThumbnailInteraction, "Settings must hold reveal without blocking live preview")
        bar.resetFilmstrip()
        let refill = Date().addingTimeInterval(1)
        while images.count < cached + expected.count, Date() < refill {
            core.tick(); RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        precondition(images.count > cached, "The film must fill while its settings dropdown remains open")
        bar.modeControl.onSettings?()
        print("lens-live-preview-check\tpassed: open dropdown allows thumbnail delivery")
        let position = core.position
        bar.setFilmMode(.overview, save: false)
        bar.setFilmMode(.segment, save: false)
        bar.setFilmMode(.lens, save: false)
        precondition(core.position == position && !core.isPaused, "Changing timeline view must not seek or pause")
        let pauseDeadline = Date().addingTimeInterval(0.2)
        while Date() < pauseDeadline { core.tick(); RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        bar.setFilmMode(.segment, save: false)
        // The settings popover schedules an automatic fold when the real cursor is elsewhere.
        bar.setFilmRevealed(true, force: true)
        bar.updateFilmPointer(bar.convert(NSPoint(x: 450, y: 24), to: nil))
        bar.onFilmScrubBegan = { core.pause() }
        bar.onFilmSeek = { time in core.seek(toFrame: core.index!.frameNumber(forSeconds: time)) }
        let before = core.positionSeconds, imageCount = images.count
        let drawn = TimelineFilmLayout(width: 876, height: 48, aspect: 16.0 / 9, duration: core.durationSeconds,
            center: before, secondsPerThumbnail: 1, focusFraction: 0.75, cropStrength: 0.7,
            mode: .segment, magnification: 3.8).cells.compactMap(\.seconds)
        let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: 1, wheel2: 0, wheel3: 0)!
        wheel.location = CGPoint(x: 450, y: NSScreen.screens[0].frame.height - 50)
        bar.scrollWheel(with: NSEvent(cgEvent: wheel)!)
        print("sample wheel: visible=\(bar.showsFilmstrip) before=\(before) after=\(core.positionSeconds) paused=\(core.isPaused)")
        precondition(core.isPaused && core.positionSeconds < before)
        precondition(drawn.contains { abs($0 - core.positionSeconds) < 1.0 / 30 }, "Wheel must choose a sample already on the film")
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        precondition(!bar.isAnimatingFilm, "Wheel motion must finish without an idle timer")
        precondition(images.count == imageCount, "Wheel browsing existing pictures must not regenerate thumbnails")
        print("sample-wheel-check\tpassed: displayed sample selected, paused, cached, transition stopped")
        print("playing-film-check\tpassed: playing, advancing samples, all keyframes, no input, 250 ms batch dwell")
        loader.stop(); core.close(); window.orderOut(nil)
        if let savedHeight { UserDefaults.standard.set(savedHeight, forKey: "timeline-film-height") }
        else { UserDefaults.standard.removeObject(forKey: "timeline-film-height") }
        exit(0)
    }
}

/// A controlled visible surface for scheduler tests even when the desktop is covered by the calling app.
final class FilmBenchWindow: NSWindow {
    override var occlusionState: NSWindow.OcclusionState { [.visible] }
}

private final class FilmBenchObserver: PlayerCoreDelegate {
    var onChange: (() -> Void)?
    func player(_ player: PlayerCore, display frame: DecodedFrame) { onChange?() }
    func playerStateDidChange(_ player: PlayerCore) { onChange?() }
    func player(_ player: PlayerCore, showOSD text: String) {}
}
