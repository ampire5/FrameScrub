import AppKit

/// Follows the visible video area, leaving room for the same controls as the feedback HUD.
final class SubtitleOverlay: NSView {
    private let label = NSTextField(wrappingLabelWithString: "")
    var clearance: CGFloat = 16 {
        didSet { if clearance != oldValue, !isHidden { needsLayout = true } }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        isHidden = true
        label.textColor = .white
        label.alignment = .center
        label.maximumNumberOfLines = 4
        label.drawsBackground = true
        label.backgroundColor = NSColor(white: 0.04, alpha: 0.8)
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ text: String) {
        label.stringValue = text
        isHidden = text.isEmpty
        if !isHidden { needsLayout = true }
    }

    override func layout() {
        super.layout()
        guard !isHidden, let cell = label.cell else { return }
        label.font = .systemFont(ofSize: min(36, max(16, bounds.width / 48)), weight: .medium)
        let size = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: bounds.width * 0.86, height: bounds.height))
        let width = min(bounds.width, ceil(size.width) + 12)
        let y = min(max(0, bounds.height - size.height), max(clearance + 6, bounds.height * 0.06))
        label.frame = NSRect(x: floor((bounds.width - width) / 2), y: y, width: width, height: ceil(size.height))
    }
}
