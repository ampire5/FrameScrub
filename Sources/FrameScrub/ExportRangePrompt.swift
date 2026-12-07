import AppKit
import FrameScrubCore

/// An export can set its range without taking the video or timeline away from the user.
final class ExportRangePrompt: NSView {
    enum Step: Equatable {
        case start
        case end(seconds: Double)
        case review
    }

    let onSetPoint: () -> Void
    let onReview: () -> Void
    let onDismiss: () -> Void

    private let title = NSTextField(labelWithString: "Export A–B frames")
    private let instruction = NSTextField(wrappingLabelWithString: "")
    private let start = NSButton(title: "Set Start", target: nil, action: nil)
    private let end = NSButton(title: "Set End", target: nil, action: nil)
    private let review = NSButton(title: "Review Export…", target: nil, action: nil)
    private var step: Step?
    private var compact = false

    init(onSetPoint: @escaping () -> Void, onReview: @escaping () -> Void, onDismiss: @escaping () -> Void) {
        self.onSetPoint = onSetPoint
        self.onReview = onReview
        self.onDismiss = onDismiss
        super.init(frame: .zero)
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.10, alpha: 0.96).cgColor
        layer?.cornerRadius = 12
        layer?.cornerCurve = .continuous
        let shadow = NSShadow()
        shadow.shadowColor = NSColor(white: 0, alpha: 0.30)
        shadow.shadowBlurRadius = 10
        shadow.shadowOffset = NSSize(width: 0, height: -3)
        self.shadow = shadow

        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.textColor = NSColor(white: 0.96, alpha: 1)
        instruction.font = .systemFont(ofSize: 12)
        instruction.textColor = NSColor(white: 0.70, alpha: 1)
        instruction.maximumNumberOfLines = 2
        instruction.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        for button in [start, end, review] {
            button.target = self
            button.action = #selector(activate(_:))
            button.bezelStyle = .rounded
        }
        start.toolTip = "Set the start at the current frame (Return)"
        end.toolTip = "Set the end at the current frame (Return)"
        review.toolTip = "Review the export settings (Return)"

        let dismiss = NSButton(title: "Dismiss", target: self, action: #selector(dismissPrompt))
        dismiss.bezelStyle = .rounded
        dismiss.toolTip = "Dismiss range selection (Esc)"
        let actions = NSStackView(views: [start, end, review, dismiss])
        actions.spacing = 6
        let stack = NSStackView(views: [title, instruction, actions])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.setCustomSpacing(8, after: instruction)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            instruction.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(_ step: Step) {
        guard self.step != step else { return }
        self.step = step
        updatePresentation(step)
        if NSWorkspace.shared.isVoiceOverEnabled {
            NSAccessibility.post(element: NSApplication.shared, notification: .announcementRequested,
                                 userInfo: [.announcement: instruction.stringValue,
                                            .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
    }

    func setCompact(_ compact: Bool) {
        guard self.compact != compact else { return }
        self.compact = compact
        title.isHidden = compact
        if let step { updatePresentation(step) }
    }

    private func updatePresentation(_ step: Step) {
        start.isHidden = step == .review || (compact && step != .start)
        end.isHidden = step == .review || (compact && step == .start)
        review.isHidden = step != .review
        start.isEnabled = step == .start
        end.isEnabled = !start.isEnabled && step != .review
        instruction.stringValue = switch step {
        case .start: compact ? "Choose the first frame." : "Move to the start of the range, then press Return."
        case let .end(seconds): compact ? "Choose the last frame."
            : "Start \(FrameNaming.timecode(seconds)). Move to the end, then press Return."
        case .review: compact ? "Range set." : "Range set. Press Return to review the export."
        }
    }

    func performPrimary() {
        guard let step else { return }
        switch step {
        case .start, .end: onSetPoint()
        case .review: onReview()
        }
    }

    @objc private func activate(_ sender: NSButton) {
        if sender === review { onReview() }
        else { onSetPoint() }
    }

    @objc private func dismissPrompt() { onDismiss() }
}
