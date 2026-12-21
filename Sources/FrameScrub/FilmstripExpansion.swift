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
        toolTip = "Drag to resize the filmstrip. Double-click to toggle the second row."
        setAccessibilityLabel("Toggle second filmstrip row")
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

/// A second row shows half-step samples around the playhead, including at either endpoint.
struct FilmstripExpansion {
    static let gripHeight: CGFloat = 18
    static let rowHeight: CGFloat = 68
    let rect: NSRect
    let times: [Double]

    init(rect: NSRect, time: Double, duration: Double, interval: Double) {
        self.rect = rect
        guard !rect.isEmpty, duration.isFinite, duration > 0, time.isFinite else { times = []; return }
        let count = min(TimelineFilmLayout.maximumExpansionCells, max(1, Int(rect.width / 108) | 1))
        let step = min(interval, duration / Double(count))
        guard step > 0 else { times = []; return }
        let start = min(max(0, floor(time / step) - Double(count / 2)), max(0, floor(duration / step) - Double(count)))
        times = (0..<count).map { (start + Double($0) + 0.5) * step }
    }

    func sample(at point: NSPoint) -> Double? {
        guard rect.contains(point), !times.isEmpty else { return nil }
        return times[min(times.count - 1, Int((point.x - rect.minX) / rect.width * CGFloat(times.count)))]
    }

    @MainActor func draw(geometry: DisplayGeometry, hover: Double?, crop: Double, stretch: Double,
                         image: (Double) -> (NSImage?, Bool)) {
        guard !times.isEmpty else { return }
        let pitch = rect.width / CGFloat(times.count)
        for (i, time) in times.enumerated() {
            let box = NSRect(x: rect.minX + CGFloat(i) * pitch + 1, y: rect.minY + 2,
                             width: max(1, pitch - 2), height: max(1, rect.height - 4))
            let (picture, approximate) = image(time)
            if let picture {
                NSGraphicsContext.saveGraphicsState()
                NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).addClip()
                FilmstripThumbnail.draw(picture, geometry: geometry, in: box, opacity: 1,
                                        cropSides: true, cropAmount: crop, stretch: stretch, alignBottom: true)
                NSGraphicsContext.restoreGraphicsState()
            } else {
                FilmstripThumbnail.drawBackground(in: box)
            }
            if time == hover {
                NSColor.systemOrange.setStroke()
                let path = NSBezierPath(roundedRect: box.insetBy(dx: 1, dy: 1), xRadius: 3, yRadius: 3)
                path.lineWidth = 2
                path.stroke()
            }
            guard box.height >= 26, box.width >= 65 else { continue }
            let text = ((approximate && picture != nil ? "≈ " : "") + TimelinePositionText.clock(time)) as NSString
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium), .foregroundColor: NSColor.white
            ]
            let size = text.size(withAttributes: attributes)
            guard size.width + 12 < box.width else { continue }
            let label = NSRect(x: box.minX + 4, y: box.minY + 3, width: size.width + 8, height: size.height + 4)
            NSColor.black.withAlphaComponent(0.74).setFill()
            NSBezierPath(roundedRect: label, xRadius: 4, yRadius: 4).fill()
            text.draw(at: NSPoint(x: label.minX + 4, y: label.minY + 2), withAttributes: attributes)
        }
    }
}
