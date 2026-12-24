import AppKit
import FrameScrubCore

/// The handle tracks window coordinates while the bar itself changes height.
final class FilmstripGrip: NSButton {
    var onResize: ((CGFloat, Bool) -> Void)?
    var onToggle: (() -> Void)?
    private var start: CGFloat?
    private var moved = false

    init() {
        super.init(frame: .zero)
        isBordered = false
        title = ""
        target = self
        action = #selector(toggle)
        toolTip = "Drag to resize the filmstrip. Double-click to reset the height."
        setAccessibilityLabel("Reset filmstrip height")
        setAccessibilityHelp(toolTip)
    }

    required init?(coder: NSCoder) { fatalError("not used") }
    override var acceptsFirstResponder: Bool { !isHiddenOrHasHiddenAncestor }
    @objc private func toggle() { onToggle?() }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.68).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 2), xRadius: 7, yRadius: 7).fill()
        NSColor.white.withAlphaComponent(start == nil ? 0.76 : 1).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 21, dy: 7), xRadius: 2, yRadius: 2).fill()
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeUpDown) }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { toggle(); return }
        start = event.locationInWindow.y
        moved = false
        needsDisplay = true
        onResize?(0, false)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let delta = event.locationInWindow.y - start
        guard moved || abs(delta) >= 2 else { return }
        moved = true
        onResize?(delta, false)
    }

    override func mouseUp(with event: NSEvent) {
        guard let start else { return }
        cancel()
        onResize?(moved ? event.locationInWindow.y - start : 0, true)
    }

    func cancel() {
        start = nil
        needsDisplay = true
    }
}
