import AppKit
import FrameScrubCore
import HomeScreenKit

/// Prepares one window's Recent toolbar between events. No listing or picture subscription starts here.
@MainActor final class HomeReturnPreparation {
    let source: FrameScrubHomeSource
    private(set) var home: HomeView?
    private var browser: HomeBrowserView?
    private var stagingWindow: NSWindow?
    private var timer: Timer?
    private var initialItems: InitialItems?
    private var pending: [(Int, NSToolbarItem.Identifier)] = []
    private var nextItem = 0
    private var inserted: Set<Int> = []

    private enum Step { case browser, items, layoutItem, window, attach, split, tabs, done }
    private var step = Step.browser

    init(source: FrameScrubHomeSource) {
        self.source = source
    }

    // File probing is already on its worker. The detached browser and split can be reused even
    // when Close arrives as soon as the first frame is decoded.
    func beginOpening(in window: NSWindow) {
        guard window.isVisible, !window.isMiniaturized, !NSApp.isHidden, step != .done else { return }
        if step == .browser { advance(in: window) }
        if browser != nil, home == nil {
            home = HomeView(source: source)
            home?.fileTabsEnabled = true
        }
    }

    func schedule(in window: NSWindow) {
        guard timer == nil, step != .done else { return }
        // One pending slice; default mode leaves mouse tracking and modal loops alone.
        let timer = Timer(timeInterval: 0.001, repeats: false) { [weak self, weak window] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.timer = nil
                guard let window, window.isVisible, !window.isMiniaturized, window.occlusionState.contains(.visible) else { return }
                if StartupTrace.enabled {
                    let current = self.step, cpu = StartupTrace.threadCPU(), wall = Date()
                    self.advance(in: window)
                    StartupTrace.cost("prepare Home \(current)", cpu: cpu, wall: wall)
                } else {
                    self.advance(in: window)
                }
                self.schedule(in: window)
            }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .default)
    }

    private func advance(in window: NSWindow) {
        switch step {
        case .browser:
            source.preparingRecent = true
            let browser = HomeBrowserView(source: source)
            source.preparingRecent = false
            // A released kit without browser preparation still supports the ordinary presentation path.
            guard source.preparedBrowser === browser else {
                step = .done
                pause()
                return
            }
            self.browser = browser
            step = .window
        case .items:
            insertNext()
            step = .layoutItem
        case .layoutItem:
            stagingWindow?.layoutIfNeeded()
            step = nextItem == pending.count ? .split : .items
        case .window:
            let stage = NSWindow(contentRect: NSRect(origin: .zero, size: window.frame.size),
                                 styleMask: [.titled, .fullSizeContentView, .resizable], backing: .buffered, defer: false)
            stage.isExcludedFromWindowsMenu = true
            stage.collectionBehavior = [.transient, .ignoresCycle]
            stage.autorecalculatesKeyViewLoop = true
            stage.titleVisibility = .hidden
            stage.titlebarAppearsTransparent = true
            stagingWindow = stage
            step = .attach
        case .attach:
            guard let toolbar = browser?.nsToolbar, let delegate = toolbar.delegate else { step = .split; return }
            let ids = delegate.toolbarDefaultItemIdentifiers?(toolbar) ?? []
            let proxy = InitialItems(delegate: delegate, allowed: ids)
            initialItems = proxy
            inserted = Set(ids.indices.filter { proxy.ids.contains(ids[$0]) })
            // Start at the search end, which costs the most on first layout. Preserve the final toolbar order.
            pending = ids.enumerated().filter { !inserted.contains($0.offset) }.map { ($0.offset, $0.element) }.reversed()
            toolbar.delegate = proxy
            stagingWindow?.toolbar = toolbar
            stagingWindow?.layoutIfNeeded()
            step = pending.isEmpty ? .split : .items
        case .split:
            if home == nil { home = HomeView(source: source) }
            step = .tabs
        case .tabs:
            home?.fileTabsEnabled = true
            finish()
        case .done:
            pause()
        }
    }

    private func insertNext() {
        let (index, id) = pending[nextItem]
        nextItem += 1
        let position = inserted.filter { $0 < index }.count
        inserted.insert(index)
        browser?.nsToolbar.insertItem(withItemIdentifier: id, at: position)
    }

    func pause() {
        timer?.invalidate()
        timer = nil
    }

    func cancel() {
        pause()
        step = .done
        stagingWindow?.toolbar = nil
        stagingWindow = nil
    }

    func finish() {
        step = .done
        pause()
        stagingWindow?.toolbar = nil
        while nextItem < pending.count { insertNext() }
        if let proxy = initialItems { browser?.nsToolbar.delegate = proxy.delegate }
        stagingWindow = nil
    }
}

/// AppKit sizes an initially empty toolbar row, then each native control as it is inserted.
@MainActor private final class InitialItems: NSObject, NSToolbarDelegate {
    let ids: [NSToolbarItem.Identifier]
    let delegate: NSToolbarDelegate
    let allowed: [NSToolbarItem.Identifier]

    init(delegate: NSToolbarDelegate, allowed: [NSToolbarItem.Identifier]) {
        self.delegate = delegate
        self.allowed = allowed
        ids = allowed.filter { $0 == .flexibleSpace || $0 == .space || $0 == .sidebarTrackingSeparator }
    }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { ids }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { allowed }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        delegate.toolbar?(toolbar, itemForItemIdentifier: id, willBeInsertedIntoToolbar: flag)
    }
}
