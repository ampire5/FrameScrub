import AppKit
import FrameScrubCore
import HomeChrome
import QuartzCore

/// Places two quiet poster cards alongside the existing video surface. The player supplies every confirmed center.
@MainActor final class ConveyorView: NSView {
    var onStep: ((Int) -> Void)?
    var onChoose: ((Int) -> Void)?
    var onWatch: (() -> Void)?
    var centerControlsVisible = true {
        didSet {
            readout.isHidden = !centerControlsVisible
            watch.isHidden = !centerControlsVisible
            needsLayout = true
        }
    }
    var centerFrame: NSRect = .zero {
        didSet { if oldValue != centerFrame { needsLayout = true } }
    }
    var readySideCount: Int { cards.filter { $0.sample != nil }.count }
    var activeSideAnimations: Int { cards.filter { $0.layer?.animation(forKey: "conveyor.travel") != nil }.count }
    override var isFlipped: Bool { true }

    private let previous = ConveyorPoster(direction: -1)
    private let next = ConveyorPoster(direction: 1)
    private var cards: [ConveyorPoster] { [previous, next] }
    private let readout = NSTextField(labelWithString: "")
    private let watch = NSButton(title: "Watch from Here", target: nil, action: nil)
    private let scheduler = GridPreviewScheduler()
    private var generation = GridPreviewGeneration()
    private var source: GridPreviewSource?
    private var center: ConveyorState.Position?
    private var workAllowed = false
    private var deferred = false
    private var needsAnimation = 0
    private var wheel = GestureAxisLock()
    private var wheelPoints = 0.0

    override init(frame: NSRect) {
        super.init(frame: frame)
        Chrome.Palette.overMedia.apply(to: self)
        wantsLayer = true
        layer?.masksToBounds = true
        isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Highlights Conveyor")
        setAccessibilityHidden(true)
        for card in cards {
            card.onSelect = { [weak self] index in self?.onChoose?(index) }
            addSubview(card)
        }
        readout.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        readout.textColor = Chrome.Palette.overMedia.text
        readout.alignment = .center
        readout.lineBreakMode = .byTruncatingTail
        readout.wantsLayer = true
        readout.layer?.backgroundColor = Chrome.Palette.overMedia.glassTint.cgColor
        readout.layer?.cornerRadius = 6
        readout.layer?.masksToBounds = true
        addSubview(readout)
        watch.target = self
        watch.action = #selector(watchSource)
        watch.controlSize = .small
        watch.bezelStyle = .accessoryBarAction
        watch.toolTip = "Return to the original a little before the current picture"
        addSubview(watch)
    }

    required init?(coder: NSCoder) { nil }

    func open(source: GridPreviewSource) {
        if self.source?.readCache !== source.readCache {
            stopWork()
            center = nil
            for card in cards { card.present(span: nil, index: nil, sample: nil, pixelAspect: 1) }
        }
        self.source = source
        if isHidden { workAllowed = true }
        isHidden = false
        setAccessibilityHidden(false)
        needsLayout = true
    }

    func close() {
        stopWork()
        for card in cards { card.present(span: nil, index: nil, sample: nil, pixelAspect: 1) }
        source = nil
        center = nil
        workAllowed = false
        isHidden = true
        setAccessibilityHidden(true)
        wheel.reset()
        wheelPoints = 0
    }

    func setWorkAllowed(_ allowed: Bool) {
        guard allowed != workAllowed, !isHidden else { return }
        workAllowed = allowed
        if allowed { requestPosters() }
        else { stopWork() }
    }

    func resumeWorkIfNeeded() {
        guard deferred else { return }
        requestPosters()
    }

    func show(state: ConveyorState, programSeconds: Double) {
        guard !isHidden, let source else { return }
        let position = state.current
        let outstanding = max(0, state.plan.duration - programSeconds)
        let emphasized = "\(TimelinePositionText.clock(position.sourceSeconds))  ·  \(TimelinePositionText.clock(outstanding)) left"
        if readout.stringValue != emphasized {
            readout.stringValue = emphasized
            readout.setAccessibilityLabel("Original \(TimelinePositionText.clock(position.sourceSeconds)), \(TimelinePositionText.clock(outstanding)) remaining")
        }
        guard center?.spanIndex != position.spanIndex || center?.spanID != position.spanID
                || previous.span != state.previous || next.span != state.next else {
            center = position
            return
        }
        let direction: Int
        if let center { direction = position.spanIndex > center.spanIndex ? 1 : -1 }
        else { direction = 0 }
        center = position
        stopWork()
        let pixelAspect = source.rotationClockwise % 180 == 0 ? source.sampleAspect : 1 / source.sampleAspect
        let a = state.previous
        let b = state.next
        let saved = [previous.sample, next.sample].compactMap { $0 }
        for (card, span, index) in [(previous, a, position.spanIndex - 1), (next, b, position.spanIndex + 1)] {
            let ready = span.flatMap { span in
                saved.first { span.range.contains($0.seconds) } ?? source.readyPoster(for: Self.cell(span),
                                                                                     maximumBytes: GridPreviewScheduler.posterBytes)
            }
            card.present(span: span, index: index, sample: ready, pixelAspect: pixelAspect)
        }
        needsAnimation = workAllowed ? direction : 0
        animateReadyCards()
        requestPosters()
    }

    override func layout() {
        super.layout()
        let center = centerFrame.isEmpty ? bounds : centerFrame
        let short = bounds.width < 700 || center.width > bounds.width - 160
        let vertical: CGFloat = short ? 9 : 12
        let labelWidth = min(175, max(0, center.width * 0.49))
        let watchWidth = min(114, max(0, center.width - labelWidth - 14))
        let left = center.midX - (labelWidth + watchWidth + 6) / 2
        readout.frame = NSRect(x: left, y: vertical + 1, width: labelWidth, height: 18)
        watch.frame = NSRect(x: left + labelWidth + 6, y: vertical - 1, width: watchWidth, height: 23)
        let margin: CGFloat = short ? 8 : 13
        for card in cards {
            if short {
                let size = min(135, max(68, bounds.width / 3))
                let x = card.direction < 0 ? margin : bounds.width - margin - size
                card.frame = NSRect(x: x, y: centerControlsVisible ? 40 : 76, width: size, height: 42)
            } else {
                let gutter = card.direction < 0 ? center.minX : bounds.width - center.maxX
                let width = min(max(60, gutter - margin * 2), 232)
                let x = card.direction < 0 ? center.minX - margin - width : center.maxX + margin
                let height = min(bounds.height * 0.70, width * 0.62 + 36)
                card.frame = NSRect(x: x, y: max(42, center.midY - height / 2), width: width, height: height)
            }
            card.setCompact(short)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point), hit !== self, hit !== readout else { return nil }
        return hit
    }

    @discardableResult
    func handleKey(_ event: NSEvent) -> Bool {
        guard !isHidden, event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return false }
        switch event.keyCode {
        case 123: onStep?(-1)
        case 124: onStep?(1)
        case 36, 76: watchSource()
        default: return false
        }
        return true
    }

    @discardableResult
    func handleScroll(_ event: NSEvent) -> Bool {
        guard !isHidden else { return false }
        let momentum = !event.momentumPhase.isEmpty
        let began = event.phase == .began
        if began { wheelPoints = 0 }
        let delta = wheel.filter(x: event.scrollingDeltaX, y: event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas,
                                 momentum: momentum, began: began, phased: !event.phase.isEmpty, at: event.timestamp)
        guard wheel.axis == .horizontal else { return false }
        guard !momentum, delta.x != 0 else { return true }
        wheelPoints += event.hasPreciseScrollingDeltas ? delta.x : delta.x < 0 ? -30 : 30
        if abs(wheelPoints) >= 30 {
            onStep?(wheelPoints < 0 ? 1 : -1)
            wheelPoints = 0
        }
        return true
    }

    override func scrollWheel(with event: NSEvent) { _ = handleScroll(event) }

    @objc private func watchSource() { onWatch?() }

    private static func cell(_ span: HighlightSpan) -> LivingGridLayout.Cell {
        LivingGridLayout.Cell(range: span.range, target: span.start, spanID: span.id, canZoom: false)
    }

    private func requestPosters() {
        guard workAllowed, let source else { return }
        deferred = false
        let jobs = cards.enumerated().compactMap { offset, card -> GridPreviewScheduler.Job? in
            guard let span = card.span, card.sample == nil else { return nil }
            return GridPreviewScheduler.Job(slot: offset, cell: Self.cell(span), animated: false, detail: false, hasPoster: false)
        }
        guard !jobs.isEmpty else { return }
        let ticket = generation.begin()
        scheduler.submit(source: source, jobs: jobs, ticket: ticket) { [weak self] ticket, update in
            guard let self, self.workAllowed, self.generation.accepts(ticket) else { return }
            switch update {
            case .pictures(let slot, let samples, _):
                if self.cards.indices.contains(slot), let sample = samples.first {
                    self.cards[slot].show(sample)
                    self.animateReadyCards()
                }
            case .finished(let deferred, _, _):
                self.deferred = deferred
                if deferred, self.source?.foregroundIsBusy == false { self.resumeWorkIfNeeded() }
            case .motionReady: break
            }
        }
    }

    private func stopWork() {
        generation.cancel()
        scheduler.cancel()
        deferred = false
        needsAnimation = 0
        for card in cards { card.layer?.removeAnimation(forKey: "conveyor.travel") }
    }

    private func animateReadyCards() {
        let step = needsAnimation
        guard step != 0, readySideCount > 0 else { return }
        needsAnimation = 0
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        for card in cards where !card.isHidden && card.sample != nil {
            let slide = CABasicAnimation(keyPath: "transform.translation.x")
            slide.fromValue = CGFloat(step) * 13
            slide.toValue = 0
            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 0.96
            scale.toValue = 1
            let group = CAAnimationGroup()
            group.animations = [slide, scale]
            group.duration = 0.16
            group.timingFunction = CAMediaTimingFunction(name: .easeOut)
            card.layer?.add(group, forKey: "conveyor.travel")
        }
    }
}

@MainActor private final class ConveyorPoster: NSView {
    let direction: Int
    var onSelect: ((Int) -> Void)?
    private(set) var span: HighlightSpan?
    private(set) var sample: GridPreviewSample?
    private var index: Int?
    private var pressedIndex: Int?
    private var pixelAspect = 1.0
    private var compact = false
    private let image = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let time = NSTextField(labelWithString: "")
    private let icon = NSImageView()

    override var isFlipped: Bool { true }

    init(direction: Int) {
        self.direction = direction
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor(srgbRed: 0.10, green: 0.11, blue: 0.13, alpha: 0.93).cgColor
        layer?.borderColor = Chrome.Palette.overMedia.rim.cgColor
        layer?.borderWidth = 1
        image.imageScaling = .scaleAxesIndependently
        image.alphaValue = 0.76
        name.font = .systemFont(ofSize: 10, weight: .semibold)
        name.textColor = Chrome.Palette.overMedia.secondaryText
        name.stringValue = direction < 0 ? "Previous" : "Next"
        time.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        time.textColor = Chrome.Palette.overMedia.text
        icon.image = NSImage(systemSymbolName: direction < 0 ? "chevron.left" : "chevron.right", accessibilityDescription: nil)
        icon.contentTintColor = FilmstripPlayhead.accent
        for view in [image, name, time, icon] { addSubview(view) }
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { nil }

    func present(span: HighlightSpan?, index: Int?, sample: GridPreviewSample?, pixelAspect: Double) {
        self.span = span
        self.index = span == nil ? nil : index
        pressedIndex = nil
        self.pixelAspect = pixelAspect
        isHidden = span == nil
        setAccessibilityHidden(span == nil)
        show(sample)
    }

    func show(_ sample: GridPreviewSample?) {
        self.sample = sample
        image.image = sample.map { NSImage(cgImage: $0.image, size: NSSize(width: $0.image.width, height: $0.image.height)) }
        let seconds = sample?.seconds ?? span?.start ?? 0
        time.stringValue = TimelinePositionText.clock(seconds)
        setAccessibilityLabel("\(name.stringValue) highlight at \(time.stringValue)")
        needsLayout = true
    }

    func setCompact(_ compact: Bool) {
        guard self.compact != compact else { return }
        self.compact = compact
        image.isHidden = compact
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let height = bounds.height
        let nameX: CGFloat = direction < 0 ? 24 : 9
        let iconX = direction < 0 ? 7 : width - 18
        icon.frame = NSRect(x: iconX, y: height - 33, width: 11, height: 10)
        name.frame = NSRect(x: nameX, y: height - 35, width: max(0, width - nameX - 20), height: 13)
        time.frame = NSRect(x: nameX, y: height - 19, width: max(0, width - nameX - 8), height: 13)
        guard let sample, !compact else { return }
        let rawWidth = CGFloat(sample.image.width) * pixelAspect
        let rawHeight = CGFloat(sample.image.height)
        let box = NSSize(width: max(1, width - 12), height: max(1, height - 42))
        let scale = min(box.width / rawWidth, box.height / rawHeight)
        let fitted = NSSize(width: rawWidth * scale, height: rawHeight * scale)
        image.frame = NSRect(x: (width - fitted.width) / 2, y: 4 + (box.height - fitted.height) / 2,
                             width: fitted.width, height: fitted.height)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    override func mouseDown(with event: NSEvent) { pressedIndex = index }

    override func mouseUp(with event: NSEvent) {
        defer { pressedIndex = nil }
        guard let pressedIndex, index == pressedIndex,
              bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onSelect?(pressedIndex)
    }

    override func accessibilityPerformPress() -> Bool {
        guard let index, !isHidden else { return false }
        onSelect?(index)
        return true
    }
}
