import AppKit
import FrameScrubCore
import SlotChrome
import Slots

/// App adapter: the common host owns panels, FrameScrub owns playlist and trusted web pages.
@MainActor final class SlotsController {
    var onLayout: ((CGRect, CGRect) -> Void)?
    var configurePage: ((PluginPanel) -> Void)?
    var onPersist: ((SlotEdge, SlotSetting) -> Void)?
    var onMessage: ((String) -> Void)?
    var onPagesChanged: (() -> Void)?
    var onFocusVideo: (() -> Void)?
    var onPageDropped: ((PluginPanel) -> Void)?
    var topInset: CGFloat { get { host.topInset } set { host.topInset = newValue } }
    var isEnabled: Bool { get { host.isEnabled } set { host.isEnabled = newValue } }
    let playlistView: PlaylistPanelView
    private var makeSubjectFocusPanel: (() -> SlotPage?)?
    var makeArtifactFilterPanel: (() -> ArtifactFilterPanelView)?
    private var artifactFilterPanel: ArtifactFilterPanelView?
    private static let artifactFilters = SlotTabID(rawValue: "artifact-filters")
    private static let subjectFocus = SlotTabID(rawValue: "subject-focus")
    private let host: Slots.SlotsController
    private var pluginStartup: PluginStartup
    private var plugins: [PluginEntry]
    private(set) var linkPluginURL: URL?
    // Keep the session-only page separate from configured tabs, including any named "Plugin".
    private static let linkPlugin = SlotTabID(rawValue: "link-plugin")
    private var entryURLs: [ObjectIdentifier: URL] = [:]
    private var flashEnabled: Bool
    private static let playlist = SlotTabID(rawValue: "playlist")
    private static func id(_ name: String) -> SlotTabID { SlotTabID(rawValue: "plugin:" + name) }

    init(container: NSView, above: NSView, config: Config, playlistView: PlaylistPanelView) {
        self.playlistView = playlistView
        host = Slots.SlotsController(container: container, above: above)
        pluginStartup = config.pluginStartup
        plugins = config.pluginStartup == .disabled ? [] : config.plugins
        flashEnabled = config.slotFlash
        host.revealBand = CGFloat(config.slotRevealDistance)
        registerPlaylist()
        registerPlugins()
        registerArtifactFilters()
        var playlistTaken = false
        for edge in SlotEdge.allCases {
            var s = config.slots[edge] ?? .default(for: edge)
            if s.contents.contains(.playlist) {
                if playlistTaken { s.contents.removeAll { $0 == .playlist } }
                playlistTaken = true
            }
            host.configure(Self.configuration(s), edge: edge)
        }
        host.onLayout = { [weak self] in self?.onLayout?($0, $1) }
        host.onPersist = { [weak self] edge, state in self?.onPersist?(edge, Self.setting(state)) }
        host.onMessage = { [weak self] in self?.onMessage?($0) }
        host.onChanged = { [weak self] in self?.onPagesChanged?() }
        host.onFocusContent = { [weak self] in self?.onFocusVideo?() }
    }

    private static func configuration(_ s: SlotSetting) -> SlotConfiguration {
        SlotConfiguration(tabs: s.contents.compactMap {
            switch $0 { case .empty: nil; case .playlist: playlist; case .plugin(let name): id(name) }
        }, mode: s.mode, backdrop: s.backdrop, autoHide: s.autoHide, size: s.size, shown: s.shown, reveal: s.reveal)
    }
    private static func setting(_ c: SlotConfiguration) -> SlotSetting {
        var s = SlotSetting(content: .empty, mode: c.mode, backdrop: c.backdrop, autoHide: c.autoHide,
                            size: c.size, shown: c.shown, reveal: c.reveal)
        s.contents = c.tabs.compactMap {
            if $0 == playlist { return .playlist }
            if $0.rawValue.hasPrefix("plugin:") { return .plugin(name: String($0.rawValue.dropFirst(7))) }
            return nil
        }
        if c.tabs.contains(linkPlugin), s.contents.isEmpty { s.shown = false }
        return s
    }
    func start() {
        host.start()
        prepareBackgroundPlugins()
    }

    /// The host creates visible tabs itself. Only the compatibility mode also
    /// starts the active configured page in each hidden slot for bridge actions.
    private func prepareBackgroundPlugins() {
        guard pluginStartup == .background, !plugins.isEmpty else { return }
        for edge in SlotEdge.allCases {
            if let id = host.activeTab(edge), id.rawValue.hasPrefix("plugin:"), host.page(id, edge: edge) == nil {
                host.prepare(id, edge: edge)
            }
        }
    }
    func containerDidLayout() { host.refreshLayout() }
    func toggle(_ edge: SlotEdge) { host.toggle(edge) }
    func togglePinOfCurrent() { host.togglePinOfCurrent() }
    func cycleBackdropOfCurrent() { host.cycleBackdropOfCurrent() }
    func clearCurrent() { host.clearCurrent() }
    var isPointerOverShownSlot: Bool { host.isPointerOverShownSlot }
    var isPlaylistShown: Bool { edge(showing: Self.playlist).map(host.isShown) ?? false }
    var pages: [PluginPanel] { host.livePages.compactMap { $0.2.view as? PluginPanel } }
    var shownPages: [PluginPanel] { host.shownPages.compactMap { $0.view as? PluginPanel } }
    func page(withToken token: Int) -> PluginPanel? { pages.first { $0.token == token } }
    var pageUnderPointer: PluginPanel? { shownPages.first { $0.hasPointer } }
    func panelInfo(for page: PluginPanel) -> PanelInfo? {
        guard let (edge, id, _) = host.livePages.first(where: { $0.2.view === page }) else { return nil }
        let state = host.configuration(edge), mode = host.effectiveMode(edge)
        return PanelInfo(slot: edge, mode: mode, backdrop: mode == .pinned ? .dark : state.backdrop,
                         shown: host.isShown(edge) && host.activeTab(edge) == id,
                         focused: page.window?.firstResponder.map { responder in
                             guard let view = responder as? NSView else { return false }
                             return view === page || view.isDescendant(of: page)
                         } ?? false)
    }
    private func edge(holding id: SlotTabID) -> SlotEdge? {
        SlotEdge.allCases.first { host.configuration($0).tabs.contains(id) }
    }
    private func edge(showing id: SlotTabID) -> SlotEdge? { SlotEdge.allCases.first { host.activeTab($0) == id } }
#if DEBUG
    var benchSubjectFocusTab: Bool { edge(holding: Self.subjectFocus) != nil }
#endif
    private var firstEmpty: SlotEdge? { [SlotEdge.right, .left, .bottom].first { host.configuration($0).tabs.isEmpty } }
    /// A transient native tab: its contents/settings remain app-owned, the shared host owns presentation.
    func toggleSubjectFocusPanel() {
        guard makeSubjectFocusPanel != nil else { return }
        let id = Self.subjectFocus, edge = edge(holding: Self.subjectFocus) ?? .right
        if host.isShown(edge), host.activeTab(edge) == id {
            host.hide(edge)
            if let own = host.tabIDs(in: edge).first(where: { $0 != id }) { host.select(own, edge: edge) }
            return
        }
        host.add(id, edge: edge, transient: true)
        host.select(id, edge: edge)
        host.show(edge)
    }
    func toggleArtifactFilterPanel() {
        let id = Self.artifactFilters, edge = edge(holding: Self.artifactFilters) ?? .right
        if host.isShown(edge), host.activeTab(edge) == id { host.hide(edge); return }
        host.add(id, edge: edge, transient: true); host.select(id, edge: edge); host.show(edge)
    }
    private func registerArtifactFilters() {
        host.register(SlotTabDescriptor(id: Self.artifactFilters, title: "Filters", symbol: "camera.filters", singleton: true) { [weak self] _ in
            guard let self else { return nil }
            if artifactFilterPanel == nil { artifactFilterPanel = makeArtifactFilterPanel?() }
            guard let panel = artifactFilterPanel else { return nil }
            panel.prepare()
            let page = SlotPage(view: panel, visibilityChanged: { [weak panel] shown in
                if shown { panel?.refresh() }
            })
            page.isTyping = { [weak panel] in panel?.isEditingText ?? false }
            return page
        })
    }
    func setSubjectFocusPanel(_ make: (() -> SlotPage?)?) {
        let wasRegistered = makeSubjectFocusPanel != nil
        makeSubjectFocusPanel = make
        if make != nil {
            host.register(SlotTabDescriptor(id: Self.subjectFocus, title: "Subject Focus", symbol: "person.crop.rectangle", singleton: true) { [weak self] _ in
                self?.makeSubjectFocusPanel?()
            })
        } else if wasRegistered {
            let id = Self.subjectFocus
            if let edge = edge(holding: id) {
                if host.tabIDs(in: edge) == [id] { host.hide(edge) }
                host.remove(id, edge: edge)
            }
            host.unregister(id)
        }
    }
    func togglePlaylist() {
        let id = Self.playlist, edge = edge(holding: Self.playlist) ?? firstEmpty ?? .right
        if host.isShown(edge), host.activeTab(edge) == id { host.hide(edge); return }
        host.add(id, edge: edge); host.show(edge)
    }
    func showPlaylistForFilter() {
        if !isPlaylistShown { togglePlaylist() }
        if isPlaylistShown { playlistView.beginFilter() }
    }
    func focus(page: PluginPanel) {
        guard let (edge, id, _) = host.livePages.first(where: { $0.2.view === page }) else { return }
        host.select(id, edge: edge)
        host.show(edge, focus: true)
    }

    func togglePlugin(focus: Bool = false) {
        guard pluginStartup != .disabled else {
            onMessage?("Plugin pages are disabled in Settings › Advanced")
            return
        }
        func isPlugin(_ id: SlotTabID) -> Bool { id == Self.linkPlugin || id.rawValue.hasPrefix("plugin:") }
        for edge in SlotEdge.allCases {
            guard let first = host.tabIDs(in: edge).first(where: isPlugin) else { continue }
            let activeIsPlugin = host.activeTab(edge).map(isPlugin) ?? false
            if host.isShown(edge), !focus, activeIsPlugin { host.hide(edge); return }
            if !activeIsPlugin { host.select(first, edge: edge) }
            host.show(edge, focus: focus); return
        }
        let plugin = plugins.first
        guard plugin != nil || linkPluginURL != nil else { onMessage?("No plugin page: add plugin=Name | URL to framescrub.conf, or open a link with plugin="); return }
        let title = plugin?.name ?? SlotDefaults.linkPluginName
        guard let edge = firstEmpty else { onMessage?("Every slot is taken: choose \(title) in a slot's + menu"); return }
        host.add(plugin.map { Self.id($0.name) } ?? Self.linkPlugin, edge: edge, transient: plugin == nil)
        host.show(edge, focus: focus)
    }

    @discardableResult func registerLinkPage(_ url: URL) -> Bool {
        guard pluginStartup != .disabled, PluginPageSource.link.accepts(url) else { return false }
        if linkPluginURL == nil { registerLinkDescriptor() }
        linkPluginURL = url
        for (_, id, live) in host.livePages where id == Self.linkPlugin {
            (live.view as? PluginPanel)?.load(url, from: .link)
        }
        return true
    }

    private func registerLinkDescriptor() {
        host.register(SlotTabDescriptor(id: Self.linkPlugin, title: SlotDefaults.linkPluginName) { [weak self] _ in
            guard let self, pluginStartup != .disabled, let url = linkPluginURL else { return nil }
            return makePluginPage(url, source: .link)
        })
    }
    @discardableResult func hideOverlays() -> Bool { host.hideOverlays() }
    func hide(page: PluginPanel) {
        if let (edge, id, _) = host.livePages.first(where: { $0.2.view === page }), host.activeTab(edge) == id { host.hide(edge) }
    }
    func pageChosePlay(_ page: PluginPanel) {
        if let edge = host.livePages.first(where: { $0.2.view === page })?.0 { host.choice(in: edge) }
    }
    func hidePlaylistForCapture() {
        if let edge = edge(showing: Self.playlist), host.isShown(edge) { host.hide(edge) }
    }
    func playlistChosePlay() { if let edge = edge(holding: Self.playlist) { host.choice(in: edge) } }
    func escape(in view: NSView) -> Bool { host.escape(in: view) }
    func videoChanged(cause: VideoChangeCause) { host.flash(Self.playlist, cause: cause, enabled: flashEnabled) }

    func configChanged(_ config: Config) {
        flashEnabled = config.slotFlash
        host.revealBand = CGFloat(config.slotRevealDistance)
        let entries = config.pluginStartup == .disabled ? [] : config.plugins
        guard plugins != entries || pluginStartup != config.pluginStartup else { return }
        let previous = pluginStartup
        pluginStartup = config.pluginStartup
        let oldNames = Set(plugins.map(\.name))
        plugins = entries
        let newNames = Set(plugins.map(\.name))
        // Unregister drops live pages and their actions but leaves slot tab IDs,
        // order and persistence alone. A session link remains session-only.
        for name in oldNames.subtracting(newNames) { host.unregister(Self.id(name)) }
        if linkPluginURL != nil {
            if pluginStartup == .disabled { host.unregister(Self.linkPlugin) }
            else if previous == .disabled { registerLinkDescriptor() }
        }
        registerPlugins()
        for (edge, id, live) in host.livePages {
            guard id != Self.linkPlugin, let page = live.view as? PluginPanel else { continue }
            // Release background-only work immediately. A pinned slot behind Home
            // is still configured as shown and will return with the player.
            if previous == .background, pluginStartup == .onDemand, !page.hasBeenShown,
               !host.configuration(edge).shown || host.activeTab(edge) != id {
                host.invalidatePage(id, edge: edge)
                continue
            }
            let name = String(id.rawValue.dropFirst(7))
            guard let entry = plugins.first(where: { $0.name == name }) else { host.invalidatePage(id, edge: edge); continue }
            if entryURLs[ObjectIdentifier(page)] != entry.url {
                entryURLs[ObjectIdentifier(page)] = entry.url
                page.load(entry.url, from: .settings)
            }
        }
        host.refreshContents()
        prepareBackgroundPlugins()
    }
    private func registerPlugins() {
        for entry in plugins {
            host.register(SlotTabDescriptor(id: Self.id(entry.name), title: entry.name) { [weak self] _ in
                guard let self, let current = plugins.first(where: { $0.name == entry.name }) else { return nil }
                return makePluginPage(current.url, source: .settings)
            })
        }
    }
    private func makePluginPage(_ url: URL, source: PluginPageSource) -> SlotPage {
        let panel = PluginPanel(); configurePage?(panel)
        panel.load(url, from: source)
        if source == .settings { entryURLs[ObjectIdentifier(panel)] = url }
        let page = SlotPage(view: panel, visibilityChanged: { [weak panel] shown in panel?.isShownInSlot = shown }, dropped: { [weak self, weak panel] in
            guard let panel else { return }
            panel.detach()
            self?.entryURLs[ObjectIdentifier(panel)] = nil
            self?.onPageDropped?(panel)
        })
        page.focus = { [weak panel] in panel?.focus() }
        page.isTyping = { [weak panel] in panel?.isTyping ?? false }
        page.reload = { [weak panel] in panel?.reload() }
        page.drawsOwnTextShadow = true
        return page
    }
    private func registerPlaylist() {
        host.register(SlotTabDescriptor(id: Self.playlist, title: "Playlist", symbol: "play.rectangle", singleton: true) { [weak self] _ in
            guard let self else { return nil }
            let page = SlotPage(view: playlistView)
            page.tools = { [weak self] in self?.playlistView.tools ?? [] }
            page.focus = { [weak self] in self?.playlistView.beginFilter() }
            page.isTyping = { [weak self] in self?.playlistView.isEditingFilter ?? false }
            page.filterEdited = { [weak self] in self?.playlistView.filterEdited($0) }
            page.filterCommand = { [weak self] in self?.playlistView.filterCommand($0) ?? false }
            page.filterClosed = { [weak self] in self?.playlistView.filterClosed() }
            page.filterEnded = { [weak self] in self?.playlistView.filterEnded() }
            return page
        })
        playlistView.onBeginFilter = { [weak self] in
            guard let self else { return }
            if !isPlaylistShown { togglePlaylist() }
            guard let edge = edge(showing: Self.playlist), host.isShown(edge), let capsule = host.capsule(edge) else { return }
            capsule.setVisible(true, animated: false)
            capsule.beginFilter(text: playlistView.filterText)
        }
        playlistView.onDismissFilter = { [weak self] in
            guard let self, let edge = edge(showing: Self.playlist) else { return }
            host.capsule(edge)?.endFilter()
        }
        playlistView.onToolsChanged = { [weak self] in self?.host.refreshContents() }
        playlistView.editingFilter = { [weak self] in
            guard let self, let edge = edge(showing: Self.playlist) else { return false }
            return host.capsule(edge)?.isEditingFilter ?? false
        }
    }
}
