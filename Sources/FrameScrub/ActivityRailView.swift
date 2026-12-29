import AppKit
import FrameScrubCore

/// A separate hit surface below the normal seek track.
@MainActor
final class ActivityRailView: NSView {
    var map: ActivityMap? {
        didSet {
            projection = nil
            needsDisplay = true
            let hasPeaks = map?.peaks.isEmpty == false
            setAccessibilityEnabled(hasPeaks)
            setAccessibilityValue(coverageDescription)
            toolTip = coverageDescription
            if let hovered, map?.peaks.contains(hovered) != true {
                closePreview()
            }
        }
    }

    var onSelect: ((ActivityPeak) -> Void)?
    var onPrevious: (() -> Void)?
    var onNext: (() -> Void)?
    var previewImage: ((Double) -> CGImage?)?
    private var projection: ActivityProjection?
    private var hovered: ActivityPeak?
    private var popover: NSPopover?

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        setAccessibilityLabel("Image activity")
        setAccessibilityHelp("Left and right arrow go to the previous or next event. Gaps are unmeasured.")
        isHidden = true
    }

    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { !isHidden && map?.peaks.isEmpty == false }
    override var focusRingMaskBounds: NSRect { bounds }

    override var isHidden: Bool {
        didSet {
            if isHidden { closePreview() }
            setAccessibilityHidden(isHidden)
        }
    }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: 2, yRadius: 2).fill()
    }

    override func becomeFirstResponder() -> Bool {
        setKeyboardFocusRingNeedsDisplay(bounds)
        return true
    }

    override func resignFirstResponder() -> Bool {
        setKeyboardFocusRingNeedsDisplay(bounds)
        return true
    }

    override func updateTrackingAreas() {
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow,
                                                            .inVisibleRect], owner: self))
        super.updateTrackingAreas()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let map, bounds.width > 0, bounds.height > 0 else { return }
        let columns = projected(for: map).columns
        let width = bounds.width / CGFloat(max(1, columns.count))
        let paint = NSColor.systemOrange
        for (index, column) in columns.enumerated() where column.coverage > 0 || column.peak != nil {
            let score = max(column.intensity, column.peak?.score ?? 0)
            let height = max(1, CGFloat(score) * bounds.height)
            let color = score > 0
                ? paint.withAlphaComponent(0.30 + 0.65 * score)
                : NSColor(white: 1, alpha: 0.32 * column.coverage)
            color.setFill()
            NSRect(x: CGFloat(index) * width, y: 0, width: width, height: height).fill()
        }
        drawGapLabel(columns, columnWidth: width)
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }

    override func mouseMoved(with event: NSEvent) {
        if let peak = peak(at: convert(event.locationInWindow, from: nil)) { showPreview(peak) }
        else { closePreview() }
    }

    override func mouseExited(with event: NSEvent) { closePreview() }

    override func mouseDown(with event: NSEvent) {
        guard let peak = peak(at: convert(event.locationInWindow, from: nil)) else { return }
        closePreview()
        onSelect?(peak)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 123, accessibilityPerformDecrement() { return }
        if event.keyCode == 124, accessibilityPerformIncrement() { return }
        super.keyDown(with: event)
    }

    override func accessibilityPerformIncrement() -> Bool {
        guard acceptsFirstResponder, let onNext else { return false }
        onNext()
        return true
    }

    override func accessibilityPerformDecrement() -> Bool {
        guard acceptsFirstResponder, let onPrevious else { return false }
        onPrevious()
        return true
    }

    func closePreview() {
        guard hovered != nil else { return }
        hovered = nil
        popover?.close()
        toolTip = coverageDescription
    }

    private var coverageDescription: String? {
        guard let map else { return nil }
        let coverage = map.coverage.formatted(.percent.precision(.fractionLength(0)))
        return "\(coverage) measured. Gaps are unmeasured."
    }

    private func drawGapLabel(_ columns: [ActivityProjection.Column], columnWidth: CGFloat) {
        guard bounds.height >= 10 else { return }
        let label = "Unmeasured" as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .foregroundColor: NSColor(white: 1, alpha: 0.77),
            .font: NSFont.systemFont(ofSize: 9)
        ]
        let size = label.size(withAttributes: attributes)
        var start: Int?
        for (index, column) in columns.enumerated() {
            guard column.coverage == 0, column.peak == nil else {
                start = nil
                continue
            }
            if start == nil { start = index }
            if let start, CGFloat(index + 1 - start) * columnWidth >= size.width + 8 {
                label.draw(at: CGPoint(x: CGFloat(start) * columnWidth + 4, y: (bounds.height - size.height) / 2),
                           withAttributes: attributes)
                return
            }
        }
    }

    private func projected(for map: ActivityMap) -> ActivityProjection {
        let count = max(1, min(2048, Int(bounds.width / 2)))
        if let projection, projection.columns.count == count { return projection }
        let updated = map.projection(in: 0..<map.duration, columns: count)
        projection = updated
        return updated
    }

    private func peak(at point: NSPoint) -> ActivityPeak? {
        guard let map, map.duration > 0, bounds.width > 0, bounds.contains(point) else { return nil }
        let columns = projected(for: map).columns
        guard !columns.isEmpty else { return nil }
        let x = point.x / bounds.width
        let index = min(columns.count - 1, Int(x * CGFloat(columns.count)))
        let time = Double(x) * map.duration
        return columns[max(0, index - 2)...min(columns.count - 1, index + 2)]
            .compactMap(\.peak).min { abs($0.time - time) < abs($1.time - time) }
    }

    private func showPreview(_ peak: ActivityPeak) {
        guard hovered != peak, let map, map.duration > 0, window?.occlusionState.contains(.visible) == true else { return }
        hovered = peak
        toolTip = nil
        let time = TimelinePositionText.position(peak.time, duration: map.duration)
        let reason: String
        switch peak.reason {
        case .pictureChange: reason = "Picture change"
        case .sceneCut: reason = "Likely scene cut"
        case .lightingChange: reason = "Lighting change"
        }
        let preview = previewImage?(peak.time)
        let content = NSViewController()
        let title = NSTextField(labelWithString: "\(time) · \(reason)")
        title.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.spacing = 5
        stack.edgeInsets = NSEdgeInsets(top: 7, left: 8, bottom: 7, right: 8)
        if let preview {
            let image = NSImageView(image: NSImage(cgImage: preview, size: .zero))
            image.imageScaling = .scaleProportionallyDown
            let height = min(164, CGFloat(preview.height))
            image.heightAnchor.constraint(equalToConstant: height).isActive = true
            stack.addArrangedSubview(image)
        }
        stack.addArrangedSubview(title)
        content.view = stack
        let popover = popover ?? NSPopover()
        popover.appearance = NSAppearance(named: .darkAqua)
        popover.behavior = .applicationDefined
        popover.animates = false
        popover.contentViewController = content
        popover.contentSize = NSSize(width: max(175, stack.fittingSize.width), height: stack.fittingSize.height)
        self.popover = popover
        let x = bounds.width * CGFloat(peak.time / map.duration)
        popover.show(relativeTo: NSRect(x: x, y: 0, width: 1, height: bounds.height), of: self, preferredEdge: .maxY)
    }
}
