import AppKit
import FrameScrubCore

/// Keep each settings page and its controls alive between visits.
final class TimelineLensControls: NSViewController {
    var onChange: ((Double, Double, Double, Double, Double) -> Void)?
    var onSkimChange: ((Bool, Double) -> Void)?
    private let placement = NSSegmentedControl(labels: ["In Window", "Above Filmstrip"], trackingMode: .selectOne, target: nil, action: nil)
    private let previewHeight = NSSlider(value: 176, minValue: 60, maxValue: 360, target: nil, action: nil)
    private let heightLabel = NSTextField(labelWithString: "")
    var onHeightChange: ((Double) -> Void)?
    var onStretchChange: ((Double) -> Void)?
    var onMiniSizeChange: ((Double, Double) -> Void)?
    var onContentSizeChange: ((NSSize) -> Void)?
    var onFramePreviewChange: ((Bool) -> Void)?
    var onPreviewTuningChange: ((FilmSeekPreviewSettings) -> Void)?
    var onInertiaChange: ((Bool) -> Void)?
    var previewsSeekFrames = false {
        didSet {
            framePreview.state = previewsSeekFrames ? .on : .off
            previewDuration.isEnabled = previewsSeekFrames || animatesFilmstrip
            previewDensity.isEnabled = previewsSeekFrames
        }
    }
    var animatesFilmstrip = true {
        didSet {
            inertia.state = animatesFilmstrip ? .on : .off
            previewDuration.isEnabled = previewsSeekFrames || animatesFilmstrip
        }
    }
    var previewSettings = FilmSeekPreviewSettings() {
        didSet {
            previewDuration.doubleValue = previewSettings.milliseconds
            previewDensity.selectedSegment = previewSettings.rateIndex
            previewDurationLabel.stringValue = "\(Int(previewSettings.milliseconds.rounded())) ms"
        }
    }
    private let inertia = NSButton(checkboxWithTitle: "Inertial Filmstrip Motion", target: nil, action: nil)
    private let framePreview = NSButton(checkboxWithTitle: "Show Frames During Filmstrip Seeks", target: nil, action: nil)
    private let previewDuration = NSSlider(value: 180, minValue: 100, maxValue: 300, target: nil, action: nil)
    private let previewDurationLabel = NSTextField(labelWithString: "180 ms")
    private let previewDensity = NSSegmentedControl(labels: ["Light", "Balanced", "Smooth"],
                                                    trackingMode: .selectOne, target: nil, action: nil)
    private let height = NSSlider(value: SeekBarView.defaultFilmHeight, minValue: 36, maxValue: 200, target: nil, action: nil)
    private let magnify = NSSlider(value: 2.75, minValue: 1, maxValue: 3.8, target: nil, action: nil)
    private let focus = NSSlider(value: 0.3, minValue: 0.08, maxValue: 0.75, target: nil, action: nil)
    private let density = NSSlider(value: 2.75, minValue: 0.5, maxValue: TimelineFilmLayout.maximumOutsideDensity, target: nil, action: nil)
    private let crop = NSSlider(value: 0.7, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let seconds = NSSlider(value: 0, minValue: -1, maxValue: log10(30), target: nil, action: nil)
    private let stretch = NSSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let stripTabs = NSSegmentedControl(labels: ["Filmstrip", "Crop & Fit", "Motion", "Mini Strip"], trackingMode: .selectOne, target: nil, action: nil)
    private let settingsScroll = NSScrollView()
    private let filmPage = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 428))
    private let imagePage = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 156))
    private let motionPage = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 196))
    private let miniPage = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 134))
    private let miniWidth = NSSlider(value: 49, minValue: 10, maxValue: 100, target: nil, action: nil)
    private let miniHeight = NSSlider(value: 106, minValue: 60, maxValue: 320, target: nil, action: nil)
    private let miniValues = (0..<2).map { _ in NSTextField(labelWithString: "") }
    private let values = (0..<7).map { _ in NSTextField(labelWithString: "") }
    private var mode = TimelineFilmMode.lens

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 462))
        view.appearance = NSAppearance(named: .darkAqua)
        let rows = [("Filmstrip height", height), ("Magnification", magnify), ("Lens area", focus), ("Outside density", density),
                    ("Thumbnail crop", crop), ("Thumbnail stretch", stretch), ("Seconds per thumbnail", seconds)]
        for (i, entry) in rows.enumerated() {
            let page = entry.1 === crop || entry.1 === stretch ? imagePage : filmPage
            let row = page === imagePage ? i - 4 : min(i, 4)
            let y = Int(page.frame.height) - (page === filmPage ? 136 : 32) - row * 56
            let label = NSTextField(labelWithString: entry.0)
            label.frame = NSRect(x: 16, y: y, width: 210, height: 18); page.addSubview(label)
            let value = values[i]
            value.alignment = .right; value.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            value.textColor = .secondaryLabelColor
            value.frame = NSRect(x: 234, y: y, width: 70, height: 18); page.addSubview(value)
            let slider = entry.1
            slider.frame = NSRect(x: 16, y: y - 25, width: 288, height: 22)
            slider.target = self; slider.action = #selector(changed(_:)); slider.isContinuous = true
            slider.setAccessibilityLabel(entry.0); page.addSubview(slider)
        }
        placement.frame = NSRect(x: 16, y: 390, width: 288, height: 26)
        placement.setAccessibilityLabel("Filmstrip preview")
        placement.target = self
        placement.action = #selector(skimChanged)
        let caption = NSTextField(labelWithString: "Preview height")
        caption.frame = NSRect(x: 16, y: 363, width: 190, height: 18)
        heightLabel.frame = NSRect(x: 215, y: 363, width: 89, height: 18)
        heightLabel.alignment = .right
        heightLabel.textColor = .secondaryLabelColor
        previewHeight.frame = NSRect(x: 16, y: 338, width: 288, height: 22)
        previewHeight.setAccessibilityLabel("Preview height")
        previewHeight.target = self
        previewHeight.action = #selector(skimChanged)
        for control in [placement, caption, heightLabel, previewHeight] as [NSView] { filmPage.addSubview(control) }
        setSkim(above: false, height: 176)
        magnify.toolTip = "Maximum expansion around the current frame"
        density.toolTip = "Density of the film outside the lens; independent of magnification"
        height.toolTip = "Height of the thumbnail strip; hiding and pinning are separate controls"
        inertia.frame = NSRect(x: 16, y: 152, width: 288, height: 22)
        inertia.target = self
        inertia.action = #selector(inertiaChanged)
        motionPage.addSubview(inertia)
        framePreview.frame = NSRect(x: 16, y: 127, width: 288, height: 22)
        framePreview.target = self
        framePreview.action = #selector(framePreviewChanged)
        framePreview.toolTip = "While paused, show cached frames on short jumps and cached thumbnails on long jumps"
        motionPage.addSubview(framePreview)
        let previewTitle = NSTextField(labelWithString: "Transition duration")
        previewTitle.frame = NSRect(x: 16, y: 101, width: 215, height: 18)
        motionPage.addSubview(previewTitle)
        previewDurationLabel.alignment = .right
        previewDurationLabel.textColor = .secondaryLabelColor
        previewDurationLabel.frame = NSRect(x: 234, y: 101, width: 70, height: 18)
        motionPage.addSubview(previewDurationLabel)
        previewDuration.frame = NSRect(x: 16, y: 76, width: 288, height: 22)
        previewDuration.setAccessibilityLabel("Transition duration")
        previewDuration.toolTip = "Set the preview time budget and scale the filmstrip's click, wheel and drag transitions"
        previewDuration.target = self
        previewDuration.action = #selector(previewTuningChanged)
        motionPage.addSubview(previewDuration)
        previewDensity.frame = NSRect(x: 16, y: 44, width: 288, height: 24)
        previewDensity.setAccessibilityLabel("Preview frame density")
        previewDensity.toolTip = "Limit the preview to 30, 60 or 120 frames per second, subject to render load"
        previewDensity.target = self
        previewDensity.action = #selector(previewTuningChanged)
        motionPage.addSubview(previewDensity)
        let hint = NSTextField(labelWithString: "⌥ + scroll changes density or step")
        hint.font = .systemFont(ofSize: 10); hint.textColor = .secondaryLabelColor
        hint.frame = NSRect(x: 16, y: 17, width: 216, height: 16); filmPage.addSubview(hint)
        let reset = NSButton(title: "Reset", target: self, action: #selector(resetValues))
        reset.isBordered = false; reset.contentTintColor = .secondaryLabelColor
        reset.frame = NSRect(x: 235, y: 11, width: 72, height: 28); filmPage.addSubview(reset)
        let imageHint = NSTextField(labelWithString: "100% trims both sides to fill the height.")
        imageHint.font = .systemFont(ofSize: 11)
        imageHint.textColor = .secondaryLabelColor
        imageHint.frame = NSRect(x: 16, y: 12, width: 280, height: 18)
        imagePage.addSubview(imageHint)
        let miniRows = [("Width", miniWidth), ("Height", miniHeight)]
        miniWidth.toolTip = "Percentage of the available video width"
        for (i, entry) in miniRows.enumerated() {
            let y = 103 - i * 56
            let label = NSTextField(labelWithString: entry.0)
            label.frame = NSRect(x: 16, y: y, width: 200, height: 18)
            miniPage.addSubview(label)
            miniValues[i].alignment = .right
            miniValues[i].textColor = .secondaryLabelColor
            miniValues[i].font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            miniValues[i].frame = NSRect(x: 230, y: y, width: 74, height: 18)
            miniPage.addSubview(miniValues[i])
            entry.1.frame = NSRect(x: 16, y: y - 25, width: 288, height: 22)
            entry.1.target = self
            entry.1.action = #selector(miniSizeChanged)
            entry.1.isContinuous = true
            entry.1.setAccessibilityLabel("Mini Strip " + entry.0.lowercased())
            miniPage.addSubview(entry.1)
        }
        crop.toolTip = "Trim the left and right edges of thumbnails in both strips"
        stretch.toolTip = "Stretch thumbnails to fill remaining space in both strips"
        stripTabs.font = .systemFont(ofSize: 12, weight: .medium)
        stripTabs.segmentStyle = .rounded
        stripTabs.selectedSegment = 0
        stripTabs.target = self
        stripTabs.action = #selector(sectionChanged)
        stripTabs.translatesAutoresizingMaskIntoConstraints = false
        settingsScroll.translatesAutoresizingMaskIntoConstraints = false
        settingsScroll.drawsBackground = false
        settingsScroll.hasVerticalScroller = true
        settingsScroll.autohidesScrollers = true
        view.addSubview(settingsScroll)
        view.addSubview(stripTabs)
        NSLayoutConstraint.activate([
            stripTabs.topAnchor.constraint(equalTo: view.topAnchor, constant: 7),
            stripTabs.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            stripTabs.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            stripTabs.heightAnchor.constraint(equalToConstant: 24),
            settingsScroll.topAnchor.constraint(equalTo: stripTabs.bottomAnchor, constant: 3),
            settingsScroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            settingsScroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            settingsScroll.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        sectionChanged()
        refreshLabels()
        refreshMiniLabels()
    }
    func showMiniSection(_ shown: Bool) {
        loadViewIfNeeded()
        stripTabs.selectedSegment = shown ? 3 : 0
        sectionChanged()
    }

    @objc private func sectionChanged() {
        let pages = [filmPage, imagePage, motionPage, miniPage]
        guard pages.indices.contains(stripTabs.selectedSegment) else { return }
        let page = pages[stripTabs.selectedSegment]
        if settingsScroll.documentView !== page { settingsScroll.documentView = page }
        let size = NSSize(width: 320, height: page.frame.height + 34)
        if view.window == nil { view.setFrameSize(size) }
        preferredContentSize = size
        onContentSizeChange?(size)
        scrollToTop()
    }

    func scrollToTop() {
        view.layoutSubtreeIfNeeded()
        let clip = settingsScroll.contentView
        let height = settingsScroll.documentView?.frame.height ?? 0
        clip.scroll(to: NSPoint(x: 0, y: max(0, height - clip.bounds.height)))
        settingsScroll.reflectScrolledClipView(clip)
    }

    func setMiniSize(width: Double, height: Double) {
        loadViewIfNeeded()
        miniWidth.doubleValue = width
        miniHeight.doubleValue = height
        refreshMiniLabels()
    }

    private func refreshMiniLabels() {
        miniValues[0].stringValue = "\(Int(miniWidth.doubleValue.rounded()))%"
        miniValues[1].stringValue = "\(miniHeight.integerValue) pt"
    }

    @objc private func miniSizeChanged(_ sender: NSSlider) {
        let step = sender === miniWidth ? 1.0 : 2.0
        sender.doubleValue = (sender.doubleValue / step).rounded() * step
        refreshMiniLabels()
        onMiniSizeChange?(miniWidth.doubleValue, miniHeight.doubleValue)
    }

    func setValues(seconds: Double, focus: Double, crop: Double, magnification: Double = 2.75,
                   density: Double = 2.75, mode: TimelineFilmMode = .lens, height: Double = SeekBarView.defaultFilmHeight, stretch: Double = 0) {
        loadViewIfNeeded(); self.mode = mode
        self.magnify.isEnabled = mode != .overview; self.focus.isEnabled = mode != .overview
        self.seconds.isEnabled = mode == .segment
        self.seconds.toolTip = "Time between fixed interval samples"
        self.seconds.doubleValue = log10(min(30, max(0.1, seconds)))
        self.focus.doubleValue = min(0.75, max(0.08, focus)); self.crop.doubleValue = min(1, max(0, crop))
        magnify.doubleValue = min(3.8, max(1, magnification))
        self.density.doubleValue = min(TimelineFilmLayout.maximumOutsideDensity, max(0.5, density))
        self.stretch.doubleValue = stretch
        self.height.doubleValue = height.isFinite ? min(200, max(36, height)) : SeekBarView.defaultFilmHeight
        refreshLabels()
    }
    private func refreshLabels() {
        values[0].stringValue = "\(Int(height.doubleValue.rounded())) pt"
        values[1].stringValue = String(format: "%.2g×", magnify.doubleValue)
        values[2].stringValue = "\(Int((focus.doubleValue * 100).rounded()))%"
        values[3].stringValue = String(format: "%.2g×", density.doubleValue)
        values[4].stringValue = "\(Int((crop.doubleValue * 100).rounded()))%"
        values[5].stringValue = "\(Int((stretch.doubleValue * 100).rounded()))%"
        values[6].stringValue = String(format: "%.2g s", pow(10, seconds.doubleValue))
    }
    @objc private func changed(_ sender: NSSlider) {
        if sender === height { height.doubleValue = height.doubleValue.rounded() }
        refreshLabels()
        if sender === height { onHeightChange?(height.doubleValue); return }
        if sender === stretch { onStretchChange?(stretch.doubleValue); return }
        notifyLensChange()
    }
    @objc private func framePreviewChanged() {
        previewsSeekFrames = framePreview.state == .on
        onFramePreviewChange?(previewsSeekFrames)
    }
    @objc private func inertiaChanged() {
        animatesFilmstrip = inertia.state == .on
        onInertiaChange?(animatesFilmstrip)
    }
    @objc private func previewTuningChanged() {
        previewSettings = FilmSeekPreviewSettings(milliseconds: (previewDuration.doubleValue / 10).rounded() * 10,
                                                   rateIndex: previewDensity.selectedSegment)
        onPreviewTuningChange?(previewSettings)
    }
    private func notifyLensChange() {
        onChange?(pow(10, seconds.doubleValue), focus.doubleValue, crop.doubleValue,
                  magnify.doubleValue, density.doubleValue)
    }
    func setSkim(above: Bool, height: Double) {
        placement.selectedSegment = above ? 1 : 0
        previewHeight.doubleValue = height.rounded()
        previewHeight.isEnabled = above
        heightLabel.stringValue = above ? "\(previewHeight.integerValue) pt" : "Fit Window"
    }

    @objc private func skimChanged() {
        let above = placement.selectedSegment == 1
        setSkim(above: above, height: previewHeight.doubleValue)
        onSkimChange?(above, previewHeight.doubleValue)
    }

    @objc private func resetValues() {
        setSkim(above: false, height: 176)
        skimChanged()
        setValues(seconds: 1, focus: 0.3, crop: 1, magnification: 2.75, density: 1.37, mode: mode, height: SeekBarView.defaultFilmHeight)
        notifyLensChange(); onHeightChange?(SeekBarView.defaultFilmHeight)
        onStretchChange?(stretch.doubleValue)
        previewSettings = FilmSeekPreviewSettings()
        onPreviewTuningChange?(previewSettings)
    }
}
