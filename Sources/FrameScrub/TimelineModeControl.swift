import AppKit
import FrameScrubCore
import HomeChrome

/// The film mode and its related controls share a single menu at narrow widths.
final class TimelineModeControl: NSVisualEffectView {
    private static let segmentWidth: CGFloat = 30
    private static let accessoryWidth: CGFloat = 25
    static let expandedWidth: CGFloat = 150
    static let compactWidth: CGFloat = 90
    var onSelect: ((TimelineFilmMode) -> Void)?
    var onSettings: (() -> Void)?
    var onPin: (() -> Void)?
    var onHold: (() -> Void)?
    private let segments = PlaybackModeSegments()
    private let settings = PlaybackChromeButton()
    private let pin = PlaybackChromeButton()
    private let menuButton = ModeMenuButton(title: "Timeline", target: nil, action: nil)
    private var mode = TimelineFilmMode.lens
    private var pinned = false
    private(set) var holding = false
    private var compact = false
    var keyboardControls: [NSControl] { compact ? [menuButton] : [segments, settings, pin] }

    private final class PlaybackModeSegments: NSSegmentedControl {
        override var acceptsFirstResponder: Bool { isEnabled && !isHiddenOrHasHiddenAncestor }
    }

    private final class ModeMenuButton: PlaybackChromeButton {
        override func accessibilityPerformShowMenu() -> Bool {
            guard isEnabled, !isHiddenOrHasHiddenAncestor else { return false }
            performClick(nil)
            return true
        }
    }

    init() {
        super.init(frame: .zero)
        material = .hudWindow; blendingMode = .withinWindow; state = .active
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true; layer?.cornerRadius = 12; layer?.masksToBounds = true
        let veil = NSView(); veil.wantsLayer = true
        veil.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.35).cgColor
        veil.autoresizingMask = [.width, .height]; addSubview(veil)
        segments.segmentCount = 3; segments.trackingMode = .selectOne; segments.segmentStyle = .rounded
        segments.refusesFirstResponder = true
        let modes: [(TimelineFilmMode, String, String)] = [
            (.lens, "viewfinder", "Enlarge frames near playback. Hover to preview, Shift-drag for precision."),
            (.segment, "rectangle.split.3x1", "Show nearby thumbnails at fixed time intervals"),
            (.overview, "arrow.left.and.right", "Show the entire video at an even scale"),
        ]
        for (mode, symbol, help) in modes {
            let image = Icons.symbol(symbol, pointSize: 11, description: mode.title)
                ?? NSImage(systemSymbolName: symbol, accessibilityDescription: mode.title)
            segments.setImage(image, forSegment: mode.rawValue)
            segments.setWidth(Self.segmentWidth, forSegment: mode.rawValue)
            segments.setToolTip("\(mode.title) — \(help)", forSegment: mode.rawValue)
        }
        segments.setAccessibilityLabel("Timeline view")
        segments.target = self; segments.action = #selector(selected)
        addSubview(segments); setMode(.lens)
        settings.image = Icons.symbol("slider.horizontal.3", pointSize: 11, description: "Filmstrip settings")
            ?? NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: "Filmstrip settings")
        settings.isBordered = false; settings.contentTintColor = .white
        settings.refusesFirstResponder = true; settings.toolTip = "Filmstrip settings"
        settings.setAccessibilityLabel("Filmstrip settings")
        settings.target = self; settings.action = #selector(openSettings); addSubview(settings)
        pin.setButtonType(.pushOnPushOff)
        pin.isBordered = false
        pin.contentTintColor = Chrome.Palette.overMedia.text
        pin.refusesFirstResponder = true
        pin.target = self
        pin.action = #selector(togglePin)
        addSubview(pin)
        menuButton.isBordered = false
        menuButton.refusesFirstResponder = true
        menuButton.font = .systemFont(ofSize: 11, weight: .medium)
        menuButton.image = Icons.symbol("chevron.down", pointSize: 9, weight: .semibold)
        menuButton.imagePosition = .imageTrailing
        menuButton.contentTintColor = Chrome.Palette.overMedia.text
        menuButton.setAccessibilityLabel("Timeline View")
        menuButton.setAccessibilityRole(.menuButton)
        menuButton.target = self
        menuButton.action = #selector(openModeMenu)
        menuButton.isHidden = true
        addSubview(menuButton)
        setMode(.lens)
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    func setMode(_ mode: TimelineFilmMode) {
        self.mode = mode
        segments.selectedSegment = mode.rawValue
        menuButton.setAccessibilityValue(mode.title)
        menuButton.toolTip = "Timeline View: \(mode.title)"
    }
    func setPinned(_ pinned: Bool) {
        self.pinned = pinned
        let label = pinTitle
        let symbol = pinned ? "pin.fill" : "pin"
        pin.state = pinned ? .on : .off
        pin.image = Icons.symbol(symbol, pointSize: 12, description: label)
            ?? NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        pin.toolTip = "\(label) (⇧⌘L)"
        pin.setAccessibilityLabel(label)
    }
    private var pinTitle: String { pinned ? "Unpin Filmstrip" : "Pin Filmstrip" }

    func setCompact(_ compact: Bool) {
        guard self.compact != compact else { return }
        let hadFocus = (window?.firstResponder as? NSView)?.isDescendant(of: self) == true
        self.compact = compact
        for view in [segments, settings, pin] as [NSView] { view.isHidden = compact }
        menuButton.isHidden = !compact
        if hadFocus { window?.makeFirstResponder(compact ? menuButton : segments) }
    }

    func handleArrow(_ event: NSEvent, responder: NSView) -> Bool {
        guard responder === segments, event.keyCode == 123 || event.keyCode == 124 else { return false }
        let direction = event.keyCode == 123 ? -1 : 1
        if let next = TimelineFilmMode(rawValue: mode.rawValue + direction) { onSelect?(next) }
        return true
    }

    @objc private func selected() {
        if let mode = TimelineFilmMode(rawValue: segments.selectedSegment) { onSelect?(mode) }
    }
    @objc private func openSettings() { onSettings?() }
    @objc private func togglePin() { onPin?() }
    @objc private func openModeMenu() {
        let menu = NSMenu(title: "Timeline View")
        for option in TimelineFilmMode.allCases {
            let item = menu.addItem(withTitle: option.title, action: #selector(pickMode(_:)), keyEquivalent: "")
            item.tag = option.rawValue
            item.target = self
            item.state = mode == option ? .on : .off
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Filmstrip Settings…", action: #selector(openSettings), keyEquivalent: "").target = self
        menu.addItem(withTitle: pinTitle, action: #selector(togglePin), keyEquivalent: "").target = self
        holding = true
        onHold?()
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: menuButton.bounds.maxY), in: menuButton)
        holding = false
        onHold?()
    }
    @objc private func pickMode(_ item: NSMenuItem) {
        if let mode = TimelineFilmMode(rawValue: item.tag) { onSelect?(mode) }
    }
    override func layout() {
        super.layout()
        segments.controlSize = .small
        let buttonWidth = Self.accessoryWidth
        menuButton.frame = bounds.insetBy(dx: 3, dy: 1)
        segments.frame = NSRect(x: 2, y: 1, width: max(1, bounds.width - 2 * buttonWidth - 4), height: bounds.height - 2)
        settings.frame = NSRect(x: bounds.width - 2 * buttonWidth - 1, y: 1, width: buttonWidth, height: bounds.height - 2)
        pin.frame = NSRect(x: settings.frame.maxX, y: 1, width: buttonWidth, height: bounds.height - 2)
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        alphaValue > 0.01 ? super.hitTest(point) : nil
    }
}
