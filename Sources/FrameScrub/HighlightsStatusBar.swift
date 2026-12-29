import AppKit
import FrameScrubCore
import HomeChrome

/// Real source time and program time stay visible even when the ordinary transport auto-hides.
final class HighlightsStatusBar: NSView {
    var onSettings: (() -> Void)?
    var onWatch: (() -> Void)?
    var onClose: (() -> Void)?
    private let text = NSTextField(labelWithString: "")
    private let settings = NSButton(title: "Highlights", target: nil, action: nil)
    private let watch = NSButton(title: "Watch from Here", target: nil, action: nil)
    private let close = NSButton(title: "", target: nil, action: nil)

    override init(frame: NSRect) {
        super.init(frame: frame)
        Chrome.Palette.overMedia.apply(to: self)
        wantsLayer = true
        layer?.backgroundColor = Chrome.Palette.overMedia.glassTint.cgColor
        layer?.cornerRadius = Chrome.Radius.photo
        layer?.cornerCurve = .continuous
        text.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        text.textColor = Chrome.Palette.overMedia.text
        text.lineBreakMode = .byTruncatingTail
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        close.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Cancel review")
        for (button, action) in [(settings, #selector(openSettings)), (watch, #selector(openOriginal)),
                                 (close, #selector(cancelReview))] {
            button.controlSize = .small
            button.target = self
            button.action = action
        }
        close.toolTip = "Cancel review (Esc)"
        watch.toolTip = "Watch from Here (Return)"
        let row = NSStackView(views: [settings, text, watch, close])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
        ])
    }

    required init?(coder: NSCoder) { nil }

    private var display: (second: Int, remaining: Int, span: Int, count: Int, note: String?)?

    func update(seconds: Double, remaining: Double, span: Int, count: Int, note: String?, replayCamera: String? = nil) {
        let replay = replayCamera != nil
        if settings.isHidden != replay {
            settings.isHidden = replay
            watch.isHidden = replay
            close.toolTip = replay ? "Return to the original camera (Esc)" : "Cancel review (Esc)"
            display = nil
        }
        let value = (Int(max(0, seconds)), Int(max(0, remaining).rounded(.up)), span, count, note)
        if let display, display == value { return }
        display = value
        let time = TimelinePositionText.clock(Double(value.0))
        let left = TimelinePositionText.clock(Double(value.1))
        text.stringValue = [replayCamera.map { "Replay · \($0)" } ?? "\(time) source", "\(left) left",
                            replay ? "Esc to return" : "\(span)/\(count)", note].compactMap { $0 }
            .joined(separator: "  ·  ")
    }

    @objc private func openSettings() { onSettings?() }
    @objc private func openOriginal() { onWatch?() }
    @objc private func cancelReview() { onClose?() }
}
