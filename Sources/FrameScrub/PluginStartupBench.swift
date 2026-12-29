#if DEBUG
import AppKit
import FrameScrubCore

/// Exercises real slot descriptors and WebKit lifetimes without an app delegate,
/// preferences store, network server or a visible window. The assertions cover
/// admission and teardown synchronously, including a drop during navigation.
@MainActor enum PluginStartupBench {
    static func run() -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do {
                let fixture = try await Task.detached(priority: .utility) {
                    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".html")
                    try Data("<!doctype html><title>Notes</title>".utf8).write(to: url, options: .withoutOverwriting)
                    return url
                }.value
                let result = Result { try verify(fixture) }
                try await Task.detached(priority: .utility) { try FileManager.default.removeItem(at: fixture) }.value
                try result.get()
                print("plugin-startup: hidden, demotion, first reveal, reuse, disable, restore and pinned startup passed")
                exit(EXIT_SUCCESS)
            } catch {
                print("plugin-startup: FAIL \(error)")
                exit(EXIT_FAILURE)
            }
        }
        app.run()
        exit(EXIT_FAILURE)
    }

    private enum Failure: Error { case check(String) }

    private static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure.check(message) }
    }

    private static func verify(_ fixture: URL) throws {
        var config = Config()
        config.plugins = [PluginEntry(name: "Notes", url: fixture), PluginEntry(name: "Stats", url: fixture)]
        var left = SlotSetting.default(for: .left)
        left.contents = [.plugin(name: "Notes"), .plugin(name: "Stats")]
        config.slots[.left] = left

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 720),
                              styleMask: [.titled], backing: .buffered, defer: false)
        defer { window.orderOut(nil) }
        let container = NSView(frame: window.contentLayoutRect)
        window.contentView = container
        let video = NSView(frame: container.bounds)
        container.addSubview(video)
        let slots = SlotsController(container: container, above: video, config: config, playlistView: PlaylistPanelView())
        var created: [Int] = []
        var dropped: [Int] = []
        var writes: [SlotSetting] = []
        slots.configurePage = { created.append($0.token) }
        slots.onPageDropped = { dropped.append($0.token) }
        slots.onPersist = { edge, setting in if edge == .left { writes.append(setting) } }
        slots.start()
        guard let initial = slots.pages.first else { throw Failure.check("no background page") }
        try check(created == [initial.token] && !initial.hasBeenShown && initial.url == fixture, "background startup")
        config.pluginStartup = .onDemand
        slots.configChanged(config)
        try check(slots.pages.isEmpty && dropped == created && writes.isEmpty, "hidden page survived demotion")
        slots.toggle(.left)
        guard let revealed = slots.shownPages.first else { throw Failure.check("first reveal") }
        try check(revealed.hasBeenShown && created.count == 2 && revealed.token != initial.token, "new page identity")
        slots.toggle(.left)
        try check(writes.last == left && !revealed.isShownInSlot, "hidden tab order or visibility")
        let persisted = writes
        for mode in [PluginStartup.background, .onDemand] {
            config.pluginStartup = mode
            slots.configChanged(config)
            try check(slots.pages.count == 1 && slots.pages.first === revealed, "discarded a visited page")
        }
        config.pluginStartup = .disabled
        slots.configChanged(config)
        slots.togglePlugin()
        try check(slots.pages.isEmpty && dropped == created && created.count == 2, "disabled page still active")
        try check(!slots.registerLinkPage(URL(string: "https://example.invalid/")!), "accepted link while disabled")
        config.pluginStartup = .onDemand
        slots.configChanged(config)
        try check(writes == persisted && slots.pages.isEmpty, "mode change rewrote or reopened hidden tabs")
        slots.toggle(.left)
        try check(created.count == 3 && slots.shownPages.first?.token == created.last &&
                  writes.last?.contents == left.contents, "lost configured tabs after re-enable")
        config.pluginStartup = .disabled
        slots.configChanged(config)
        try check(dropped == created && slots.pages.isEmpty, "visible page survived disable")

        config.pluginStartup = .onDemand
        let cold = SlotsController(container: container, above: video, config: config, playlistView: PlaylistPanelView())
        cold.start()
        try check(cold.pages.isEmpty, "on-demand startup created a hidden page")
        config.pluginStartup = .background
        cold.configChanged(config)
        try check(cold.pages.count == 1 && cold.shownPages.isEmpty, "background promotion")
        config.pluginStartup = .disabled
        cold.configChanged(config)
        try check(cold.pages.isEmpty, "background teardown")

        // A saved pinned slot is already revealed when re-enabled, even on demand.
        left.mode = .pinned
        left.shown = true
        config.slots[.left] = left
        let pinned = SlotsController(container: container, above: video, config: config, playlistView: PlaylistPanelView())
        pinned.start()
        try check(pinned.pages.isEmpty, "disabled pinned startup")
        config.pluginStartup = .onDemand
        pinned.configChanged(config)
        try check(pinned.pages.count == 1 && pinned.shownPages.first?.hasBeenShown == true, "restore visible pinned tab")
        config.pluginStartup = .disabled
        pinned.configChanged(config)
        try check(pinned.pages.isEmpty, "pinned teardown")
    }
}
#endif
