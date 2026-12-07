import AppKit
import FrameScrubCore
import HomeScreenModel

/// Exercises both the window's default button and the player's key route across successive failures.
@MainActor enum OpenFailureBench {
    static func run() -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        Task { @MainActor in
            do { try await check() } catch {
                print("open-failure: \(error)")
                exit(EXIT_FAILURE)
            }
            print("open-failure: damaged, missing, network and no-video recovery actions passed")
            exit(EXIT_SUCCESS)
        }
        app.run()
        exit(EXIT_FAILURE)
    }

    private static func check() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let damaged = directory.appendingPathComponent("damaged.mp4")
        try Data(repeating: 0x41, count: 4096).write(to: damaged)
        let config = Config()
        let controller = PlayerWindowController(config: config, inputMap: InputMap(),
            preferences: PreferencesStore(config: config, url: directory.appendingPathComponent("config")),
            folderColors: FolderColors(url: nil), folderSorts: FolderSorts(url: nil),
            unreadable: UnreadableFiles(), resumeStore: ResumeStore(url: directory.appendingPathComponent("resume")))
        controller.showWindow(nil)
        let window = controller.window!
        window.makeKeyAndOrderFront(nil)
        func descendants(_ view: NSView) -> [NSView] {
            view.subviews.flatMap { [$0] + descendants($0) }
        }
        let failure = descendants(window.contentView!).compactMap { $0 as? OpenFailureView }.first!
        var invoked: [String] = []
        failure.onOpen = { invoked.append("Open Another…") }
        failure.onRetry = { invoked.append("Try Again") }
        func checkKeys(for action: String) {
            let defaults = descendants(failure).compactMap { $0 as? NSButton }.filter { $0.keyEquivalent == "\r" }
            precondition(defaults.map(\.title) == [action], "Exactly one default action must match the reason")
            for code: UInt16 in [36, 76] {
                let chars = code == 36 ? "\r" : "\u{3}"
                let event = NSEvent.keyEvent(with: .keyDown, location: .zero,
                    modifierFlags: code == 36 ? [] : [.numericPad], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: chars,
                    charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
                invoked.removeAll()
                window.sendEvent(event)
                precondition(invoked == [action], "Key \(code) should invoke \(action) once")
            }
        }
        for (url, action) in [(damaged, "Open Another…"), (directory.appendingPathComponent("missing.mp4"), "Try Again")] {
            controller.open(url)
            let deadline = ContinuousClock.now + .seconds(6)
            while (failure.isHidden || window.title != url.lastPathComponent), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            precondition(!failure.isHidden && window.title == url.lastPathComponent)
            checkKeys(for: action)
        }
        failure.show(file: "Remote video", failure: OpenFailure(POSIXError(.ENETDOWN)), backTitle: "Back")
        checkKeys(for: "Try Again")
        failure.show(file: "Audio only", failure: OpenFailure(kind: .noVideo, reason: "No video track", detail: ""), backTitle: "Back")
        checkKeys(for: "Open Another…")
        window.orderOut(nil)
    }
}
