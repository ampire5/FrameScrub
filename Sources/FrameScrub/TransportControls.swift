import AppKit
import HomeChrome
import FrameScrubCore

/// Playback keeps pointer clicks on the video focus path while allowing explicit keyboard focus.
class PlaybackChromeButton: NSButton {
    override var acceptsFirstResponder: Bool { isEnabled && !isHiddenOrHasHiddenAncestor }
}

private final class TransportMenuButton: PlaybackChromeButton {
    override func accessibilityPerformShowMenu() -> Bool {
        guard isEnabled, !isHiddenOrHasHiddenAncestor else { return false }
        performClick(nil)
        return true
    }
}

/// Floating viewing controls. The parent owns reveal timing; every input stays in the capsule.
final class TransportControls: NSView, NSPopoverDelegate {
    var onPlay: (() -> Void)?
    var onBack: (() -> Void)?
    var onForward: (() -> Void)?
    var onToggleMute: (() -> Void)?
    var onVolume: ((Double) -> Void)?
    var onSpeed: ((Double) -> Void)?
    var onFullscreen: (() -> Void)?
    var onHighlights: (() -> Void)?
    var highlightsAnchor: NSView { highlights.isHidden ? more : highlights }
    var onVRCommand: ((Command) -> Void)?
    var makeVRMenu: (() -> NSMenu?)?
    var onHold: (() -> Void)?
    private static let width: CGFloat = 296
    static let compactWidth: CGFloat = 126
    private let plate = TransportControls.plate()
    private let audioPlate = TransportControls.plate()
    private let viewPlate = TransportControls.plate()
    private let play = TransportControls.button("play.fill", "Play / pause (Space)")
    private let back = TransportControls.button("gobackward.10", "Back 10 seconds")
    private let forward = TransportControls.button("goforward.10", "Forward 10 seconds")
    private let mute = TransportControls.button("speaker.wave.2.fill", "Mute")
    private let volume = TransportControls.button("chevron.down", "Volume")
    private let speed = PlaybackChromeButton(title: "1×", target: nil, action: nil)
    private let full = TransportControls.button("arrow.up.left.and.arrow.down.right", "Enter Full Screen")
    private let highlights = TransportControls.button("rectangle.grid.2x2", "Highlights")
    private let vr = TransportMenuButton(title: "VR", target: nil, action: nil)
    private let vr180 = PlaybackChromeButton(title: "180°", target: nil, action: nil)
    private let vr360 = PlaybackChromeButton(title: "360°", target: nil, action: nil)
    private let vrReset = TransportControls.button("viewfinder", "Reset VR view")
    private let vrEye = TransportControls.button("eye", "Switch VR eye")
    private let more = TransportMenuButton(title: "", target: nil, action: nil)
    private var hasVRMenu = false
    private var vrProjection: VRProjection?
    private var selectedEye: VREye?
    private weak var overflowFocusSource: NSButton?
    private let slider = NSSlider(value: 100, minValue: 0, maxValue: 100, target: nil, action: nil)
    private let popover = NSPopover()
    private var menuOpen = false
    private var paused: Bool?
    private var level: Int?
    private var muted: Bool?
    private var rate: Double?
    private var feedbackButton: NSButton?
    private var feedbackExpiry: DispatchWorkItem?
    var holding: Bool { menuOpen || popover.isShown }
    private var buttons: [NSButton] {
        [play, back, forward, mute, volume, speed, vr, vr180, vr360, vrReset, vrEye, highlights, full, more]
    }
    var keyboardButtons: [NSButton] { buttons.filter { !$0.isHidden } }
    var preferredWidth: CGFloat {
        more.isHidden ? Self.width + vrItems.reduce(0) { $0 + ($1.button.isHidden ? 0 : $1.stride) } : Self.compactWidth
    }
    private var vrItems: [(button: NSButton, stride: CGFloat)] { [(vr, 34), (vr180, 34), (vr360, 34), (vrReset, 30), (vrEye, 30)] }
    /// Actual capsule bounds in the timeline's coordinates.
    var occupiedRects: [NSRect] {
        guard let host = superview else { return [] }
        return [plate, audioPlate, viewPlate].filter { !$0.isHidden }.map { $0.convert($0.bounds, to: host) }
    }

    init() {
        super.init(frame: .zero)
        Chrome.Palette.overMedia.apply(to: self)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Playback controls")
        addSubview(plate)
        addSubview(audioPlate)
        addSubview(viewPlate)
        for button in buttons { addSubview(button) }
        let actions: [(NSButton, Selector)] = [(back, #selector(backClicked)), (play, #selector(playClicked)),
            (forward, #selector(forwardClicked)), (mute, #selector(muteClicked)), (volume, #selector(volumeClicked)),
            (speed, #selector(speedClicked)), (vr, #selector(vrClicked)), (full, #selector(fullClicked)),
            (highlights, #selector(highlightsClicked)), (more, #selector(moreClicked))]
        for (button, action) in actions { button.target = self; button.action = action; button.refusesFirstResponder = true }
        play.wantsLayer = true
        play.layer?.cornerRadius = Chrome.Radius.photo
        play.layer?.cornerCurve = .continuous
        play.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.08).cgColor
        speed.isBordered = false
        speed.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        speed.contentTintColor = Chrome.Palette.overMedia.text
        speed.toolTip = "Playback speed"
        speed.setAccessibilityLabel("Playback speed")
        vr.isBordered = false
        vr.font = .systemFont(ofSize: 11, weight: .semibold)
        vr.contentTintColor = Chrome.Palette.overMedia.text
        vr.toolTip = "VR viewing options"
        vr.setAccessibilityLabel("VR viewing options")
        vr.setAccessibilityRole(.menuButton)
        let moreLabel = "More playback controls"
        more.image = Self.image("ellipsis", moreLabel)
        more.isBordered = false
        more.contentTintColor = Chrome.Palette.overMedia.text
        more.toolTip = moreLabel
        more.setAccessibilityLabel(moreLabel)
        more.setAccessibilityRole(.menuButton)
        more.isHidden = true
        for (button, _) in vrItems { button.isHidden = true }
        for button in [vr180, vr360, vrReset, vrEye] {
            button.target = self
            button.action = #selector(vrShortcutClicked(_:))
            button.refusesFirstResponder = true
        }
        for button in [vr180, vr360] {
            button.isBordered = false
            button.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
            button.contentTintColor = Chrome.Palette.overMedia.text
            button.toolTip = "Use \(button.title) projection"
            button.wantsLayer = true
            button.layer?.cornerRadius = Chrome.Radius.photo
        }
        volume.font = .monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        volume.setAccessibilityHelp("Scroll to adjust volume. Click to open the slider.")
        mute.setAccessibilityHelp("Scroll to adjust volume. Click to toggle mute.")
        slider.target = self; slider.action = #selector(sliderMoved)
        slider.isContinuous = true
        slider.setAccessibilityLabel("Volume")
        let controller = NSViewController()
        controller.view = NSView(frame: NSRect(x: 0, y: 0, width: 154, height: 44))
        slider.frame = NSRect(x: 12, y: 12, width: 130, height: 20)
        controller.view.addSubview(slider)
        popover.contentViewController = controller
        popover.behavior = .transient
        popover.delegate = self
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    isolated deinit { feedbackExpiry?.cancel() }

    override func accessibilityChildren() -> [Any]? { keyboardButtons }

    override func layout() {
        super.layout()
        audioPlate.isHidden = !more.isHidden
        viewPlate.isHidden = !more.isHidden
        plate.frame = more.isHidden ? NSRect(x: 0, y: 0, width: 98, height: bounds.height) : bounds
        if !more.isHidden {
            for (i, button) in [back, play, forward, more].enumerated() {
                button.frame = NSRect(x: 4 + CGFloat(i * 30), y: 3, width: 28, height: 28)
            }
            return
        }
        func position(_ x: CGFloat, _ width: CGFloat) -> NSRect {
            NSRect(x: x, y: 3, width: width, height: 28)
        }
        for (i, button) in [back, play, forward].enumerated() { button.frame = position(5 + CGFloat(i * 30), 28) }
        audioPlate.frame = NSRect(x: 104, y: 0, width: 118, height: bounds.height)
        viewPlate.frame = NSRect(x: 228, y: 0, width: bounds.width - 228, height: bounds.height)
        mute.frame = position(109, 28)
        volume.frame = position(137, 36)
        speed.frame = position(177, 40)
        var x: CGFloat = 233
        for (button, stride) in vrItems where !button.isHidden {
            button.frame = position(x, stride - 2)
            x += stride
        }
        highlights.frame = position(x, 28)
        full.frame = position(x + 30, 28)
    }

    func updateVR(menuAvailable: Bool, format: VRFormat? = nil, eye currentEye: VREye = .left) {
        let projection = format?.projection
        let eye: VREye? = format.flatMap { $0.stereoLayout == .mono ? nil : currentEye }
        let needsRelayout = menuAvailable != hasVRMenu || (projection == nil) != (vrProjection == nil)
            || (eye == nil) != (selectedEye == nil)
        guard needsRelayout || projection != vrProjection || eye != selectedEye else { return }
        hasVRMenu = menuAvailable
        vrProjection = projection
        selectedEye = eye
        for (button, selected) in [(vr180, projection == .equirectangular180), (vr360, projection == .equirectangular360)] {
            button.layer?.backgroundColor = selected ? Chrome.Palette.overMedia.pressed.cgColor : nil
            button.setAccessibilityLabel("\(button.title) projection\(selected ? ", selected" : "")")
        }
        if let eye {
            let label = "Switch VR eye (\(eye == .left ? "Left" : "Right") shown)"
            vrEye.toolTip = label
            vrEye.setAccessibilityLabel(label)
        }
        if needsRelayout { superview?.needsLayout = true }
    }

    func fittingWidth(_ limit: CGFloat) -> CGFloat {
        var width = Self.width + (hasVRMenu ? 34 : 0)
        guard limit >= width else {
            showButtons([play, back, forward, more])
            return min(Self.compactWidth, limit)
        }
        var shown = [play, back, forward, mute, volume, speed, highlights, full]
        if hasVRMenu { shown.append(vr) }
        if vrProjection != nil {
            if limit >= width + 68 { shown += [vr180, vr360]; width += 68 }
            if limit >= width + 30 { shown.append(vrReset); width += 30 }
        }
        if selectedEye != nil, limit >= width + 30 { shown.append(vrEye); width += 30 }
        showButtons(shown)
        return width
    }

    private func showButtons(_ shown: [NSButton]) {
        let all = buttons
        let incoming = shown.filter(\.isHidden)
        let outgoing = all.filter { !$0.isHidden && !shown.contains($0) }
        guard !incoming.isEmpty || !outgoing.isEmpty else { return }
        let compact = shown.contains(more)
        if compact == more.isHidden, popover.isShown { popover.performClose(nil) }
        for button in incoming { button.isHidden = false }
        if let focus = window?.firstResponder as? NSButton, outgoing.contains(focus) {
            let replacement: NSButton
            if compact {
                overflowFocusSource = focus
                replacement = more
            } else if focus === more {
                if let source = overflowFocusSource, shown.contains(source) { replacement = source }
                else if let source = overflowFocusSource, shown.contains(vr), vrItems.contains(where: { $0.button === source }) {
                    replacement = vr
                } else { replacement = mute }
            } else {
                replacement = shown.contains(vr) ? vr : play
            }
            window?.makeFirstResponder(replacement)
        }
        for button in outgoing { button.isHidden = true }
        if !compact { overflowFocusSource = nil }
        needsLayout = true
    }

    @objc private func vrShortcutClicked(_ sender: NSButton) {
        switch sender {
        case vr180 where vrProjection != .equirectangular180: onVRCommand?(.vr180)
        case vr360 where vrProjection != .equirectangular360: onVRCommand?(.vr360)
        case vrReset: onVRCommand?(.zoomReset)
        case vrEye: onVRCommand?(.vrNextEye)
        default: break
        }
    }

    /// A seek can flash its own button while the capsule is visible.
    func acknowledgeSeek(seconds: Double) {
        let button = seconds < 0 ? back : forward
        clearFeedback()
        button.wantsLayer = true
        button.layer?.cornerRadius = Chrome.Radius.photo
        button.layer?.backgroundColor = Chrome.Palette.overMedia.pressed.cgColor
        feedbackButton = button
        let work = DispatchWorkItem { [weak self] in self?.clearFeedback() }
        feedbackExpiry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55, execute: work)
    }

    private func clearFeedback() {
        feedbackExpiry?.cancel(); feedbackExpiry = nil
        feedbackButton?.layer?.backgroundColor = nil
        feedbackButton = nil
    }
    func update(volume value: Double, muted: Bool, paused: Bool, speed: Double) {
        if self.paused != paused {
            let action = paused ? "Play" : "Pause"
            play.image = Self.image(paused ? "play.fill" : "pause.fill", action)
            play.setAccessibilityLabel(action)
            play.toolTip = action
            self.paused = paused
        }
        let level = Int(value.rounded())
        if slider.doubleValue != value { slider.doubleValue = value }
        if self.level != level || self.muted != muted {
            mute.image = Self.image(muted ? "speaker.slash.fill" : Feedback.volume(level).symbolName, muted ? "Unmute" : "Mute")
            mute.setAccessibilityLabel(muted ? "Unmute" : "Mute")
            mute.toolTip = muted ? "Unmute" : "Mute"
            self.level = level; self.muted = muted
        }
        if rate != speed {
            let title = String(format: "%g×", speed)
            self.speed.title = title
            self.speed.setAccessibilityLabel("Playback speed, \(title)")
            rate = speed
        }
    }

    func updateFullscreen(_ fullscreen: Bool) {
        let action = fullscreen ? "Exit Full Screen" : "Enter Full Screen"
        full.image = Self.image(fullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", action)
        full.toolTip = action
        full.setAccessibilityLabel(action)
    }
    private static func plate() -> NSView {
        let glass = NSVisualEffectView()
        glass.material = .hudWindow; glass.blendingMode = .withinWindow; glass.state = .active
        glass.wantsLayer = true; glass.layer?.cornerRadius = 12
        glass.layer?.borderWidth = 1
        glass.layer?.borderColor = Chrome.Palette.overMedia.rim.cgColor
        glass.layer?.cornerCurve = .continuous
        glass.layer?.masksToBounds = true
        let veil = NSView(frame: glass.bounds); veil.wantsLayer = true
        veil.layer?.backgroundColor = Chrome.Palette.overMedia.glassTint.cgColor
        veil.autoresizingMask = [.width, .height]
        glass.addSubview(veil)
        return glass
    }
    private static func image(_ symbol: String, _ label: String) -> NSImage {
        Icons.symbol(symbol, pointSize: 14, weight: .medium, description: label) ?? NSImage()
    }
    private static func button(_ symbol: String, _ label: String) -> NSButton {
        let button = PlaybackChromeButton(image: image(symbol, label), target: nil, action: nil)
        button.isBordered = false; button.contentTintColor = Chrome.Palette.overMedia.text
        button.toolTip = label; button.setAccessibilityLabel(label)
        return button
    }
    @objc private func playClicked() { onPlay?() }
    @objc private func backClicked() { onBack?() }
    @objc private func forwardClicked() { onForward?() }
    @objc private func muteClicked() { onToggleMute?() }
    @objc private func fullClicked() { onFullscreen?() }
    @objc private func highlightsClicked() { onHighlights?() }
    @objc private func sliderMoved() { onVolume?(slider.doubleValue) }
    @objc private func volumeClicked() {
        if popover.isShown { popover.performClose(nil); return }
        let anchor = more.isHidden ? volume : more
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
        onHold?()
    }
    func popoverDidClose(_ notification: Notification) { onHold?() }
    private func makeSpeedMenu() -> NSMenu {
        let menu = NSMenu(title: "Playback Speed")
        for value in [0.5, 0.75, 1, 1.25, 1.5, 2.0] {
            let item = NSMenuItem(title: String(format: "%g×", value), action: #selector(speedPicked(_:)), keyEquivalent: "")
            item.target = self; item.representedObject = value; item.state = value == rate ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    @objc private func speedClicked() { present(makeSpeedMenu(), from: speed) }
    @objc private func speedPicked(_ item: NSMenuItem) { if let value = item.representedObject as? Double { onSpeed?(value) } }
    @objc private func vrClicked() {
        guard let menu = makeVRMenu?() else { return }
        present(menu, from: vr)
    }

    func makeOverflowMenu() -> NSMenu {
        let menu = NSMenu(title: "More Playback Controls")
        menu.addItem(withTitle: mute.toolTip ?? "Mute", action: #selector(muteClicked), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Volume…", action: #selector(volumeClicked), keyEquivalent: "").target = self
        let speedItem = menu.addItem(withTitle: "Playback Speed", action: nil, keyEquivalent: "")
        speedItem.submenu = makeSpeedMenu()
        if hasVRMenu, let vrMenu = makeVRMenu?() {
            // The parent menu validates its submenu before the nested menu starts tracking.
            vrMenu.delegate?.menuNeedsUpdate?(vrMenu)
            let vrItem = menu.addItem(withTitle: "VR Viewing Options", action: nil, keyEquivalent: "")
            vrItem.submenu = vrMenu
        }
        menu.addItem(withTitle: "Highlights…", action: #selector(highlightsClicked), keyEquivalent: "").target = self
        menu.addItem(withTitle: full.toolTip ?? "Enter Full Screen", action: #selector(fullClicked), keyEquivalent: "").target = self
        return menu
    }

    @objc private func moreClicked() { present(makeOverflowMenu(), from: more) }

    private func present(_ menu: NSMenu, from button: NSButton) {
        menuOpen = true
        onHold?()
        defer { menuOpen = false; onHold?() }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY), in: button)
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard alphaValue > 0.01, let hit = super.hitTest(point), hit !== self else { return nil }
        return hit
    }
    override func mouseDown(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) {}
    private func isOverVolume(_ point: NSPoint) -> Bool {
        return !volume.isHidden && (mute.frame.contains(point) || volume.frame.contains(point))
    }

    @discardableResult func adjustVolume(by delta: Double, at point: NSPoint, precise: Bool) -> Bool {
        guard isOverVolume(point) else { return false }
        if delta.isFinite, delta != 0 {
            let change = precise ? delta * 0.2 : delta * 2
            onVolume?(min(slider.maxValue, max(slider.minValue, slider.doubleValue + change)))
        }
        return true
    }

    func handleVolumeScroll(_ event: NSEvent) -> Bool {
        let point = convert(event.locationInWindow, from: nil)
        guard alphaValue > 0.01, isOverVolume(point) else { return false }
        let delta = event.scrollingDeltaY
        if event.momentumPhase.isEmpty, abs(delta) >= abs(event.scrollingDeltaX) {
            adjustVolume(by: delta, at: point, precise: event.hasPreciseScrollingDeltas)
        }
        return true
    }

    override func scrollWheel(with event: NSEvent) { _ = handleVolumeScroll(event) }
}
