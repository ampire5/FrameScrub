import AppKit
import FrameScrubCore

/// A full-file ruler. The outlined range moves with the page, the white marker
/// stays at the original player position, and the accent follows the selection.
@MainActor final class GridPositionView: NSView {
    var onJump: ((Double) -> Void)?
    private var duration = 0.0
    private var entry = 0.0
    private var focus = 0.0
    private var viewport = 0.0..<1.0
    private var displacement = 0.0
    private var preview: Double?
    private var canJump = false

    func display(duration: Double, entry: Double, focus: Double, range: Range<Double>, canJump: Bool) {
        self.duration = duration
        self.entry = entry
        self.focus = focus
        self.viewport = range
        self.canJump = canJump
        preview = nil
        let original = TimelinePositionText.clock(entry)
        toolTip = "White marker · opened at \(original)" + (canJump ? "\nClick or drag to jump" : "")
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("Selected \(TimelinePositionText.position(focus, duration: duration)), opened at \(original)")
        needsDisplay = true
    }

    func interpolate(from origin: LivingGridLayout?, fraction: CGFloat) {
        displacement = origin.map { $0.isProgram ? 0 : ($0.range.lowerBound - viewport.lowerBound) * fraction } ?? 0
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard duration > 0, bounds.width > 8 else { return }
        let width = bounds.width - 8
        func x(_ seconds: Double) -> CGFloat { 4 + width * min(1, max(0, seconds / duration)) }
        let y = floor(bounds.midY)
        let accent = FilmstripPlayhead.accent
        NSColor.white.withAlphaComponent(0.16).setFill()
        NSBezierPath(roundedRect: NSRect(x: 4, y: y - 2, width: width, height: 4), xRadius: 2, yRadius: 2).fill()
        let left = x(viewport.lowerBound + displacement)
        let right = x(viewport.upperBound + displacement)
        let selection = NSRect(x: left, y: y - 5, width: max(2, right - left), height: 10)
        let band = NSBezierPath(roundedRect: selection, xRadius: 3, yRadius: 3)
        accent.withAlphaComponent(0.22).setFill()
        band.fill()
        accent.withAlphaComponent(0.8).setStroke()
        band.stroke()
        for i in 1..<10 {
            NSColor.white.withAlphaComponent(0.5).setFill()
            NSRect(x: floor(4 + width * CGFloat(i) / 10), y: y - 2, width: 1, height: 4).fill()
        }
        NSColor.white.setFill()
        NSRect(x: round(x(entry)) - 1, y: y - 8, width: 2, height: 16).fill()
        let knob = NSBezierPath(ovalIn: NSRect(x: x(preview ?? (focus + displacement)) - 4, y: y - 4, width: 8, height: 8))
        accent.setFill()
        knob.fill()
        NSColor.black.setStroke()
        knob.stroke()
    }

    override func mouseDown(with event: NSEvent) { mouseDragged(with: event) }

    override func mouseDragged(with event: NSEvent) {
        guard canJump, bounds.width > 8 else { return }
        let x = convert(event.locationInWindow, from: nil).x
        preview = duration * min(1, max(0, (x - 4) / (bounds.width - 8)))
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let preview else { return }
        self.preview = nil
        needsDisplay = true
        onJump?(preview)
    }
}
