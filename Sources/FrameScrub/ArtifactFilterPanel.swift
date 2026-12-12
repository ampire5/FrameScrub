import AppKit
import FrameScrubCore
import FrameScrubSettings
import HomeChrome

/// Compact controls for the existing shared slot host. Built once; no renderer or settings ownership.
@MainActor final class ArtifactFilterPanelView: NSView, NSTextFieldDelegate {
    var settings: () -> ArtifactFilterSettings = { .init() }
    var update: ([String], (inout ArtifactFilterSettings) -> Void) -> Void = { _, _ in }
    var currentSwitch: () -> ArtifactFilterSwitch? = { nil }
    var toggleEnabled: () -> Void = {}
    private let enabled = NSButton(checkboxWithTitle: "Enable filters for this video", target: nil, action: nil)
    private let switchScope = NSTextField(labelWithString: "")
    private let comparison = NSPopUpButton()
    private let showProcessed = NSButton(title: "Show Processed", target: nil, action: nil)
    private let deband = NSPopUpButton()
    private let debandDefaults = NSButton(title: "Use starting settings for this algorithm", target: nil, action: nil)
    private let grain = NSPopUpButton()
    private let note = NSTextField(wrappingLabelWithString: "")
    private var sliders: [SliderRow] = []
    private var built = false
    private static let notes = [
        "Choose a debanding method to adjust its settings.",
        "Strength sets the threshold and radius of four distant samples.",
        "Strength sets the threshold and radius of two passes. Stronger smoothing can remove weak texture.",
        "Four samples with a local texture guard. Start here to preserve fine detail.",
        "libplacebo’s thresholded sampling uses iterations. Its starting threshold is 0.765 and radius is 16.",
        "Recommended for broad gradients. The window shrinks near colour changes. Start at strength 0.5, threshold 9 and radius 24."
    ]
    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 340, height: 620))
        appearance = NSAppearance(named: .darkAqua)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    func prepare() {
        if !built { built = true; build() }
        refresh()
    }
    /// AppKit's field editor is shared with the window; its delegate owns the edited field.
    var isEditingText: Bool {
        guard let editor = window?.firstResponder as? NSTextView else { return false }
        if editor.isDescendant(of: self) { return true }
        guard let owner = editor.delegate as? NSView else { return false }
        return owner === self || owner.isDescendant(of: self)
    }
    private func label(_ value: String) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: value)
        field.textColor = Chrome.Palette.overMedia.text
        field.font = .systemFont(ofSize: 12)
        return field
    }
    private func build() {
        let stack = NSStackView()
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 8
        // The shared slot capsule overlays the top of its page. Keep the first control below it.
        stack.edgeInsets = NSEdgeInsets(top: 56, left: 16, bottom: 16, right: 16)
        enabled.target = self; enabled.action = #selector(toggle)
        enabled.toolTip = "Shift-click to use this video's on or off setting as the filter default."
        stack.addArrangedSubview(enabled)
        switchScope.textColor = Chrome.Palette.overMedia.text
        switchScope.font = .systemFont(ofSize: 11)
        stack.addArrangedSubview(switchScope)
        stack.setCustomSpacing(2, after: enabled)
        addSection("Parameters for all videos", to: stack)
        let presets = NSStackView(views: [
            NSButton(title: "Mild cleanup", target: self, action: #selector(mildCleanup)),
            NSButton(title: "Strong cleanup", target: self, action: #selector(strongCleanup))
        ])
        presets.distribution = .fillEqually
        for button in presets.arrangedSubviews {
            button.toolTip = "Sets shared cleanup parameters and enables filters by default."
        }
        stack.addArrangedSubview(presets)
        comparison.addItems(withTitles: ArtifactFilterSettings.Comparison.allCases.map(\.title))
        comparison.target = self; comparison.action = #selector(pickComparison)
        comparison.setAccessibilityLabel("Compare")
        comparison.setAccessibilityHelp("Shared by all videos. Split view shows the original on the left and the processed image on the right.")
        comparison.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        showProcessed.target = self; showProcessed.action = #selector(resetComparison)
        showProcessed.toolTip = "Return to the processed image for all videos."
        showProcessed.setAccessibilityHelp(showProcessed.toolTip)
        stack.addArrangedSubview(label("Compare"))
        stack.addArrangedSubview(NSStackView(views: [comparison, showProcessed]))
        addSlider("Overall effect", "artifact-strength", 1, { $0.strength }, { $0.strength = $1 }, stack)
        addSection("Debanding before upscaling", to: stack)
        deband.addItems(withTitles: ArtifactFilterSettings.Deband.allCases.map(\.title))
        deband.target = self; deband.action = #selector(pickDeband)
        deband.setAccessibilityLabel("Deband")
        stack.addArrangedSubview(deband)
        note.textColor = .secondaryLabelColor; note.font = .systemFont(ofSize: 11)
        stack.addArrangedSubview(note)
        debandDefaults.target = self; debandDefaults.action = #selector(startingSettings)
        debandDefaults.bezelStyle = .rounded; debandDefaults.font = .systemFont(ofSize: 11)
        stack.addArrangedSubview(debandDefaults)
        addSlider("Deband strength", "artifact-deband-strength", 1, { $0.debandStrength }, { $0.debandStrength = $1 }, stack,
                  disabledReason: { $0.deband == .off ? "Choose a debanding method." : nil })
        let samplingReason: (ArtifactFilterSettings) -> String? = {
            $0.deband.usesThresholdAndRadius ? nil : "Available with Adaptive samples, Adaptive window and libplacebo logic."
        }
        addSlider("Deband threshold", "artifact-deband-threshold", 32, { $0.debandThreshold }, { $0.debandThreshold = $1 }, stack,
                  minimum: 0.1, disabledReason: samplingReason)
        addSlider("Deband radius · input pixels", "artifact-deband-radius", 64, { $0.debandRadius }, { $0.debandRadius = $1 }, stack,
                  minimum: 1, disabledReason: samplingReason)
        addSlider("Iterations", "artifact-deband-iterations", 4, { Double($0.debandIterations) }, { $0.debandIterations = Int($1.rounded()) }, stack,
                  minimum: 1, disabledReason: { $0.deband == .reference ? nil : "Available with libplacebo logic." })
        addSlider("Texture protection", "artifact-texture-protection", 1, { $0.textureProtection }, { $0.textureProtection = $1 }, stack,
                  disabledReason: { $0.deband.usesTextureProtection ? nil : "Available with Adaptive samples and Adaptive window." })
        addSection("Colour noise before upscaling", to: stack)
        addChoice("Colour filter", ArtifactFilterSettings.Chroma.allCases.map(\.title), "artifact-chroma",
                  { ArtifactFilterSettings.Chroma.allCases.firstIndex(of: $0.chroma)! },
                  { $0.chroma = ArtifactFilterSettings.Chroma.allCases[$1] }, stack)
        addSlider("Colour noise strength", "artifact-chroma-strength", 1, { $0.chroma == .off ? 0 : $0.chromaStrength }, {
            $0.chroma = $1 == 0 ? .off : ($0.chroma == .off ? .bilateral : $0.chroma); $0.chromaStrength = $1
        }, stack, extraKeys: ["artifact-chroma"])
        addSection("Edges and halos after upscaling", to: stack)
        addChoice("Edge cleanup", ArtifactFilterSettings.Antiring.allCases.map(\.title), "artifact-antiring",
                  { ArtifactFilterSettings.Antiring.allCases.firstIndex(of: $0.antiring)! },
                  { $0.antiring = ArtifactFilterSettings.Antiring.allCases[$1] }, stack)
        addSlider("Edge cleanup strength", "artifact-antiring-strength", 1, { $0.antiring == .off ? 0 : $0.antiringStrength }, {
            $0.antiring = $1 == 0 ? .off : ($0.antiring == .off ? .edge : $0.antiring); $0.antiringStrength = $1
        }, stack, extraKeys: ["artifact-antiring"])
        let edgeHelp = label("Raising strength from Off chooses Coherent edges. \(ArtifactFilterSettings.Antiring.scalerHelp)")
        edgeHelp.textColor = .secondaryLabelColor; edgeHelp.font = .systemFont(ofSize: 11)
        stack.addArrangedSubview(edgeHelp)
        addSection("Grain after sharpening", to: stack)
        grain.addItems(withTitles: ArtifactFilterSettings.Grain.allCases.map(\.title))
        grain.target = self; grain.action = #selector(pickGrain)
        grain.setAccessibilityLabel("Grain style")
        stack.addArrangedSubview(grain)
        let grainReason: (ArtifactFilterSettings) -> String? = { $0.grain == .off ? "Choose a grain style." : nil }
        addSlider("Grain amount", "artifact-grain-amount", 12, { $0.grainAmount }, { $0.grainAmount = $1 }, stack, disabledReason: grainReason)
        addSlider("Grain size · output pixels", "artifact-grain-size", 4, { $0.grainSize }, { $0.grainSize = $1 }, stack,
                  minimum: 0.5, disabledReason: grainReason)
        addSlider("Grain in smooth areas", "artifact-grain-base", 1, { $0.grainBase }, { $0.grainBase = $1 }, stack,
                  disabledReason: { grainReason($0) ?? ($0.grainAdaptation == 0 ? "Increase grain structure protection to use this value." : nil) })
        addSlider("Grain structure protection", "artifact-grain-adaptation", 1, { $0.grainAdaptation }, { $0.grainAdaptation = $1 }, stack,
                  disabledReason: grainReason)
        addSlider("Output dither", "artifact-dither", 1, { $0.dither }, { $0.dither = $1 }, stack)
        stack.addArrangedSubview(label("These filters also apply while scrubbing. HDR bypasses them."))
        let doc = FlippedView(); doc.translatesAutoresizingMaskIntoConstraints = false
        stack.translatesAutoresizingMaskIntoConstraints = false; doc.addSubview(stack)
        let scroll = NSScrollView(); scroll.drawsBackground = false; scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true; scroll.documentView = doc; scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor), scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor), scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor), stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            stack.topAnchor.constraint(equalTo: doc.topAnchor), stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor)
        ])
        for view in stack.arrangedSubviews { view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32).isActive = true }
    }
    private func addSection(_ title: String, to stack: NSStackView) {
        if let previous = stack.arrangedSubviews.last { stack.setCustomSpacing(16, after: previous) }
        let heading = label(title)
        heading.font = .systemFont(ofSize: 13, weight: .medium)
        stack.addArrangedSubview(heading)
    }
    private final class FlippedView: NSView { override var isFlipped: Bool { true } }

    @MainActor private struct SliderRow {
        let slider: NSSlider
        let field: NSTextField
        let label: NSTextField
        let keys: [String]
        let read: (ArtifactFilterSettings) -> Double
        let edit: (inout ArtifactFilterSettings, Double) -> Void
        let disabledReason: ((ArtifactFilterSettings) -> String?)?

        func showValue(_ settings: ArtifactFilterSettings) {
            let value = read(settings)
            slider.doubleValue = value
            field.stringValue = String(format: "%.4g", value)
        }

        func refresh(_ settings: ArtifactFilterSettings) {
            showValue(settings)
            guard let disabledReason else { return }
            let reason = disabledReason(settings)
            slider.isEnabled = reason == nil
            field.isEnabled = reason == nil
            guard label.toolTip != reason else { return }
            label.textColor = reason == nil ? Chrome.Palette.overMedia.text : .secondaryLabelColor
            label.toolTip = reason
            slider.toolTip = reason
            field.toolTip = reason
            slider.setAccessibilityHelp(reason)
            field.setAccessibilityHelp(reason)
        }
    }

    private func addSlider(_ title: String, _ key: String, _ maximum: Double,
                           _ read: @escaping (ArtifactFilterSettings) -> Double,
                           _ edit: @escaping (inout ArtifactFilterSettings, Double) -> Void,
                           _ stack: NSStackView, extraKeys: [String] = [], minimum: Double = 0,
                           disabledReason: ((ArtifactFilterSettings) -> String?)? = nil) {
        let value = NSTextField(string: "")
        value.delegate = self; value.tag = sliders.count
        value.alignment = .right
        value.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        value.setAccessibilityLabel(title + " value")
        value.widthAnchor.constraint(equalToConstant: 64).isActive = true
        let slider = NSSlider(value: minimum, minValue: minimum, maxValue: maximum, target: self, action: #selector(change(_:)))
        slider.isContinuous = false; slider.tag = sliders.count; slider.setAccessibilityLabel(title)
        let titleField = label(title)
        sliders.append(SliderRow(slider: slider, field: value, label: titleField, keys: [key] + extraKeys,
                                 read: read, edit: edit, disabledReason: disabledReason))
        let line = NSStackView(views: [titleField, value]); line.distribution = .fill
        stack.addArrangedSubview(line); stack.addArrangedSubview(slider)
    }
    func refresh() {
        guard built else { return }
        let timing = StartupTrace.enabled ? (StartupTrace.threadCPU(), Date()) : nil
        defer { if let (cpu, wall) = timing { StartupTrace.cost("filter panel refresh", cpu: cpu, wall: wall) } }
        let s = settings()
        refreshSwitch()
        comparison.selectItem(at: ArtifactFilterSettings.Comparison.allCases.firstIndex(of: s.comparison)!)
        showProcessed.isEnabled = s.comparison != .processed
        deband.selectItem(at: ArtifactFilterSettings.Deband.allCases.firstIndex(of: s.deband)!)
        debandDefaults.isEnabled = s.deband != .off
        grain.selectItem(at: ArtifactFilterSettings.Grain.allCases.firstIndex(of: s.grain)!)
        note.stringValue = Self.notes[deband.indexOfSelectedItem]
        for (popup, read, _) in choices { popup.selectItem(at: read(s)) }
        for row in sliders { row.refresh(s) }
    }

    func refreshSwitch() {
        guard built else { return }
        let current = currentSwitch()
        enabled.isEnabled = current != nil
        enabled.state = current?.isEnabled == true ? .on : .off
        switchScope.stringValue = current?.scopeDescription ?? "Open a video to set its filters"
        enabled.setAccessibilityHelp([switchScope.stringValue, enabled.toolTip ?? ""].joined(separator: ". "))
    }

    func refreshStrength(_ strength: Double) {
        guard built, let row = sliders.first(where: { $0.keys.first == "artifact-strength" }) else { return }
        row.slider.doubleValue = strength
        row.field.stringValue = String(format: "%.4g", strength)
    }

    private var choices: [(NSPopUpButton, (ArtifactFilterSettings) -> Int, (inout ArtifactFilterSettings, Int) -> Void)] = []
    private var choiceKeys: [String] = []
    private func addChoice(_ title: String, _ titles: [String], _ key: String,
                           _ read: @escaping (ArtifactFilterSettings) -> Int,
                           _ edit: @escaping (inout ArtifactFilterSettings, Int) -> Void, _ stack: NSStackView) {
        let popup = NSPopUpButton(); popup.addItems(withTitles: titles); popup.tag = choices.count
        popup.target = self; popup.action = #selector(pickChoice(_:)); popup.setAccessibilityLabel(title)
        choices.append((popup, read, edit)); choiceKeys.append(key)
        stack.addArrangedSubview(label(title)); stack.addArrangedSubview(popup)
    }
    @objc private func pickChoice(_ sender: NSPopUpButton) {
        update([choiceKeys[sender.tag]]) { choices[sender.tag].2(&$0, sender.indexOfSelectedItem) }
    }
    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField, sliders.indices.contains(field.tag) else { return }
        let row = sliders[field.tag]
        guard field.isEnabled, let value = Double(field.stringValue.replacingOccurrences(of: ",", with: ".")), value.isFinite,
              (row.slider.minValue...row.slider.maxValue).contains(value) else {
            row.showValue(settings())
            return
        }
        row.slider.doubleValue = value
        change(row.slider)
    }
    @objc private func mildCleanup() { cleanup(strong: false) }
    @objc private func strongCleanup() { cleanup(strong: true) }
    private func cleanup(strong: Bool) {
        update(ArtifactFilterSettings.cleanupKeys) { $0.applyCleanup(strong: strong) }
    }
    @objc private func toggle() { toggleEnabled(); refreshSwitch() }
    @objc private func pickComparison() {
        update(["artifact-compare"]) { $0.comparison = ArtifactFilterSettings.Comparison.allCases[comparison.indexOfSelectedItem] }
    }
    @objc private func resetComparison() {
        if window?.firstResponder === showProcessed { window?.makeFirstResponder(comparison) }
        update(["artifact-compare"]) { $0.comparison = .processed }
    }
    @objc private func pickDeband() {
        update(["artifact-deband"]) { $0.deband = ArtifactFilterSettings.Deband.allCases[deband.indexOfSelectedItem] }
    }
    @objc private func pickGrain() {
        update(["artifact-grain"]) { $0.grain = ArtifactFilterSettings.Grain.allCases[grain.indexOfSelectedItem] }
    }
    @objc private func startingSettings() {
        let mode = settings().deband
        guard mode != .off else { return }
        let reference = mode == .reference
        var keys = ["artifact-deband-strength"]
        if mode.usesThresholdAndRadius { keys += ["artifact-deband-threshold", "artifact-deband-radius"] }
        if reference { keys.append("artifact-deband-iterations") }
        if mode.usesTextureProtection { keys.append("artifact-texture-protection") }
        update(keys) {
            $0.debandStrength = reference ? 1 : 0.5
            if mode.usesThresholdAndRadius {
                $0.debandThreshold = reference ? 0.765 : 9
                $0.debandRadius = reference ? 16 : 24
            }
            if reference { $0.debandIterations = 1 }
            if mode.usesTextureProtection { $0.textureProtection = 1 }
        }
    }
    @objc private func change(_ sender: NSSlider) {
        let timing = StartupTrace.enabled ? (StartupTrace.threadCPU(), Date()) : nil
        defer { if let (cpu, wall) = timing { StartupTrace.cost("filter panel slider", cpu: cpu, wall: wall) } }
        let row = sliders[sender.tag]
        guard sender.isEnabled else { return }
        update(row.keys) { row.edit(&$0, sender.doubleValue) }
        row.showValue(settings())
    }
}
