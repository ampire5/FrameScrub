import AppKit
import FrameScrubCore
import FrameScrubSettings
import HomeChrome
import HomeScreenModel
import SwiftUI

/// Carries a `Command` in a menu item's `representedObject`.
final class CommandBox: NSObject {
    let command: Command
    /// The item's title without the key hint.
    let title: String
    init(_ command: Command, title: String = "") {
        self.command = command
        self.title = title
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSMenuDelegate {
    private var controller: PlayerWindowController?
    private(set) var preferences: PreferencesStore!
    private(set) var gestureBindings: InputPreferences!
    /// The settings window's store, made on the first ⌘,.
    private var settingsStore: FrameScrubSettingsStore?
    private let appIcon = AppIconSwitcher()

    /// View › App Icon…: the Dock icon picker (AppIconSwitcher).
    @MainActor @objc private func showIconPicker(_ sender: Any?) { appIcon.showPicker(preferences: preferences) }
    private var pendingURL: URL?
    /// A link's position, segment and plugin page for `pendingURL`.
    private var pendingTarget: OpenLink.Target?
    /// The original URL event, including its landing options, for secondary-instance handover.
    private var pendingLink: URL?
    /// A link that could not be opened before the window existed.
    private var pendingNotice: String?
    /// True for a launch that handed over to an already running instance (single-instance=yes) and is quitting.
    private var isSecondary = false
    private var handOverObserver: NSObjectProtocol?
    /// Set by a Finder/Dock open: the system activates us on its own schedule, so the window is raised again then.
    private var raiseOnActivate = false
    /// The one queue that writes A-B clips (nil for a secondary launch).
    private var clipQueue: ClipQueue?
    /// Set while a "Quit When Done" is waiting for the clip queue to empty.
    private var terminateWhenIdle = false
    private var flushingUserState = false
    /// The Logitech mouse (nil for a secondary launch, and until the first window is up).
    private var mouseBridge: PointerInputBridge?
    /// The folders' colour (folder-colors.json); nil for a secondary launch, which never opens a file.
    private var folderColors: FolderColors?
    private var folderSorts: FolderSorts?

    private static let openFileNotification = Notification.Name("com.framescrub.open-file")

    private var controlSurface: ControlSurfacePort?
    private var pointingControls: ControlSurfacePort?

    func applicationDidFinishLaunching(_ notification: Notification) {
        StartupTrace.mark("launched")
        let (loadedConfig, configWarnings) = Config.load()
#if DEBUG
#if FRAMESCRUB_NO_DIAGNOSTICS
        let lifecycleBench: WindowLifecycleBench? = nil
#else
        let lifecycleBench = WindowLifecycleBench.fromArguments()
#endif
        let config = lifecycleBench?.config ?? loadedConfig
#else
        let config = loadedConfig
#endif
        if config.singleInstance, let primary = Self.primaryInstance() {
            becomeSecondary(primary)
            return
        }
        // Process-specific so a preview and a release can run alongside each other.
        pointingControls = ControlSurfacePort(name: "local.framescrub.pointing.v1.\(getpid())") { [weak self] request in
            if NSApp.modalWindow == nil { self?.controller?.pointingCommand(request) }
            return [:]
        }
        controlSurface = ControlSurfacePort(name: "local.framescrub.controlSurface") { [weak self] request in
            guard NSApp.modalWindow == nil, let viewer = self?.controller, viewer.window?.attachedSheet == nil else {
                return ["status": "No viewer"]
            }
            return viewer.controlSurfaceReply(request)
        }
        Icons.set = Icons.Set(rawValue: config.iconSet.rawValue) ?? .sf   // before the first icon is made
        NSApp.mainMenu = makeMainMenu()
        let (inputMap, inputWarnings) = InputMap.load(layout: config.keyLayout, profile: config.mouseProfile)
#if DEBUG
        preferences = PreferencesStore(config: config, url: lifecycleBench?.directory.appendingPathComponent("framescrub.conf") ?? Config.fileURL)
#else
        preferences = PreferencesStore(config: config)
#endif
        gestureBindings = InputPreferences(layout: config.keyLayout, profile: config.mouseProfile)
        let folderColors = FolderColors()
        self.folderColors = folderColors
        let folderSorts = FolderSorts()
        self.folderSorts = folderSorts
        let resumeStore: ResumeStore
#if DEBUG
#if FRAMESCRUB_NO_DIAGNOSTICS
        let webBenchOrigin: URL? = nil
        let webBenchState: String? = nil
#else
        let environment = ProcessInfo.processInfo.environment
        let webBenchOrigin = CommandLine.arguments.contains("--bench-web-open")
            ? environment["FRAMESCRUB_WEB_OPEN_BENCH_ORIGIN"].flatMap(URL.init(string:)) : nil
        let webBenchState = webBenchOrigin.flatMap { _ in environment["FRAMESCRUB_WEB_OPEN_BENCH_STATE"] }
#endif
        resumeStore = lifecycleBench.map { ResumeStore(url: $0.directory.appendingPathComponent("resume.json")) }
            ?? webBenchState.map { ResumeStore(url: URL(fileURLWithPath: $0)) } ?? ResumeStore()
#else
        resumeStore = ResumeStore()
#endif
#if DEBUG
        let windowBindings = lifecycleBench?.mode == .trackball ? InputMap() : inputMap
#else
        let windowBindings = inputMap
#endif
        let controller = PlayerWindowController(config: preferences.config, inputMap: windowBindings, preferences: preferences,
                                                folderColors: folderColors, folderSorts: folderSorts,
                                                unreadable: UnreadableFiles(), resumeStore: resumeStore)
#if DEBUG
        if let lifecycleBench {
            controller.lifecycleBench = lifecycleBench
            self.controller = controller
            controller.showWindow(nil)
            controller.window?.level = .floating
            controller.window?.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            controller.window?.center()
            controller.window?.makeKeyAndOrderFront(nil)
            controller.window?.orderFrontRegardless()
            NSApp.activate()
            controller.runWindowLifecycleBench(lifecycleBench)
            return
        }
#endif
        preferences.addObserver { [weak controller] in controller?.applyConfig($0) }
        preferences.addObserver { [weak self] in
            self?.gestureBindings.layout = $0.keyLayout
            self?.gestureBindings.profile = $0.mouseProfile
        }
        preferences.addObserver { [weak self] in self?.appIcon.apply($0.appIcon) }
        appIcon.apply(config.appIcon)
        gestureBindings.addObserver { [weak controller] in controller?.applyInputMap($0) }
        controller.core.makeClipQueue = { [weak self, weak controller] in
            guard let self, let controller else { return nil }
            return clipQueue(for: controller)
        }
        self.controller = controller
        observeHandOver()
        controller.showWindow(nil)
        NSApp.activate()
        DiagnosticsPlugin.shared?.begin(window: controller.window)
        StartupTrace.mark("window shown")
        // The mouse search runs off the launch path: after the window is up (mouse spec §3.2, §8).
        DispatchQueue.main.async { [weak self, weak controller] in
            guard let self, let controller else { return }
            let bridge = PointerInputBridge(config: preferences.config, map: controller.currentInputMap)
            mouseBridge = bridge
            controller.attach(bridge)
        }

#if DEBUG
        if let webBenchOrigin, webBenchState != nil {
            controller.runWebOpenBench(origin: webBenchOrigin)
            return
        }
#endif

        let paths = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") }
        if let link = paths.first.flatMap(URL.init(string:)), link.scheme == "framescrub",
           let target = OpenLink.target(from: link) {
            controller.open(target)   // a link on the command line, as from another program
        } else if let path = paths.first {
            controller.open(URL(filePath: path, directoryHint: .notDirectory))   // a failure stays on screen with its reason
        } else if let target = pendingTarget {
            controller.open(target)
        } else if let url = pendingURL {
            controller.open(url)
        } else {
            controller.showInitialHome()
        }
#if !FRAMESCRUB_NO_DIAGNOSTICS
        ExperimentalToolsPlugin.didOpen(controller)
#endif
        let warnings = configWarnings + inputWarnings + (pendingNotice.map { [$0] } ?? [])
        if !warnings.isEmpty { controller.showMessage(warnings.joined(separator: "\n"), duration: 6) }
    }

    @objc private func togglePluginPanel(_ sender: Any?) {
        controller?.togglePluginPanel()
    }

    /// The standard panel, with which build this is under the name (`BuildInfo`, baked by scripts/make-app.sh).
    @objc private func showAbout(_ sender: Any?) {
        let build = NSAttributedString(string: BuildInfo.line(of: .current), attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: NSColor.secondaryLabelColor,
        ])
        NSApp.orderFrontStandardAboutPanel(options: [.credits: build])
    }

    @objc private func focusPluginPanel(_ sender: Any?) {
        controller?.focusPluginPanel()
    }

    @objc private func toggleSlot(_ sender: NSMenuItem) {
        guard let edge = (sender.representedObject as? String).flatMap(SlotEdge.init(rawValue:)) else { return }
        controller?.toggleSlot(edge)
    }

    @objc private func togglePinOfSlot(_ sender: Any?) { controller?.togglePinOfCurrentSlot() }
    @objc private func cycleBackdropOfSlot(_ sender: Any?) { controller?.cycleBackdropOfCurrentSlot() }
    @objc private func clearSlot(_ sender: Any?) { controller?.clearCurrentSlot() }

    /// View › Slots: each slot by its chord (⌃⌘ and the arrow towards its edge), and what acts on the current slot.
    private func makeSlotsMenu() -> NSMenuItem {
        let item = NSMenuItem(title: "Slots", action: nil, keyEquivalent: "")
        let menu = NSMenu(title: "Slots")
        let edges: [(SlotEdge, String, Int)] = [(.left, "Left Slot", NSLeftArrowFunctionKey),
                                                (.right, "Right Slot", NSRightArrowFunctionKey),
                                                (.bottom, "Bottom Slot", NSDownArrowFunctionKey)]
        for (edge, title, key) in edges {
            let slot = menu.addItem(withTitle: title, action: #selector(toggleSlot(_:)),
                                    keyEquivalent: String(Character(UnicodeScalar(key)!)))
            slot.keyEquivalentModifierMask = [.command, .control]
            slot.representedObject = edge.rawValue
            slot.target = self
        }
        menu.addItem(.separator())
        for (title, action) in [("Pin / Float", #selector(togglePinOfSlot(_:))),
                                ("Next Backdrop", #selector(cycleBackdropOfSlot(_:))),
                                ("Clear Slot", #selector(clearSlot(_:)))] {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        item.submenu = menu
        return item
    }

    /// Finder "Open With", drops on the Dock icon and `framescrub://open?path=` links.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let opened = urls.first else { return }
        // Before anything else, so that the hand-over to the primary instance gets the real path too.
        guard let target = OpenLink.target(from: opened) else {
            let notice = "Cannot open this FrameScrub link."
            if let controller { controller.showMessage(notice, duration: 4) } else if !isSecondary { pendingNotice = notice }
            return
        }
        if isSecondary { Self.postHandOver(path: target.file?.path, link: target.file == nil ? opened : nil); return }
        if let controller {
            controller.open(target)
            // A launch brings the window forward itself (pendingURL). For a running app, macOS may refuse our own
            // activate() while the Finder is still active (it cannot yield to us); the activation LaunchServices
            // grants for the open can land after this event, so the window is raised again when it does.
            if preferences?.config.activateOnOpen == true {
                raiseOnActivate = !NSApp.isActive   // already in front: nothing to wait for
                controller.bringToFront()
                NSApp.activate()
            }
        } else {
            pendingURL = target.file
            pendingTarget = target
            pendingLink = opened
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        // framescrub.conf may have been edited meanwhile (a text editor, icon-mode): its changes apply on switching back.
        if !isSecondary { preferences.reload() }
        guard raiseOnActivate else { return }
        raiseOnActivate = false
        controller?.bringToFront()
    }

    /// Answers a pending `.terminateLater` once; any later call (the idle report and the timeout both come) is a no-op.
    private func replyToTerminate(_ terminate: Bool) {
        guard terminateWhenIdle else { return }
        terminateWhenIdle = false
        if terminate, controller != nil { _ = beginUserStateTermination(NSApp) }
        else { NSApp.reply(toApplicationShouldTerminate: terminate) }
    }

    /// Async persistence must finish before process exit; the main actor continues serving the window.
    private func beginUserStateTermination(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let controller else { return .terminateNow }
        guard !flushingUserState else { return .terminateLater }
        flushingUserState = true
        Task { @MainActor in
            await controller.prepareUserStateForTermination()
            await DiagnosticsPlugin.shared?.finish()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private func clipQueue(for controller: PlayerWindowController) -> ClipQueue {
        if let clipQueue { return clipQueue }
        let clipQueue = ClipQueue()
        clipQueue.onFinished = { [weak self, weak controller, weak clipQueue] job, result in
            switch result {
            case let .success(clip):
                var text = PlayerCore.clipSavedMessage(name: clip.url.lastPathComponent, leadIn: clip.leadIn)
                // A pending "Quit When Done" message would otherwise be replaced for good by this one.
                if self?.terminateWhenIdle == true, let left = clipQueue?.remainingCount, left > 0 {
                    text += "\n" + Self.quittingMessage(left: left)
                    controller?.showMessage(text, duration: 3600)
                } else {
                    controller?.showMessage(text)
                }
                controller?.playHaptic(.done)
            case let .failure(error):
                // The user must see why a clip is missing, so a failure cancels a pending quit.
                self?.replyToTerminate(false)
                controller?.showMessage("Clip failed: \(job.source.lastPathComponent): \(error.localizedDescription)", duration: 5)
                controller?.playHaptic(.error)
            }
        }
        clipQueue.onIdle = { [weak self, weak clipQueue] in
            // The queue can report idle late or twice, so only a really empty queue answers.
            guard let self, clipQueue?.isBusy != true else { return }
            self.replyToTerminate(true)
        }
        self.clipQueue = clipQueue
        return clipQueue
    }

    private static func quittingMessage(left: Int) -> String {
        "Quitting after \(left) \(left == 1 ? "clip" : "clips")…"
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if flushingUserState { return .terminateLater }
        guard let clipQueue, clipQueue.isBusy else { return beginUserStateTermination(sender) }
        let count = clipQueue.waitingCount + 1
        let alert = NSAlert()
        alert.messageText = count == 1 ? "1 clip is still being saved" : "\(count) clips are still being saved"
        alert.addButton(withTitle: "Quit When Done")   // Return
        let now = alert.addButton(withTitle: "Quit Now")
        now.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")           // Esc
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            guard clipQueue.isBusy else { return beginUserStateTermination(sender) }   // finished while the alert was up
            terminateWhenIdle = true
            let left = clipQueue.waitingCount + 1
            controller?.showMessage(Self.quittingMessage(left: left), duration: 3600)
            return .terminateLater
        case .alertSecondButtonReturn:
            // The cancelled worker deletes its `.part` file first; a stalled read must not hold the quit for long.
            terminateWhenIdle = true
            clipQueue.cancelAll()
            guard clipQueue.isBusy else {
                terminateWhenIdle = false
                return beginUserStateTermination(sender)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.replyToTerminate(true) }
            return .terminateLater
        default:
            return .terminateCancel
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let handOverObserver { DistributedNotificationCenter.default().removeObserver(handOverObserver) }
        controller?.shutdown()   // nil for a secondary launch, which never built a controller
        folderColors?.flush()   // a folder save still waiting for its debounced write
        folderSorts?.flush()
    }

    // MARK: Single instance

    /// The different running copy of this app that launched before us and so must keep running, if any.
    private static func primaryInstance() -> NSRunningApplication? {
        func instance(_ app: NSRunningApplication) -> RunningInstance? {
            guard let key = HandOver.instanceKey(bundlePath: app.bundleURL?.path, executablePath: app.executableURL?.path)
            else { return nil }
            return RunningInstance(pid: app.processIdentifier, key: key, launchDate: app.launchDate)
        }
        guard let me = instance(.current) else { return nil }
        let apps = NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }
        let others = apps.compactMap(instance)
        guard let primary = SingleInstance.primary(over: me, among: others) else { return nil }
        return apps.first { $0.processIdentifier == primary.pid }
    }

    /// Passes this launch's file to the running instance and quits without ever building a window.
    private func becomeSecondary(_ primary: NSRunningApplication) {
        isSecondary = true
        // We are the active app; the primary's own activate() may be refused unless we yield.
        NSApp.yieldActivation(to: primary)
        let paths = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") }
        if let link = paths.first.flatMap(URL.init(string:)), link.scheme == "framescrub", OpenLink.target(from: link) != nil {
            Self.postHandOver(path: nil, link: link)
        } else if let path = paths.first {
            Self.postHandOver(path: URL(fileURLWithPath: path).path)
        } else if let link = pendingLink, pendingTarget?.file == nil {
            Self.postHandOver(path: nil, link: link)
        } else if let url = pendingURL {
            Self.postHandOver(path: url.path)
        } else {
            Self.postHandOver(path: nil)   // nothing to open: just bring the running window forward
        }
        // A Finder open event can still arrive after launch; application(_:open:) forwards it while we wait.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { NSApp.terminate(nil) }
    }

    /// Pass a file path or a validated FrameScrub link.
    private static func postHandOver(path: String?, link: URL? = nil) {
        DistributedNotificationCenter.default().postNotificationName(
            openFileNotification, object: nil,
            userInfo: HandOver.userInfo(path: path, link: link, bundle: Bundle.main.bundlePath), deliverImmediately: true)
    }

    private func observeHandOver() {
        handOverObserver = DistributedNotificationCenter.default().addObserver(
            forName: Self.openFileNotification, object: nil, queue: .main
        ) { [weak self] note in
            let forUs = HandOver.isForUs(note.userInfo, ownBundle: Bundle.main.bundlePath)
            let path = note.userInfo?["path"] as? String
            let linkText = note.userInfo?["link"] as? String
            MainActor.assumeIsolated {
                guard let self, !self.isSecondary, let controller = self.controller,
                      forUs else { return }
                // Any process can post this name, so only an absolute path to an existing regular file is opened.
                if let path, path.hasPrefix("/") {
                    let url = URL(fileURLWithPath: path)
                    if (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                        controller.open(url)
                    }
                } else if let link = linkText.flatMap(URL.init(string:)),
                          let target = OpenLink.target(from: link) {
                    // The distributed event still uses the regular-file check for local paths.
                    if let file = target.file {
                        if (try? file.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                            controller.open(target)
                        }
                    } else {
                        controller.open(target)
                    }
                }
                controller.bringToFront()
                NSApp.activate()
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
#if DEBUG
        if controller?.lifecycleBench?.mode == .close { return false }
#endif
        return true
    }

    @objc func openDocument(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.prompt = "Open Video"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        controller?.open(url)
    }

    @objc func openVideoURL(_ sender: Any?) {
        guard let controller, let window = controller.window else { return }
        let alert = NSAlert()
        alert.messageText = "Open Video URL"
        alert.informativeText = "Enter a video page, gallery, or direct HTTP or HTTPS media URL."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
        field.placeholderString = "https://example.com/video.m3u8"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "Open")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak controller] result in
            guard result == .alertFirstButtonReturn else { return }
            let value = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: value), ByteSources.isRemote(url), url.host != nil,
                  url.user == nil, url.password == nil else {
                controller?.showMessage("Enter a valid HTTP or HTTPS URL.", duration: 4)
                return
            }
            controller?.openWebURL(url)
        }
    }

    @objc func webOpenAction(_ sender: Any?) {
        controller?.performWebAction()
    }

    @objc func closeWindow(_ sender: Any?) {
#if DEBUG
        if let controller, controller.lifecycleBench != nil, controller.hasOpenFile {
            controller.closeFile()
            return
        }
#endif
        if let controller, NSApp.keyWindow === controller.window, controller.hasOpenFile {
            controller.closeFile()
        } else {
            (NSApp.keyWindow ?? controller?.window)?.performClose(sender)
        }
    }

    /// ⌘,: the settings window, made on the first call (never at launch).
    @MainActor @objc func showPreferences(_ sender: Any?) {
        showPreferences(page: nil)
    }

    private func showPreferences(page: String?) {
        guard let preferences, let gestureBindings else { return }
        let store = settingsStore ?? makeSettingsStore(preferences)
        let context = SettingsPanelContext(
            inputPreferences: gestureBindings,
            iconChoices: { AppIconSwitcher.choices(current: preferences.config.appIcon) },
            translateKey: { KeyboardLayout.latin(keyCode: $0, shift: $1) },
            menuRows: { Self.menuShortcutRows() },
            openFilmstripSettings: { [weak self] in self?.openFilmstripSettingsFromPreferences() })
        SettingsPanel.show(store: store, context: context, page: page)
    }

    @MainActor private func makeSettingsStore(_ preferences: PreferencesStore) -> FrameScrubSettingsStore {
        let store = FrameScrubSettingsStore(
            preferences: preferences,
            colorLayers: { [weak self] in self?.controller?.colorSnapshot() },
            clearColor: { [weak self] key, level in self?.controller?.clearColor(key, on: level) })
        // The window's wheel row: the player sets the Logitech wheel to the new mode.
        store.onWheelFreeSpinWrite = { [weak self] in self?.controller?.updatePrecisionWheel() }
        store.onPlaybackControlsWrite = { [weak self] shown in self?.controller?.setAlwaysShowPlaybackControls(shown) }
        settingsStore = store
        return store
    }

    private func openFilmstripSettingsFromPreferences() {
        guard let controller, controller.hasOpenFile, !controller.showsHome,
              let window = controller.window else {
            let alert = NSAlert()
            alert.messageText = "Open a video first"
            alert.informativeText = "Filmstrip settings are shown directly on the video's timeline."
            if let settings = NSApp.keyWindow { alert.beginSheetModal(for: settings) }
            return
        }
        SettingsPanel.close()
        window.makeKeyAndOrderFront(nil)
        controller.showFilmstripSettings()
    }

    @MainActor @objc func cleanUpMediaCache(_ sender: Any?) {
        Task { await MediaCacheActions.shared.run(.cleanUp) }
    }
    @MainActor @objc func clearThumbnailCache(_ sender: Any?) {
        Task { await MediaCacheActions.shared.run(.clearImages) }
    }
    @MainActor @objc func clearMediaCache(_ sender: Any?) {
        Task { await MediaCacheActions.shared.run(.clearAll) }
    }

    /// The menus' items with a shortcut, for the Key Bindings page: "⇧⌘O", "Open URL…".
    static func menuShortcutRows() -> [(input: String, title: String)] {
        var rows: [(input: String, title: String)] = []
        func walk(_ menu: NSMenu) {
            for item in menu.items {
                if let submenu = item.submenu { walk(submenu); continue }
                guard !item.keyEquivalent.isEmpty, !item.isSeparatorItem else { continue }
                rows.append((Self.shortcutText(item), item.title))
            }
        }
        NSApp.mainMenu.map(walk)
        return rows
    }
    @objc private func showFileInformation(_ sender: Any?) { controller?.showFileInformation() }
    @objc private func toggleFilmstrip(_ sender: Any?) { controller?.toggleFilmstrip() }
    @objc private func toggleAlwaysShowPlaybackControls(_ sender: Any?) {
        guard let controller else { return }
        controller.setAlwaysShowPlaybackControls(!controller.alwaysShowPlaybackControls)
    }
    @objc private func pinFilmstrip(_ sender: Any?) { controller?.pinFilmstrip() }
    @objc private func toggleMiniFilmstripAutoShow(_ sender: Any?) { controller?.toggleMiniFilmstripAutoShow() }
    @objc private func pinMiniFilmstrip(_ sender: Any?) { controller?.pinMiniFilmstrip() }

    private func addFilmstripCommands(to menu: NSMenu) {
        menu.addItem(withTitle: "Always Show Playback Controls", action: #selector(toggleAlwaysShowPlaybackControls(_:)),
                     keyEquivalent: "").target = self
        let film = menu.addItem(withTitle: "Show Filmstrip", action: #selector(toggleFilmstrip(_:)), keyEquivalent: "l")
        film.target = self
        let pinFilm = menu.addItem(withTitle: "Pin Filmstrip", action: #selector(pinFilmstrip(_:)), keyEquivalent: "L")
        pinFilm.keyEquivalentModifierMask = [.command, .shift]; pinFilm.target = self
        let miniFilm = menu.addItem(withTitle: "Auto-Show Mini Filmstrip", action: #selector(toggleMiniFilmstripAutoShow(_:)), keyEquivalent: "l")
        miniFilm.keyEquivalentModifierMask = [.command, .option]; miniFilm.target = self
        let pinMiniFilm = menu.addItem(withTitle: "Pin Mini Filmstrip", action: #selector(pinMiniFilmstrip(_:)), keyEquivalent: "L")
        pinMiniFilm.keyEquivalentModifierMask = [.command, .option, .shift]; pinMiniFilm.target = self
    }

    static func withFilmstripBenchMenu(for controller: PlayerWindowController, _ run: @MainActor (NSMenu) -> Void) {
        let delegate = AppDelegate()
        delegate.controller = controller
        let menu = NSMenu()
        delegate.addFilmstripCommands(to: menu)
        withExtendedLifetime(delegate) { run(menu) }
    }

    /// A menu item's shortcut as menus show it: modifier glyphs (⌃⌥⇧⌘), then the key.
    private static func shortcutText(_ item: NSMenuItem) -> String {
        let key = item.keyEquivalent
        var flags = item.keyEquivalentModifierMask
        if key.count == 1, key != key.lowercased() { flags.insert(.shift) }   // "O" is ⇧O
        var text = ""
        if flags.contains(.control) { text += "⌃" }
        if flags.contains(.option) { text += "⌥" }
        if flags.contains(.shift) { text += "⇧" }
        if flags.contains(.command) { text += "⌘" }
        let names: [String: String] = [
            "\u{8}": "⌫", "\u{7f}": "⌫", "\r": "↩", " ": "Space", "\u{1b}": "Esc",
            String(UnicodeScalar(NSLeftArrowFunctionKey)!): "←", String(UnicodeScalar(NSRightArrowFunctionKey)!): "→",
            String(UnicodeScalar(NSUpArrowFunctionKey)!): "↑", String(UnicodeScalar(NSDownArrowFunctionKey)!): "↓",
        ]
        return text + (names[key] ?? key.uppercased())
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu.title == "Open Recent" else { return }
        menu.removeAllItems()
        let recent = RecentFiles.existing(NSDocumentController.shared.recentDocumentURLs, hidden: HiddenRecent().paths)
        let pages = RecentVideoPages.items
        for page in pages {
            let item = NSMenuItem(title: page.title, action: #selector(openRecent(_:)), keyEquivalent: "")
            item.representedObject = page
            item.target = self
            menu.addItem(item)
        }
        if !pages.isEmpty, !recent.isEmpty { menu.addItem(.separator()) }
        for url in recent {
            let item = NSMenuItem(title: url.lastPathComponent, action: #selector(openRecent(_:)), keyEquivalent: "")
            item.representedObject = url
            item.target = self
            menu.addItem(item)
        }
        if recent.isEmpty, pages.isEmpty {
            let none = NSMenuItem(title: "No Recent Files", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
            return
        }
        menu.addItem(.separator())
        let clear = NSMenuItem(title: "Clear Menu", action: #selector(clearRecent(_:)), keyEquivalent: "")
        clear.target = self
        menu.addItem(clear)
    }

    @objc func openRecent(_ sender: NSMenuItem) {
        if let item = sender.representedObject as? RecentVideoPages.Item {
            controller?.openRecentVideo(item)
            return
        }
        guard let url = sender.representedObject as? URL else { return }
        if ByteSources.isRemote(url) { controller?.openWebURL(url) }
        else { controller?.open(url) }
    }

    @objc func clearRecent(_ sender: Any?) {
        NSDocumentController.shared.clearRecentDocuments(nil)
        RecentVideoPages.clear()
        var hidden = HiddenRecent()
        hidden.clear()
        controller?.recentChanged()
    }

    private static let previewSizes: [(title: String, width: Int)] = [
        ("Off", 0), ("Small", 160), ("Medium", 240), ("Large", 360), ("Extra Large", 480),
    ]

    @objc func setPreviewSize(_ sender: NSMenuItem) {
        let width = sender.tag
        do {
            try preferences.update(["preview", "preview-width"]) {
                $0.preview = width > 0
                if width > 0 { $0.previewWidth = Double(width) }
            }
        } catch {
            controller?.showMessage("Cannot save settings: \(error)", duration: 4)
        }
    }

    private func makePreviewSizeMenu() -> NSMenuItem {
        let item = NSMenuItem(title: "Preview Size", action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: "Preview Size")
        for size in Self.previewSizes {
            let entry = NSMenuItem(title: size.title, action: #selector(setPreviewSize(_:)), keyEquivalent: "")
            entry.tag = size.width
            entry.target = self
            submenu.addItem(entry)
        }
        item.submenu = submenu
        return item
    }

    private static let mouseScrubSensitivityPresets = [0.001, 0.002, 0.005, 0.01, 0.02, 0.03, 0.05, 0.075, 0.10, 0.15, 0.20, 0.25, 0.30, 0.40, 0.50, 1.0]

    private static func mouseScrubSensitivityLabel(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...4))) + "×"
    }

    @objc private func setMouseScrubSensitivity(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? Double else { return }
        preferences.updateCoalesced(["mouse-scrub-sensitivity"], onError: { [weak self] error in
            self?.controller?.showMessage("Cannot save settings: \(error)", duration: 4)
        }) { $0.mouseScrubSensitivity = value }
        controller?.showMessage("Mouse Scrub · \(Self.mouseScrubSensitivityLabel(value))")
    }

    @objc private func editMouseScrubSensitivity(_ sender: NSMenuItem) {
        showPreferences(page: "scrolling")
    }

    private func makeMouseScrubSensitivityMenu() -> NSMenuItem {
        let item = NSMenuItem(title: "Mouse Scrub Sensitivity", action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: item.title)
        for value in Self.mouseScrubSensitivityPresets {
            let entry = NSMenuItem(title: Self.mouseScrubSensitivityLabel(value),
                                   action: #selector(setMouseScrubSensitivity(_:)), keyEquivalent: "")
            entry.representedObject = value
            entry.target = self
            submenu.addItem(entry)
        }
        submenu.addItem(.separator())
        let custom = NSMenuItem(title: "Custom…", action: #selector(editMouseScrubSensitivity(_:)), keyEquivalent: "")
        custom.target = self
        submenu.addItem(custom)
        item.submenu = submenu
        return item
    }

    @objc func setABLoopMode(_ sender: NSMenuItem) {
        let mode = ABLoopMode.allCases[sender.tag]
        do { try preferences.update(["ab-loop"]) { $0.abLoop = mode } } catch {
            controller?.showMessage("Cannot save settings: \(error)", duration: 4)
        }
    }

    /// Playback > At B: loop back to A, pause, or back and forth (`ab-loop`; ⇧F / L cycles it).
    private func makeABLoopModeMenu() -> NSMenuItem {
        let item = NSMenuItem(title: "At B", action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: "At B")
        for (tag, mode) in ABLoopMode.allCases.enumerated() {
            let title = switch mode {
            case .loop: "Loop Back to A"
            case .once: "Pause"
            case .pingPong: "Back and Forth"
            }
            let entry = NSMenuItem(title: title, action: #selector(setABLoopMode(_:)), keyEquivalent: "")
            entry.tag = tag
            entry.target = self
            submenu.addItem(entry)
        }
        item.submenu = submenu
        return item
    }

    /// View › Subject Focus: on/off (H) and the styles (⇧H steps through them); a style turns it on.
    private func makeSubjectFocusMenu() -> NSMenuItem {
        let item = NSMenuItem(title: "Subject Focus", action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: "Subject Focus")
        submenu.addItem(commandItem("Subject Focus", .toggleSubjectFocus, key: "", modifiers: []))   // h stays an input.conf binding
        submenu.addItem(commandItem("Subject Focus Panel", .toggleSubjectFocusPanel, key: "", modifiers: []))   // ⌥H too
        submenu.addItem(.separator())
        for (tag, style) in SubjectFocusStyle.allCases.enumerated() {
            let entry = NSMenuItem(title: style.title, action: #selector(setSubjectFocusStyle(_:)), keyEquivalent: "")
            entry.tag = tag
            entry.target = self
            submenu.addItem(entry)
        }
        // Mask: RVM needs the models the user prepares (docs/subject-focus-rvm.md); greyed without them.
        submenu.addItem(.separator())
        for (tag, title) in [(1, "Mask: RVM"), (0, "Mask: Vision")] {
            let entry = NSMenuItem(title: title, action: #selector(setSubjectMatting(_:)), keyEquivalent: "")
            entry.tag = tag
            entry.target = self
            submenu.addItem(entry)
        }
        submenu.addItem(.separator())
        for (tag, title) in [(0, "Subject: All People"), (1, "Subject: Main People")] {
            let entry = NSMenuItem(title: title, action: #selector(setSubjectMainPeople(_:)), keyEquivalent: "")
            entry.tag = tag
            entry.target = self
            submenu.addItem(entry)
        }
        item.submenu = submenu
        return item
    }

    @objc func setSubjectMainPeople(_ sender: NSMenuItem) {
        controller?.subjectFocus()?.setMainPeople(sender.tag == 1)
    }

    @objc func setSubjectFocusStyle(_ sender: NSMenuItem) {
        controller?.subjectFocus()?.setStyle(SubjectFocusStyle.allCases[sender.tag])
    }

    @objc func setSubjectMatting(_ sender: NSMenuItem) {
        controller?.subjectFocus()?.setMatting(sender.tag == 1)
    }

    @objc private func toggleTemporalNoise(_ sender: NSMenuItem) {
        do { try preferences.update(["temporal-noise"]) { $0.lowLatency.noiseEnabled.toggle() } }
        catch { controller?.showMessage("Cannot save settings: \(error)", duration: 4) }
    }

    @objc private func toggleNoisePlayback(_ sender: NSMenuItem) {
        do { try preferences.update(["temporal-noise-mode"]) { $0.lowLatency.noiseMode = $0.lowLatency.noiseMode == .paused ? .always : .paused } }
        catch { controller?.showMessage("Cannot save settings: \(error)", duration: 4) }
    }

    @objc private func setLLScale(_ sender: NSMenuItem) {
        let choice = LLScaleChoice.allCases[sender.tag]
        do { try preferences.update(["ll-sr"]) { $0.lowLatency.scale = choice } }
        catch { controller?.showMessage("Cannot save settings: \(error)", duration: 4) }
    }

    @objc private func setLLInterpolation(_ sender: NSMenuItem) {
        do { try preferences.update(["ll-interpolation"]) { $0.lowLatency.intermediateFrames = sender.tag - 1 } }
        catch { controller?.showMessage("Cannot save settings: \(error)", duration: 4) }
    }

    private func makeLowLatencyMenu() -> NSMenuItem {
        let item = NSMenuItem(title: "Apple Low Latency", action: nil, keyEquivalent: "")
        let menu = NSMenu(title: item.title)
        let titles = ["Super Resolution: Off", "Super Resolution: Automatic", "Super Resolution: 1.5×", "Super Resolution: 2×", "Super Resolution: 4×"]
        for (index, title) in titles.enumerated() {
            let entry = NSMenuItem(title: title, action: #selector(setLLScale(_:)), keyEquivalent: "")
            entry.target = self; entry.tag = index; menu.addItem(entry)
        }
        menu.addItem(.separator())
        for (factor, title) in [(1, "Interpolation: Off"), (2, "Interpolation: 2× frame rate"), (4, "Interpolation: 4× frame rate")] {
            let entry = NSMenuItem(title: title, action: #selector(setLLInterpolation(_:)), keyEquivalent: "")
            entry.target = self; entry.tag = factor; menu.addItem(entry)
        }
        menu.addItem(.separator())
        let noise = NSMenuItem(title: "Temporal Noise Filter", action: #selector(toggleTemporalNoise(_:)), keyEquivalent: "")
        noise.target = self; menu.addItem(noise)
        let continuousNoise = NSMenuItem(title: "Temporal Noise: Include Playback (Experimental)", action: #selector(toggleNoisePlayback(_:)), keyEquivalent: "")
        continuousNoise.target = self; menu.addItem(continuousNoise)
        item.submenu = menu
        return item
    }

    /// Playback > Colour (colour memory spec §6): the toggles write the file, the saves lift the effective colour to
    /// the folder or framescrub.conf, the resets drop a level's own values. The keys stay input.conf bindings.
    private func makeColorMenu() -> NSMenuItem {
        let item = NSMenuItem(title: "Colour", action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: "Colour")
        for entry: (String, Command)? in [
            ("Auto Colour", .toggleAutoColor), ("Vibrance", .toggleVibrance), nil,
            ("Save Auto Colour for the Folder", .saveAutoColor(folder: true)),
            ("Save Vibrance for the Folder", .saveVibrance(folder: true)),
            ("Save Auto Colour as Default", .saveAutoColor(folder: false)),
            ("Save Vibrance as Default", .saveVibrance(folder: false)), nil,
            ("Reset File Colour", .resetColor(.file)), ("Reset Folder Colour", .resetColor(.folder)),
        ] {
            if let (title, command) = entry {
                submenu.addItem(commandItem(title, command, key: "", modifiers: []))
            } else {
                submenu.addItem(.separator())
            }
        }
        item.submenu = submenu
        return item
    }

    @objc func copyPath(_ sender: Any?) { controller?.copyPath() }
    @objc func largerCards(_ sender: Any?) { controller?.resizeHomeCards(.largerSize) }
    @objc func smallerCards(_ sender: Any?) { controller?.resizeHomeCards(.smallerSize) }
    @objc func defaultCardSize(_ sender: Any?) { controller?.resizeHomeCards(.reset) }
    @objc func showHome(_ sender: Any?) { controller?.showHome() }
    @objc func restoreLastFileSession(_ sender: Any?) { controller?.restoreLastFileSession() }
    @objc func refreshHome(_ sender: Any?) { controller?.refreshHome() }
    @objc func toggleHomeSidebar(_ sender: Any?) { controller?.toggleHomeSidebar() }

    @objc private func setStoryboard(_ sender: NSMenuItem) {
        controller?.storyboards.choose(HomeStoryboards.Mode.allCases[sender.tag])
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(setStoryboard(_:)) {
            item.state = controller?.storyboards.mode == HomeStoryboards.Mode.allCases[item.tag] ? .on : .off
            return controller?.showsHome == true
        }
        if let box = item.representedObject as? CommandBox,
           controller?.isPluginCommandAvailable(box.command) == false {
            if box.command == .toggleSubjectFocus { item.state = .off }
            return false
        }
        if item.action == #selector(showFileInformation(_:)) { return controller?.fileInformationEntry != nil }
        if item.action == #selector(setMouseScrubSensitivity(_:)) {
            guard let value = item.representedObject as? Double, let preferences else { return false }
            item.state = preferences.config.mouseScrubSensitivity == value ? .on : .off
            return true
        }
        if item.action == #selector(editMouseScrubSensitivity(_:)) {
            guard let preferences else { return false }
            let value = preferences.config.mouseScrubSensitivity
            let isCustom = !Self.mouseScrubSensitivityPresets.contains(value)
            item.state = isCustom ? .on : .off
            item.title = isCustom ? "Custom (\(Self.mouseScrubSensitivityLabel(value)))…" : "Custom…"
            return true
        }
        if item.action == #selector(webOpenAction(_:)) {
            let title = controller?.webActionTitle
            item.title = title ?? "Reconnect Stream"
            return title != nil
        }
        if item.action == #selector(toggleNoisePlayback(_:)) {
            item.state = preferences.config.lowLatency.noiseMode == .always ? .on : .off
            return true
        }
        if item.action == #selector(toggleTemporalNoise(_:)) {
            item.state = preferences.config.lowLatency.noiseEnabled ? .on : .off
            return true
        }

        if item.action == #selector(setLLScale(_:)) {
            item.state = preferences.config.lowLatency.scale == LLScaleChoice.allCases[item.tag] ? .on : .off
            return true
        }
        if item.action == #selector(setLLInterpolation(_:)) {
            item.state = preferences.config.lowLatency.intermediateFrames == item.tag - 1 ? .on : .off
            return true
        }

        if item.action == #selector(restoreLastFileSession(_:)) { return controller?.canRestoreLastFileSession == true }
        if item.action == #selector(refreshHome(_:)) { return controller?.canRefreshHome == true }
        if item.action == #selector(toggleFilmstrip(_:)) {
            item.title = controller?.filmstripShown == true ? "Fold Filmstrip" : "Show Filmstrip"
            return controller?.currentURL != nil && controller?.showsHome != true
        }
        if item.action == #selector(toggleAlwaysShowPlaybackControls(_:)) {
            item.state = controller?.alwaysShowPlaybackControls == true ? .on : .off
            return controller != nil
        }
        if item.action == #selector(pinFilmstrip(_:)) {
            item.state = controller?.filmstripPinned == true ? .on : .off
            return controller?.currentURL != nil && controller?.showsHome != true
        }
        if item.action == #selector(toggleMiniFilmstripAutoShow(_:)) {
            item.state = controller?.miniFilmstripAutoShow == true ? .on : .off
            return controller?.currentURL != nil && controller?.showsHome != true
        }
        if item.action == #selector(pinMiniFilmstrip(_:)) {
            item.state = controller?.miniFilmstripSaved == true ? .on : .off
            return controller?.currentURL != nil && controller?.showsHome != true
        }
        if item.action == #selector(copyPath(_:)) { return controller?.currentURL != nil }
        if [#selector(largerCards(_:)), #selector(smallerCards(_:)), #selector(defaultCardSize(_:)),
            #selector(toggleHomeSidebar(_:))].contains(item.action) {
            return controller?.showsHome == true
        }
        if let box = item.representedObject as? CommandBox, box.command == .deleteFile, controller?.showsHome == true {
            return NSApp.keyWindow === controller?.window && controller?.canTrashFileViewSelection == true
        }
        // Over Home the video is paused behind it: its commands wait until it is back.
        if let box = item.representedObject as? CommandBox, !box.command.worksWithoutPlayer,
           controller?.showsHome == true { return false }
        if item.action == #selector(closeWindow(_:)) {
            let video = NSApp.keyWindow === controller?.window && controller?.hasOpenFile == true
            item.title = video ? "Close Video" : "Close"
        }
        // While a text field (the playlist filter, ⌘G) is typed in, ⌘⌫ deletes text there, never the video.
        if let box = item.representedObject as? CommandBox, box.command == .deleteFile,
           NSApp.keyWindow?.firstResponder is NSText { return false }
        if item.action == #selector(setSubjectFocusStyle(_:)) {
            item.state = controller?.currentSubjectFocusStyle == SubjectFocusStyle.allCases[item.tag] ? .on : .off
            return controller?.canUseSubjectFocus == true && controller?.hasOpenFile == true && controller?.showsHome != true
        }
        if item.action == #selector(setSubjectMainPeople(_:)) {
            guard controller?.canUseSubjectFocus == true, let state = SubjectFocusRegistration.menuState() else { return false }
            item.state = (item.tag == 1) == state.mainPeople ? .on : .off
        }
        if item.action == #selector(setSubjectMatting(_:)) {
            guard controller?.canUseSubjectFocus == true, let state = SubjectFocusRegistration.menuState() else { return false }
            item.state = (item.tag == 1) == state.matting ? .on : .off
            return item.tag == 0 || state.allowsMatting
        }
        if let box = item.representedObject as? CommandBox,
           box.command == .toggleSubjectFocus || box.command == .toggleSubjectFocusPanel {
            if box.command == .toggleSubjectFocus {
                item.state = controller?.currentSubjectFocusStyle != nil ? .on : .off
            }
            if controller?.canUseSubjectFocus != true { return false }
        }
        if let box = item.representedObject as? CommandBox, box.command == .toggleDeinterlace {
            item.state = preferences?.config.deinterlace == true ? .on : .off
        }
        if let box = item.representedObject as? CommandBox, box.command == .toggleUpscaler, let config = preferences?.config {
            item.state = config.lowLatency.scale != .off ? .on : .off
        }
        if let box = item.representedObject as? CommandBox, box.command == .cycleMouseProfile, let config = preferences?.config {
            item.state = config.mouseProfile == .editing ? .on : .off
        }
        if let box = item.representedObject as? CommandBox, box.command == .toggleVibrance, let config = controller?.colorConfig {
            item.state = config.vibranceOn ? .on : .off
        }
        if let box = item.representedObject as? CommandBox, box.command == .toggleScrubAudio, let config = preferences?.config {
            item.state = config.scrubAudio ? .on : .off
        }
        if let box = item.representedObject as? CommandBox, box.command == .toggleScrubAudioPitch, let config = preferences?.config {
            item.state = config.scrubAudioPitch == .natural ? .on : .off
        }
        if let box = item.representedObject as? CommandBox, box.command == .toggleAutoColor, let config = controller?.colorConfig {
            item.state = config.autoColor ? .on : .off
        }
        if let box = item.representedObject as? CommandBox, box.command == .cycleOntop, let config = preferences?.config {
            item.state = config.ontop ? .on : .off
        }
        if item.action == #selector(setABLoopMode(_:)), let config = preferences?.config {
            item.state = ABLoopMode.allCases[item.tag] == config.abLoop ? .on : .off
        }
        if let box = item.representedObject as? CommandBox, box.command == .playMarks {
            item.state = controller?.playMarksOnly == true ? .on : .off
        }
        if let box = item.representedObject as? CommandBox, box.command == .activityMap {
            item.state = controller?.showsActivity == true ? .on : .off
        }
        if let box = item.representedObject as? CommandBox,
           box.command == .toggleArtifactFilters || box.command == .saveArtifactFilters {
            let current = controller?.artifactFilterSwitch
            let title: String
            if box.command == .toggleArtifactFilters {
                item.state = current?.isEnabled == true ? .on : .off
                title = current?.menuTitle ?? box.title
            } else {
                title = current?.defaultActionTitle ?? box.title
            }
            item.title = title
            showKeyHint(on: item, box: box, title: title)
            return current != nil
        }
        if let box = item.representedObject as? CommandBox, item.keyEquivalent.isEmpty {
            let title = box.command == .stats ? (controller?.statsVisible == true ? "Hide Stats" : "Show Stats") : box.title
            showKeyHint(on: item, box: box, title: title)
        }
        if item.action == #selector(setPreviewSize(_:)), let config = preferences?.config {
            let current = config.preview ? Int(config.previewWidth) : 0
            let nearest = Self.previewSizes.map(\.width).min { abs($0 - current) < abs($1 - current) } ?? 0
            item.state = item.tag == nearest ? .on : .off
        }
        if let box = item.representedObject as? CommandBox, case let .resetColor(level) = box.command {
            return controller?.hasOwnColor(level) == true
        }
        return true
    }

    /// Keys handled by input.conf are not menu key equivalents (the menu would take them before the player and
    /// rebinding would stop working), so the key in effect is drawn after the title in the shortcut column's place.
    private func showKeyHint(on item: NSMenuItem, box: CommandBox, title: String) {
        let hint = controller.flatMap { KeyHelp.menuHint(for: box.command, in: $0.currentInputMap) }
        Self.showInputKeyHint(on: item, title: title, hint: hint)
    }

    static func showInputKeyHint(on item: NSMenuItem, title: String, hint: String?) {
        guard let hint else {
            item.attributedTitle = nil
            item.title = title
            return
        }
        let font = NSFont.menuFont(ofSize: 0)
        let titleWidth = (title as NSString).size(withAttributes: [.font: font]).width
        let paragraph = NSMutableParagraphStyle()
        paragraph.tabStops = [NSTextTab(textAlignment: .right, location: max(220, titleWidth + 70))]
        let text = NSMutableAttributedString(string: title, attributes: [.font: font, .paragraphStyle: paragraph])
        text.append(NSAttributedString(string: "\t" + hint, attributes: [
            .font: font, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: paragraph,
        ]))
        item.attributedTitle = text
    }

    @objc func runMenuCommand(_ sender: NSMenuItem) {
        guard let box = sender.representedObject as? CommandBox else { return }
        controller?.runCommand(box.command)
    }

    func commandItem(_ title: String, _ command: Command, key: String,
                     modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(runMenuCommand(_:)), keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.representedObject = CommandBox(command, title: title)
        item.target = self
        return item
    }

    private func makeMainMenu() -> NSMenu {
        let menu = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About FrameScrub", action: #selector(showAbout(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Settings…", action: #selector(showPreferences(_:)), keyEquivalent: ",")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit FrameScrub", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        menu.addItem(appItem)

        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(withTitle: "Open…", action: #selector(openDocument(_:)), keyEquivalent: "o")
        fileMenu.addItem(withTitle: "File Information…", action: #selector(showFileInformation(_:)), keyEquivalent: "i").target = self
        fileMenu.addItem(withTitle: "Open URL…", action: #selector(openVideoURL(_:)), keyEquivalent: "").target = self
        fileMenu.addItem(withTitle: "Reconnect Stream", action: #selector(webOpenAction(_:)), keyEquivalent: "").target = self
        let recentItem = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
        let recentMenu = NSMenu(title: "Open Recent")
        recentMenu.delegate = self
        recentItem.submenu = recentMenu
        fileMenu.addItem(recentItem)
        fileMenu.addItem(withTitle: "Last Session", action: #selector(restoreLastFileSession(_:)),
                         keyEquivalent: "").target = self
        // Home's own keys (⌘= / ⌘− / ⌘0, ⌘ + wheel, pinch, the side wheel); listed here to be found in Help.
        // No key on the items: a menu key is taken even while its item is off, and ⌘= / ⌘− zoom a video.
        fileMenu.addItem(withTitle: "Larger Cards", action: #selector(largerCards(_:)), keyEquivalent: "").target = self
        fileMenu.addItem(withTitle: "Smaller Cards", action: #selector(smallerCards(_:)), keyEquivalent: "").target = self
        fileMenu.addItem(withTitle: "Default Card Size", action: #selector(defaultCardSize(_:)), keyEquivalent: "").target = self
        // No key on the item: ↩ types in the text fields and ⌘↑ goes up a folder in Home (input.conf binds them).
        fileMenu.addItem(commandItem("Show in Folder", .showInFolder, key: ""))
        fileMenu.addItem(commandItem("Show Saved Frames in Finder", .revealFrames, key: "o", modifiers: [.command, .shift]))
        let copyPath = fileMenu.addItem(withTitle: "Copy Path", action: #selector(copyPath(_:)), keyEquivalent: "c")
        copyPath.keyEquivalentModifierMask = [.command, .option]
        copyPath.target = self
        fileMenu.addItem(commandItem("Move to Trash", .deleteFile, key: "\u{8}"))   // ⌘⌫
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Clean Up Media Cache", action: #selector(cleanUpMediaCache(_:)), keyEquivalent: "").target = self
        fileMenu.addItem(withTitle: "Clear Thumbnail Cache…", action: #selector(clearThumbnailCache(_:)), keyEquivalent: "").target = self
        fileMenu.addItem(withTitle: "Clear Media Cache…", action: #selector(clearMediaCache(_:)), keyEquivalent: "").target = self
        fileMenu.addItem(.separator())
        // ⌘W: the video when the player shows one (close-file), else the window.
        let closeWindow = fileMenu.addItem(withTitle: "Close", action: #selector(closeWindow(_:)), keyEquivalent: "w")
        closeWindow.target = self
        fileItem.submenu = fileMenu
        menu.addItem(fileItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        // The first responder routes Copy to a text field, the File View selection or the current video frame.
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Move Items Here", action: #selector(PlayerWindowController.moveFileViewItemsHere(_:)),
                         keyEquivalent: "v").keyEquivalentModifierMask = [.command, .option]
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        menu.addItem(editItem)

        let viewItem = NSMenuItem()
        let viewMenu = NSMenu(title: "View")
        let fullScreen = viewMenu.addItem(withTitle: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        fullScreen.keyEquivalentModifierMask = [.command, .control]
        viewMenu.addItem(.separator())
        let home = viewMenu.addItem(withTitle: "Home", action: #selector(showHome(_:)), keyEquivalent: "h")
        home.keyEquivalentModifierMask = [.command, .shift]
        home.target = self
        let layouts = NSMenu(title: "Video Cards")
        for (index, mode) in HomeStoryboards.Mode.allCases.enumerated() {
            let item = layouts.addItem(withTitle: mode.rawValue, action: #selector(setStoryboard(_:)), keyEquivalent: "")
            item.tag = index
            item.target = self
            item.image = NSImage(systemSymbolName: mode.symbol, accessibilityDescription: nil)
        }
        viewMenu.addItem(withTitle: layouts.title, action: nil, keyEquivalent: "").submenu = layouts
        viewMenu.addItem(withTitle: "Refresh", action: #selector(refreshHome(_:)), keyEquivalent: "r").target = self
        let sidebar = viewMenu.addItem(withTitle: "Toggle Home Sidebar", action: #selector(toggleHomeSidebar(_:)), keyEquivalent: "s")
        sidebar.keyEquivalentModifierMask = [.command, .control]
        sidebar.target = self
        viewMenu.addItem(.separator())
        viewMenu.addItem(commandItem("Half Size", .windowScale(0.5), key: "1"))
        viewMenu.addItem(commandItem("Normal Size", .windowScale(1), key: "2"))
        viewMenu.addItem(commandItem("Double Size", .windowScale(2), key: "3"))
        viewMenu.addItem(commandItem("Fit to Screen", .windowFit, key: "4"))
        viewMenu.addItem(commandItem("Float on Top", .cycleOntop, key: "", modifiers: []))   // T stays an input.conf binding
        viewMenu.addItem(commandItem("Show Stats", .stats, key: "", modifiers: []))   // i stays an input.conf binding
        let vrItem = NSMenuItem(title: "VR", action: nil, keyEquivalent: "")
        vrItem.submenu = VRMenu { [weak self] in self?.controller }
        viewMenu.addItem(vrItem)
        addFilmstripCommands(to: viewMenu)
        let icon = viewMenu.addItem(withTitle: "App Icon…", action: #selector(showIconPicker(_:)), keyEquivalent: "i")
        icon.keyEquivalentModifierMask = [.control, .option, .command]
        let plugin = viewMenu.addItem(withTitle: "Show Plugin Panel", action: #selector(togglePluginPanel(_:)), keyEquivalent: "p")
        plugin.keyEquivalentModifierMask = [.command, .option]
        plugin.target = self
        let focusPlugin = viewMenu.addItem(withTitle: "Focus Plugin Panel", action: #selector(focusPluginPanel(_:)), keyEquivalent: "p")
        focusPlugin.keyEquivalentModifierMask = [.command, .option, .control]
        focusPlugin.target = self
        viewMenu.addItem(makeSlotsMenu())
        viewMenu.addItem(.separator())
        viewMenu.addItem(makePreviewSizeMenu())
        viewMenu.addItem(makeLowLatencyMenu())
        viewMenu.addItem(commandItem("Enable Filters for This Video", .toggleArtifactFilters, key: "", modifiers: []))
        viewMenu.addItem(commandItem("Use Filter Switch as Default", .saveArtifactFilters, key: "", modifiers: []))
        viewMenu.addItem(commandItem("Filter Panel", .toggleArtifactFilterPanel, key: "", modifiers: []))
        viewMenu.addItem(ArtifactFilterMenu.make(
            preferences: { [weak self] in self?.preferences },
            currentSwitch: { [weak self] in self?.controller?.artifactFilterSwitch },
            toggleCurrent: { [weak self] in self?.controller?.runCommand(.toggleArtifactFilters) },
            onError: { [weak self] message in self?.controller?.showMessage(message, duration: 4) }))
        viewMenu.addItem(commandItem("Automatic Deinterlacing", .toggleDeinterlace, key: "", modifiers: []))
        viewMenu.addItem(commandItem("Toggle Apple LL Super Resolution", .toggleUpscaler, key: "", modifiers: []))   // U stays an input.conf binding
        if SubjectFocusRegistration.make != nil { viewMenu.addItem(makeSubjectFocusMenu()) }
        viewMenu.addItem(commandItem("Next Aspect Ratio", .cycleAspect, key: "", modifiers: []))   // a stays an input.conf binding
        viewMenu.addItem(commandItem("Show Playlist", .togglePlaylist, key: "", modifiers: []))   // F8 stays an input.conf binding
        viewMenu.addItem(commandItem("Find in Folder…", .playlistFilter, key: "f"))
        viewMenu.addItem(commandItem("Next Folder Order", .cyclePlaylistSort, key: "", modifiers: []))   // F9 stays an input.conf binding
        // Holding the wheel mode control button switches it too (ModeControlPress).
        viewMenu.addItem(commandItem("Mouse Buttons for Editing", .cycleMouseProfile, key: "", modifiers: []))
        viewItem.submenu = viewMenu
        menu.addItem(viewItem)

        let playbackItem = NSMenuItem()
        let playbackMenu = NSMenu(title: "Playback")
        let none: NSEvent.ModifierFlags = []
        for entry: (String, Command)? in [
            ("Play / Pause", .cyclePause), ("Shuttle Back", .shuttleBack), ("Stop", .shuttleStop),
            ("Shuttle Forward", .shuttleForward), nil,
            ("Highlights…", .highlights), ("Living Contact Sheet", .livingGrid),
            ("Scene Atlas", .sceneAtlas), ("Camera Mosaic", .cameraMosaic),
            ("Instant Replay", .instantReplay), ("Show Activity Map", .activityMap),
            ("Next Activity Peak", .nextActivity), ("Previous Activity Peak", .previousActivity),
            ("Switch Camera", .switchCamera), nil,
            ("Next Frame", .frameStep), ("Previous Frame", .frameBackStep),
            ("Next Keyframe", .keyframeStep), ("Previous Keyframe", .keyframeBackStep),
            ("Next Scene", .sceneStep), ("Previous Scene", .sceneBackStep), nil,
            ("Back to Before the Last Seek", .revertSeek), nil,
            ("Faster", .stepSpeed(1)), ("Slower", .stepSpeed(-1)), ("Normal Speed", .setSpeed(1)),
            ("Scrub Audio", .toggleScrubAudio), ("Natural Scrub Pitch", .toggleScrubAudioPitch), nil,
            ("Set or Clear A–B Range", .abLoop), ("Save Frame", .screenshot), ("Export A–B Frames…", .exportRange),
            ("Save Clips from Marks…", .saveClip), nil,
            ("Previous Video in Folder", .playlistPrev), ("Next Video in Folder", .playlistNext),
        ] {
            if let (title, command) = entry {
                playbackMenu.addItem(commandItem(title, command, key: "", modifiers: none))
                if command == .toggleScrubAudioPitch { playbackMenu.addItem(makeMouseScrubSensitivityMenu()) }
                if command == .abLoop { playbackMenu.addItem(makeABLoopModeMenu()) }
                if command == .saveClip {
                    let marksItem = NSMenuItem(title: "Clip Marks", action: nil, keyEquivalent: "")
                    let marksMenu = NSMenu(title: "Clip Marks")
                    for (title, command): (String, Command) in [
                        ("Mark In", .markIn), ("Mark Out", .markOut), ("Previous Mark Edge", .markPrev),
                        ("Next Mark Edge", .markNext), ("Mark Start to Keyframe", .markSnap),
                        ("Add A–B Range as Clip Mark", .markLoop), ("Delete Mark Here", .markDelete),
                        ("Delete All Marks", .markClear), ("Play Marks Only", .playMarks),
                    ] {
                        marksMenu.addItem(commandItem(title, command, key: "", modifiers: none))
                    }
                    marksItem.submenu = marksMenu
                    playbackMenu.addItem(marksItem)
                }
            } else {
                playbackMenu.addItem(.separator())
            }
        }
        playbackMenu.addItem(.separator())
        playbackMenu.addItem(makeColorMenu())
        playbackMenu.addItem(.separator())
        playbackMenu.addItem(commandItem("Go to Time or Frame…", .goTo, key: "g"))
        playbackItem.submenu = playbackMenu
        menu.addItem(playbackItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowItem.submenu = windowMenu
        menu.addItem(windowItem)
        NSApp.windowsMenu = windowMenu

        let helpItem = NSMenuItem()
        let helpMenu = NSMenu(title: "Help")
        helpMenu.addItem(commandItem("Keys and Gestures", .showKeys, key: "", modifiers: []))   // ? stays an input.conf binding
        helpItem.submenu = helpMenu
        menu.addItem(helpItem)
        NSApp.helpMenu = helpMenu
        return menu
    }
}
