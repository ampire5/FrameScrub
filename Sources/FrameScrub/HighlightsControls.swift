import AppKit
import FrameScrubCore
import HomeChrome

/// A draft for the host's Highlights popover. Editing the draft does not start playback.
final class HighlightsControls: NSViewController, NSTextFieldDelegate {
    enum Program: Int { case pulse, flow }
    enum Presentation: Int { case video, grid, conveyor }
    enum Sampling: Int { case budget, interval }

    struct Configuration: Equatable {
        var program: Program = .pulse
        var presentation: Presentation = .video
        var sampling: Sampling = .budget
        var budgetSeconds = 420.0
        var spacing = 30.0
        var length = 2.0
    }

    struct Estimate: Equatable {
        let count: Int
        let duration: Double
    }

    enum CameraSelection: Equatable {
        case off
        case automatic
        case camera(Int)
    }

    enum DirectorState: Equatable {
        case unavailable
        case discoverable
        case checking
        case ready(cameras: [String], selection: CameraSelection)
    }

    struct Status: Equatable {
        var sourceDuration: Double?
        var selectedDuration: Double?
        var estimate: Estimate?
        var analysisCoverage: Double?
        var heatmapEnabled = false
        var canAnalyzeMore = false
        var autoAnalyze = false
        var director: DirectorState = .unavailable
        var problem: String?
        var isReviewing = false
        var canReplay = false
    }

    enum Action {
        case start(Configuration)
        case openGrid
        case choosePresentation(Presentation)
        case setHeatmap(Bool)
        case analyzeMore
        case autoAnalyze(Bool)
        case openMosaic
        case instantReplay
        case openAtlas
        case discoverCameras
        case chooseCamera(CameraSelection)
    }

    var onDraftChanged: ((Configuration) -> Void)?
    var onAction: ((Action) -> Void)?
    private(set) var configuration = Configuration()
    private var status = Status()
    private var intervalSpacing: Bool { configuration.program == .pulse && configuration.sampling == .interval }
    private static let width: CGFloat = 332
    private static let horizontalInset: CGFloat = 14

    private let mode = NSSegmentedControl(labels: ["Pulse", "Flow"], trackingMode: .selectOne,
                                          target: nil, action: nil)
    private let presentation = NSSegmentedControl(labels: ["Video", "Grid", "Conveyor"], trackingMode: .selectOne,
                                                  target: nil, action: nil)
    private let sampling = NSSegmentedControl(labels: ["Budget", "Interval"], trackingMode: .selectOne,
                                              target: nil, action: nil)
    private let amountTitle = NSTextField(labelWithString: "Minutes")
    private let amount = NSTextField()
    private let length = NSTextField()
    private let sourceSummary = NSTextField(labelWithString: "")
    private let estimateSummary = NSTextField(labelWithString: "")
    private let notice = NSTextField(wrappingLabelWithString: "")
    private let grid = NSButton(title: "Browse Grid", target: nil, action: nil)
    private let start = NSButton(title: "Start Review", target: nil, action: nil)
    private let heatmap = NSButton(checkboxWithTitle: "Activity on Timeline", target: nil, action: nil)
    private let analyze = NSButton(title: "Analyze More", target: nil, action: nil)
    private let replay = NSButton(title: "Instant Replay", target: nil, action: nil)
    private let atlas = NSButton(title: "Scene Atlas", target: nil, action: nil)
    private let mosaic = NSButton(title: "Camera Mosaic", target: nil, action: nil)
    private let automatic = NSButton(checkboxWithTitle: "Analyze while paused", target: nil, action: nil)
    private let discover = NSButton(title: "Find Pair…", target: nil, action: nil)
    private let camera = NSPopUpButton(frame: .zero, pullsDown: false)
    private lazy var directorRow = Self.row([Self.label("Camera"), NSView(), discover, camera])
    private var cameraNames: [String] = []
    private var contentStack: NSStackView?

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: Self.width, height: 296))
        Chrome.Palette.overMedia.apply(to: root)
        root.wantsLayer = true
        root.layer?.backgroundColor = Chrome.Palette.overMedia.glassTint.cgColor

        for (control, title) in [(mode, "Review program"), (presentation, "Presentation"), (sampling, "Pulse sampling")] {
            control.target = self
            control.action = #selector(segmentChanged(_:))
            control.controlSize = .small
            control.setAccessibilityLabel(title)
            control.segmentStyle = .rounded
        }
        mode.setToolTip("Flow uses changes in the picture. Experimental.", forSegment: Program.flow.rawValue)

        amountTitle.textColor = Chrome.Palette.overMedia.text
        amountTitle.font = .systemFont(ofSize: 12)
        for (field, title) in [(amount, "Minutes"), (length, "Clip length in seconds")] {
            field.bezelStyle = .roundedBezel
            field.alignment = .right
            field.controlSize = .small
            field.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            field.delegate = self
            field.setAccessibilityLabel(title)
            field.widthAnchor.constraint(equalToConstant: 64).isActive = true
        }

        for (button, action) in [(atlas, #selector(openAtlas)), (replay, #selector(instantReplay)),
                                 (grid, #selector(openGrid)), (start, #selector(startReview)),
                                 (heatmap, #selector(toggleHeatmap)), (analyze, #selector(analyzeMore)),
                                 (automatic, #selector(toggleAutomatic)), (mosaic, #selector(openMosaic)),
                                 (discover, #selector(discoverCameras))] {
            button.target = self
            button.action = action
            button.controlSize = .small
        }
        atlas.toolTip = "Browse visually similar moments in this file (⌃⇧A)"
        replay.toolTip = "Replay up to five seconds from the other camera and return (⌃⇧R)"
        mosaic.toolTip = "Compare two synchronized camera files in this folder"
        automatic.toolTip = "Measure more of this video while paused and visible. Stops when the file closes."
        start.keyEquivalent = "\r"
        camera.target = self
        camera.action = #selector(selectCamera)
        camera.controlSize = .small
        camera.setAccessibilityLabel("Review camera")

        for label in [sourceSummary, estimateSummary, notice] {
            label.font = .systemFont(ofSize: 11)
            label.textColor = Chrome.Palette.overMedia.secondaryText
        }
        notice.maximumNumberOfLines = 2
        let heading = Self.label("Highlights")
        heading.font = .systemFont(ofSize: 14, weight: .semibold)
        let separator = NSBox()
        separator.boxType = .separator
        let rows: [NSView] = [
            Self.row([heading, NSView(), atlas, grid]),
            Self.row([Self.label("Program"), NSView(), mode]),
            Self.row([Self.label("View"), NSView(), presentation]),
            Self.row([Self.label("Sampling"), NSView(), sampling]),
            Self.row([amountTitle, amount, NSView(), Self.label("Clip (s)"), length]),
            Self.row([sourceSummary, NSView(), estimateSummary]),
            separator,
            Self.row([heatmap, NSView(), analyze]),
            Self.row([automatic, NSView()]),
            directorRow,
            notice,
            Self.row([mosaic, replay, NSView(), start]),
        ]
        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 7
        stack.detachesHiddenViews = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Self.horizontalInset),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Self.horizontalInset),
        ] + rows.map { $0.widthAnchor.constraint(equalToConstant: Self.width - Self.horizontalInset * 2) })
        contentStack = stack
        view = root
        showDraft()
        showStatus()
    }

    func update(configuration: Configuration, status: Status) {
        let draftChanged = self.configuration != configuration
        let statusChanged = self.status != status
        self.configuration = configuration
        self.status = status
        guard isViewLoaded else { return }
        if draftChanged { showDraft() }
        if draftChanged || statusChanged { showStatus() }
    }

    private static func label(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 12)
        label.textColor = Chrome.Palette.overMedia.text
        return label
    }

    private static func row(_ fields: [NSView]) -> NSStackView {
        let row = NSStackView(views: fields)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        return row
    }

    private func showDraft() {
        mode.selectedSegment = configuration.program.rawValue
        presentation.selectedSegment = configuration.presentation.rawValue
        sampling.selectedSegment = intervalSpacing ? Sampling.interval.rawValue : Sampling.budget.rawValue
        amountTitle.stringValue = intervalSpacing ? "Every (s)" : "Minutes"
        amount.setAccessibilityLabel(intervalSpacing ? "Interval spacing in seconds" : "Budget in minutes")
        amount.stringValue = Self.numberText(intervalSpacing ? configuration.spacing : configuration.budgetSeconds / 60)
        length.stringValue = Self.numberText(configuration.length)
    }

    private func showStatus() {
        let available = status.sourceDuration != nil
        mode.isEnabled = available
        presentation.isEnabled = available
        sampling.isEnabled = available && configuration.program == .pulse
        amount.isEnabled = available
        length.isEnabled = available
        heatmap.isEnabled = available
        automatic.isEnabled = available
        automatic.state = status.autoAnalyze ? .on : .off
        mosaic.isHidden = status.director == .unavailable || status.isReviewing
        mosaic.isEnabled = available && status.director != .checking
        atlas.isHidden = status.isReviewing
        atlas.isEnabled = available
        replay.isHidden = mosaic.isHidden || !status.canReplay
        replay.isEnabled = mosaic.isEnabled
        grid.isEnabled = available
        start.title = status.isReviewing ? "Apply Plan" : "Start Review"
        start.isEnabled = available && proposedConfiguration() != nil && status.problem == nil
        heatmap.state = status.heatmapEnabled ? .on : .off
        analyze.isEnabled = available && status.canAnalyzeMore
        if let sourceDuration = status.sourceDuration {
            if let selectedDuration = status.selectedDuration, selectedDuration < sourceDuration {
                sourceSummary.stringValue = "\(Self.durationText(selectedDuration)) selected"
                sourceSummary.toolTip = "\(Self.durationText(sourceDuration)) source"
            } else {
                sourceSummary.stringValue = "\(Self.durationText(sourceDuration)) source"
                sourceSummary.toolTip = nil
            }
        } else {
            sourceSummary.stringValue = ""
            sourceSummary.toolTip = nil
        }
        if let estimate = status.estimate {
            let count = estimate.count == 1 ? "1 clip" : "\(estimate.count) clips"
            estimateSummary.stringValue = "\(count) · \(Self.durationText(estimate.duration)) review"
        } else {
            estimateSummary.stringValue = ""
        }
        let note: String?
        if let problem = status.problem {
            note = problem
        } else if configuration.program == .flow {
            let coverage = (status.analysisCoverage ?? 0).formatted(.percent.precision(.fractionLength(0)))
            note = "Experimental · \(coverage) measured"
        } else if status.heatmapEnabled || status.autoAnalyze, let measured = status.analysisCoverage {
            note = "Activity coverage \(measured.formatted(.percent.precision(.fractionLength(0))))"
        } else {
            note = nil
        }
        notice.stringValue = note ?? ""
        notice.isHidden = note == nil
        showDirector()
        if let stack = contentStack {
            let size = NSSize(width: Self.width, height: ceil(stack.fittingSize.height) + 24)
            if preferredContentSize != size { preferredContentSize = size }
        }
    }

    private func showDirector() {
        directorRow.isHidden = status.director == .unavailable
        switch status.director {
        case .unavailable:
            break
        case .discoverable, .checking:
            camera.isHidden = true
            discover.isHidden = false
            discover.isEnabled = status.director == .discoverable
            discover.title = discover.isEnabled ? "Find Pair…" : "Checking…"
        case let .ready(cameras, selection):
            discover.isHidden = true
            camera.isHidden = false
            if cameraNames != cameras || camera.numberOfItems == 0 {
                cameraNames = cameras
                camera.removeAllItems()
                camera.addItems(withTitles: ["Current camera", "Automatic (Experimental)"] + cameras)
            }
            switch selection {
            case .off: camera.selectItem(at: 0)
            case .automatic: camera.selectItem(at: 1)
            case let .camera(index): camera.selectItem(at: cameras.indices.contains(index) ? index + 2 : 0)
            }
        }
    }

    private static func durationText(_ seconds: Double) -> String {
        let timecode = FrameNaming.timecode(seconds)
        let short = timecode.hasPrefix("00:") ? timecode.dropFirst(3) : timecode[...]
        return seconds < 1 ? String(short) : String(short.dropLast(seconds < 10 && seconds != seconds.rounded() ? 2 : 4))
    }

    private static func numberText(_ value: Double) -> String {
        let input = String(value)
        let simple = input.hasSuffix(".0") ? String(input.dropLast(2)) : input
        return simple.replacingOccurrences(of: ".", with: Locale.current.decimalSeparator ?? ".")
    }

    private static func positiveNumber(_ string: String) -> Double? {
        let value = string.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: Locale.current.decimalSeparator ?? ".", with: ".")
        guard let number = Double(value), number.isFinite, number > 0 else { return nil }
        return number
    }

    private func proposedConfiguration() -> Configuration? {
        let amountText = amount.currentEditor()?.string ?? amount.stringValue
        let lengthText = length.currentEditor()?.string ?? length.stringValue
        guard let value = Self.positiveNumber(amountText), let clip = Self.positiveNumber(lengthText),
              (intervalSpacing ? value : value * 60).isFinite else { return nil }
        var draft = configuration
        if intervalSpacing { draft.spacing = value } else { draft.budgetSeconds = value * 60 }
        draft.length = clip
        return draft
    }

    private func publishDraft(_ draft: Configuration) {
        guard draft != configuration else { return }
        configuration = draft
        onDraftChanged?(draft)
    }

    @objc private func segmentChanged(_ sender: NSSegmentedControl) {
        var draft = proposedConfiguration() ?? configuration
        if sender === mode, let program = Program(rawValue: sender.selectedSegment) {
            draft.program = program
        } else if sender === sampling, let choice = Sampling(rawValue: sender.selectedSegment) {
            draft.sampling = choice
        } else if sender === presentation, let choice = Presentation(rawValue: sender.selectedSegment) {
            draft.presentation = choice
        }
        publishDraft(draft)
        showDraft()
        showStatus()
        if sender === presentation { onAction?(.choosePresentation(draft.presentation)) }
    }

    func controlTextDidChange(_ notification: Notification) {
        // Large plans are estimated when editing finishes, once per value change.
        start.isEnabled = status.sourceDuration != nil && proposedConfiguration() != nil
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        if let draft = proposedConfiguration() { publishDraft(draft) }
        showStatus()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            control.window?.makeFirstResponder(nil)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            showDraft()
            if let field = control as? NSTextField { textView.string = field.stringValue }
            control.window?.makeFirstResponder(nil)
            return true
        default:
            return false
        }
    }

    @objc private func startReview() {
        guard let draft = proposedConfiguration() else { return }
        publishDraft(draft)
        guard status.problem == nil else { return }
        onAction?(.start(draft))
    }

    @objc private func openGrid() { onAction?(.openGrid) }
    @objc private func toggleHeatmap() { onAction?(.setHeatmap(heatmap.state == .on)) }
    @objc private func toggleAutomatic() { onAction?(.autoAnalyze(automatic.state == .on)) }
    @objc private func openAtlas() { onAction?(.openAtlas) }
    @objc private func instantReplay() { onAction?(.instantReplay) }
    @objc private func openMosaic() { onAction?(.openMosaic) }
    @objc private func analyzeMore() { onAction?(.analyzeMore) }
    @objc private func discoverCameras() { onAction?(.discoverCameras) }

    @objc private func selectCamera() {
        switch camera.indexOfSelectedItem {
        case 0: onAction?(.chooseCamera(.off))
        case 1: onAction?(.chooseCamera(.automatic))
        case let index where index >= 2: onAction?(.chooseCamera(.camera(index - 2)))
        default: break
        }
    }
}
