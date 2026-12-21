import AppKit
import Darwin
import FrameScrubCore
import HomeScreenKit

/// Measures the standalone transport in the real player and through its actual slot host.
@MainActor enum TransportLayoutBench {
    static func run() -> Never {
        setbuf(stdout, nil)
        guard let fixture = option("--fixture") else {
            print("Use --bench-transport-layout --fixture PATH [--slot-width PT] [--overlays | --mixed] [--shots DIRECTORY]")
            exit(EXIT_FAILURE)
        }
        let url = URL(fileURLWithPath: fixture)
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("transport-layout-\(UUID())")
        try! FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let page = scratch.appendingPathComponent("panel.html")
        try! "<!doctype html><title>Bench panel</title><p>Bench panel</p>".write(to: page, atomically: true, encoding: .utf8)

        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        app.finishLaunching()
        var config = Config()
        config.autoplay = false
        config.volume = 0
        config.ontop = true
        config.preview = true
        config.slotFlash = false
        config.navigationFilmstrip = false
        config.networkMode = .no
        let slotSize = option("--slot-width").flatMap(Int.init) ?? 240
        let overlays = CommandLine.arguments.contains("--overlays")
        let mixed = CommandLine.arguments.contains("--mixed")
        config.plugins = [PluginEntry(name: "Bench panel", url: page)]
        config.slots = [
            .left: SlotSetting(content: .playlist, mode: overlays ? .overlay : .pinned, backdrop: .glass, autoHide: .manual,
                               size: slotSize, shown: false, reveal: .tongue),
            .right: SlotSetting(content: .plugin(name: "Bench panel"), mode: overlays || mixed ? .overlay : .pinned,
                                backdrop: .glass, autoHide: .manual,
                                size: slotSize, shown: false, reveal: .tongue),
        ]
        let state = scratch.appendingPathComponent("state")
        let controller = PlayerWindowController(config: config, inputMap: InputMap(),
            preferences: PreferencesStore(config: config, url: state.appendingPathExtension("conf")),
            folderColors: FolderColors(url: nil), folderSorts: FolderSorts(url: nil),
            unreadable: UnreadableFiles(), resumeStore: ResumeStore(url: state))
        controller.showWindow(nil)
        guard let window = controller.window, let container = window.contentView,
              let bar = container.subviews.compactMap({ $0 as? SeekBarView }).first,
              let video = container.subviews.compactMap({ $0 as? VideoView }).first,
              let preview = container.subviews.compactMap({ $0 as? PreviewView }).first,
              let slider = bar.subviews.first(where: { $0.accessibilityRole() == .slider }),
              let originalPointer = CGEvent(source: nil)?.location else { exit(EXIT_FAILURE) }
        let savedFrame = UserDefaults.standard.object(forKey: "WindowFrame")
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        app.activate()

        Task { @MainActor in
            controller.open(url)
            for _ in 0..<120 where !slider.isAccessibilityEnabled() {
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard slider.isAccessibilityEnabled() else {
                print("transport layout: player did not become ready")
                try? FileManager.default.removeItem(at: scratch)
                exit(EXIT_FAILURE)
            }
            window.level = .floating
            window.makeKeyAndOrderFront(nil)
            bar.setPlaybackControlsVisible(true)
            bar.setFilmRevealed(true, force: true)
            try? await Task.sleep(for: .milliseconds(300))

            var failures = 0
            for panels in 0...2 {
                if panels > 0 {
                    window.setContentSize(NSSize(width: overlays || mixed ? 640 : 1280, height: 440))
                    controller.toggleSlot(panels == 1 ? .left : .right)
                    try? await Task.sleep(for: .milliseconds(300))
                    window.layoutIfNeeded()
                    let shown = checkGeometry(container: container, bar: bar)
                    print("transport after opening panel \(panels) window=\(container.bounds.width) bar=\(bar.bounds.width) \(shown.description)")
                    failures += shown.failures
                }
                for vr in [false, true] {
                    // Enter the same rendering and transport path as an auto-detected stereo source.
                    if vr { controller.vrViewing.choose(.manual(.init(projection: .equirectangular180, stereoLayout: .sideBySide))) }
                    else { controller.vrViewing.choose(.ordinary) }
                    let widths: [CGFloat] = [640, 900, 1280, max(1, window.contentMinSize.width)]
                    for (step, width) in (widths + [1280] + widths + [1280] + widths).enumerated() {
                        let start = threadCPU()
                        window.setContentSize(NSSize(width: width, height: 440))
                        window.layoutIfNeeded()
                        container.layoutSubtreeIfNeeded()
                        let cpu = (threadCPU() - start) * 1000
                        let geometry = checkGeometry(container: container, bar: bar)
                        failures += geometry.failures
                        print(String(format: "transport panels=%d×%d mode=%@ vr=%@ pass=%d request=%.0f window=%.0f video=%.0f appMin=%.0f bar=%.0f transport=%.0f resizeCPU=%.2fms",
                                     panels, slotSize, overlays ? "overlay" : mixed ? "mixed" : "pinned", vr.description, step, width,
                                     container.bounds.width, video.frame.width, window.contentMinSize.width, bar.bounds.width,
                                     bar.transport.bounds.width, cpu) + " " + geometry.description)
                        if step < widths.count {
                            window.center()
                            let inputFailures = await checkInput(window: window, container: container, video: video,
                                                                 bar: bar, preview: preview, slider: slider)
                            failures += inputFailures
                            if let shots = option("--shots"), panels == 2 || width == 1280 {
                                do {
                                    try await saveShot(window: window, directory: shots,
                                        name: "panels-\(panels)-vr-\(vr)-requested-\(Int(width)).png")
                                } catch {
                                    print("transport layout screenshot: \(error)")
                                    failures += 1
                                }
                            }
                        }
                    }
                    if slotSize == 240 || slotSize == 400 {
                        failures += checkOverflowFocus(window: window, bar: bar, vrViewing: controller.vrViewing,
                                                       expectCompact: overlays && panels > 0)
                    }
                }
            }
            CGWarpMouseCursorPosition(originalPointer)
            UserDefaults.standard.set(savedFrame, forKey: "WindowFrame")
            try? FileManager.default.removeItem(at: scratch)
            print("transport layout: \(failures) failed checks")
            exit(failures == 0 ? EXIT_SUCCESS : EXIT_FAILURE)
        }
        app.run()
        exit(EXIT_FAILURE)
    }

    private static func checkGeometry(container: NSView, bar: SeekBarView) -> (failures: Int, description: String) {
        let buttons = bar.transport.keyboardButtons
        let buttonGeometry = buttons.map { button in
            let rect = button.convert(button.bounds, to: container)
            // Probe each edge in addition to the center so the logged area is a pointer target.
            let hitTested = rect.width >= 1 && rect.height >= 1
                && [rect.minX + 0.5, rect.midX, rect.maxX - 0.5].allSatisfy { x in
                    [rect.minY + 0.5, rect.midY, rect.maxY - 0.5].allSatisfy { y in
                        container.hitTest(container.convert(NSPoint(x: x, y: y), to: container.superview)) === button
                    }
                }
            return (button, rect, hitTested)
        }
        let malformed = buttonGeometry.filter { !$0.2 || $0.1.width < 28 || $0.1.height < 28 }.count
        let overlapsMode = !bar.modeControl.isHidden && bar.modeControl.frame.intersects(bar.transport.frame)
        let overlapsFilm = bar.showsFilmstrip && bar.visibleFilmHeight > bar.transport.frame.minY
        let result = buttonGeometry.map { button, rect, hits in
            "\(button.accessibilityLabel() ?? button.title)=\(Int(rect.width))×\(Int(rect.height))\(hits ? "" : "(blocked)")"
        }.joined(separator: " | ")
        return (malformed + (overlapsMode ? 1 : 0) + (overlapsFilm ? 1 : 0), result)
    }

    private static func checkInput(window: NSWindow, container: NSView, video: VideoView, bar: SeekBarView,
                                   preview: PreviewView, slider: NSView) async -> Int {
        guard let first = bar.transport.keyboardButtons.first, first.frame.width > 0 else {
            print("transport input: playback button has no hit area")
            return 1
        }
        bar.setFilmRevealed(true, force: true)
        bar.setPlaybackControlsVisible(true)
        window.layoutIfNeeded()
        let inWindow = first.convert(NSPoint(x: first.bounds.midX, y: first.bounds.midY), to: nil)
        let picture = bar.convert(NSPoint(x: bar.bounds.midX, y: bar.visibleFilmHeight / 2), to: nil)
        func movePointer(to point: NSPoint) async -> Bool {
            let screen = window.convertPoint(toScreen: point)
            let cursor = CGPoint(x: screen.x, y: CGDisplayBounds(CGMainDisplayID()).height - screen.y)
            guard CGWarpMouseCursorPosition(cursor) == .success,
                  let event = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 0, pressure: 0) else { return false }
            try? await Task.sleep(for: .milliseconds(25))
            bar.mouseMoved(with: event)
            return true
        }
        var failures: [String] = []
        if !(await movePointer(to: picture)) { failures.append("could not move the cursor onto the film") }
        for _ in 0..<40 where preview.isHidden && !bar.isInlineFilmLensOpen { try? await Task.sleep(for: .milliseconds(25)) }
        let transport = bar.transport.convert(bar.transport.bounds, to: container)
        if bar.effectiveFilmMode == .lens {
            if !bar.isInlineFilmLensOpen || !preview.isHidden { failures.append("expected inline focus only") }
        } else if preview.isHidden { failures.append("preview did not appear") }
        else {
            window.layoutIfNeeded()
            if preview.frame.intersects(transport) { failures.append("preview overlaps the transport") }
        }
        if slider.convert(slider.bounds, to: container).intersects(transport) { failures.append("time rail overlaps the transport") }
        if !(await movePointer(to: inWindow)) || !bar.isInRevealZone(picture) || !bar.isInRevealZone(inWindow)
            || !bar.showsFilmstrip || !preview.isHidden {
            failures.append("moving from film to transport did not keep the film visible and dismiss its preview")
        }

        let expected = bar.transport.keyboardButtons
        for reverse in [false, true] {
            guard window.makeFirstResponder(video), let tab = NSEvent.keyEvent(with: .keyDown, location: .zero,
                modifierFlags: reverse ? .shift : [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48) else {
                failures.append("could not initialize player focus")
                continue
            }
            var traversed: [NSButton] = []
            for _ in 0..<(expected.count + bar.modeControl.keyboardControls.count + 3) {
                NSApp.sendEvent(tab)
                if window.firstResponder === video { break }
                if let button = window.firstResponder as? NSButton, expected.contains(button) { traversed.append(button) }
            }
            if traversed != (reverse ? Array(expected.reversed()) : expected) {
                failures.append(reverse ? "Shift-Tab order" : "Tab order")
            }
        }

        let accessible = NSAccessibility.unignoredChildren(from: [bar])
        func contains(_ view: NSView, in elements: [Any]) -> Bool {
            elements.contains { item in
                guard let element = item as? NSView else { return false }
                return element === view || contains(view, in: element.accessibilityChildren() ?? [])
            }
        }
        let missing = expected.filter { !contains($0, in: accessible) || !$0.isAccessibilityEnabled() }
        if !missing.isEmpty {
            failures.append("missing accessibility elements: " + missing.map { $0.accessibilityLabel() ?? $0.title }.joined(separator: ", "))
        }
        if !failures.isEmpty { print("transport input at \(container.bounds.width) pt: " + failures.joined(separator: " | ")) }
        return failures.count
    }

    private static func checkOverflowFocus(window: NSWindow, bar: SeekBarView, vrViewing: VRPlaybackSession,
                                           expectCompact: Bool) -> Int {
        let transport = bar.transport
        let moreLabel = "More playback controls"
        let muteLabel = "Mute"
        if !expectCompact {
            if transport.keyboardButtons.contains(where: { $0.accessibilityLabel() == moreLabel }) {
                print("transport overflow: More unexpectedly replaced the full transport at this minimum")
                return 1
            }
            return 0
        }
        window.setContentSize(NSSize(width: 1280, height: 440))
        window.layoutIfNeeded()
        guard let mute = transport.keyboardButtons.first(where: { $0.toolTip == muteLabel }),
              window.makeFirstResponder(mute) else {
            print("transport overflow: could not focus Mute at 1280 pt")
            return 1
        }
        window.setContentSize(NSSize(width: 1, height: 440))
        window.layoutIfNeeded()
        guard let more = transport.keyboardButtons.first(where: { $0.accessibilityLabel() == moreLabel }) else {
            print("transport overflow: More did not appear at the overlay minimum")
            return 1
        }
        var failures: [String] = []
        if window.firstResponder !== more { failures.append("focused Mute did not move to More") }
        if more.accessibilityRole() != .menuButton { failures.append("More is not exposed as a menu button") }
        let menu = transport.makeOverflowMenu()
        let speedTitle = "Playback Speed"
        let speeds = menu.item(withTitle: speedTitle)?.submenu
        if menu.item(withTitle: muteLabel)?.action == nil || menu.item(withTitle: "Volume…")?.action == nil
            || speeds?.items.count != 6
            || menu.item(withTitle: "Enter Full Screen")?.action == nil {
            failures.append("More is missing a secondary transport action")
        }
        func select(_ item: NSMenuItem?) -> Bool {
            guard let item, let action = item.action else { return false }
            return NSApp.sendAction(action, to: item.target, from: item)
        }
        func selectedRate() -> String? {
            transport.makeOverflowMenu().item(withTitle: speedTitle)?.submenu?.items.first(where: { $0.state == .on })?.title
        }
        if !select(speeds?.item(withTitle: "1.5×")) || selectedRate() != "1.5×" {
            failures.append("More did not change playback speed through the menu action")
        }
        if !select(speeds?.item(withTitle: "1×")) || selectedRate() != "1×" {
            failures.append("More did not restore playback speed through the menu action")
        }
        if let options = menu.item(withTitle: "VR Viewing Options")?.submenu {
            options.update()
            let projection = options.items.first { item in
                (item.attributedTitle?.string ?? item.title).hasPrefix("360° ")
            }
            let mode = vrViewing.state.mode
            if !select(projection) || vrViewing.source?.format.projection != .equirectangular360 {
                let titles = options.items.map { $0.attributedTitle?.string ?? $0.title }.joined(separator: ", ")
                failures.append("the VR submenu did not switch the projection to 360° (items: \(titles))")
            }
            vrViewing.choose(mode)
        } else { failures.append("More is missing the VR submenu") }
        window.setContentSize(NSSize(width: 1280, height: 440))
        window.layoutIfNeeded()
        if window.firstResponder !== mute { failures.append("More did not restore focus to Mute") }
        if failures.isEmpty { print("transport overflow: focus transferred and returned, native speed and VR projection actions passed") }
        else { print("transport overflow: " + failures.joined(separator: " | ")) }
        return failures.count
    }

    private static func saveShot(window: NSWindow, directory: String, name: String) async throws {
        let folder = URL(fileURLWithPath: directory, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        window.displayIfNeeded()
        let windowID = String(window.windowNumber)
        let file = folder.appendingPathComponent(name)
        try await Task.detached(priority: .utility) {
            let capture = Process()
            capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            capture.arguments = ["-x", "-o", "-l", windowID, file.path]
            try capture.run()
            capture.waitUntilExit()
            if capture.terminationStatus != 0 { print("Unable to capture \(name)") }
        }.value
    }

    private static func option(_ flag: String) -> String? {
        guard let index = CommandLine.arguments.firstIndex(of: flag),
              CommandLine.arguments.indices.contains(index + 1) else { return nil }
        return CommandLine.arguments[index + 1]
    }

    private static func threadCPU() -> Double {
        let now = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        return Double(now) / 1_000_000_000
    }
}
