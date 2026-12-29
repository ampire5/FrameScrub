import AppKit
import CoreImage
import FrameScrubCore
import HomeChrome
import Synchronization

/// Groups are appended in discovery order. Drilling into a group freezes its member
/// list and suspends readings until the user returns to the overview.
@MainActor final class SceneAtlasView: NSView {
    var onSelect: ((GridPreviewSample) -> Void)?
    var onCancel: (() -> Void)?

    private let title = NSTextField(labelWithString: "Scene Atlas")
    private let summary = NSTextField(labelWithString: "")
    private let status = NSTextField(labelWithString: "")
    private let page = NSTextField(labelWithString: "")
    private let more = NSButton(title: "Sample More", target: nil, action: nil)
    private let back = NSButton()
    private let previous = NSButton()
    private let next = NSButton()
    private let exit = NSButton()
    private var cards: [SceneAtlasCard] = []
    private var source: GridPreviewSource?
    private var duration = 0.0
    private var aspect = 1.0
    private var jobs: [GridPreviewScheduler.Job] = []
    private var attempted = Set<Int>()
    private var limit = 0
    private let scheduler = GridPreviewScheduler()
    private var generation = GridPreviewGeneration()
    private var index = SceneAtlas()
    private var members: [GridPreviewSample] = []
    private var groups: [[GridPreviewSample]] = []
    private var allowed = false
    private var deferred = false
    private var failed = false
    private var selection = 0
    private var travel = 0.0
    private var lastWheel = 0.0
    private(set) var activeGroup: Int?
    private(set) var loading = false
    private(set) var sampleCount = 0
    var groupCount: Int { groups.count }
    var selectedSample: GridPreviewSample? {
        guard members.indices.contains(selection) else { return nil }
        return members[selection]
    }
    var retainedBytes: Int { groups.reduce(0) { $0 + $1.reduce(0) { $0 + $1.bytes } } }
    var benchState: String {
        "atlas groups=\(groups.count) samples=\(sampleCount)/\(limit) bytes=\(retainedBytes) " +
        "failed=\(failed) deferred=\(deferred) \(scheduler.status)"
    }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { !isHidden }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor(srgbRed: 0.055, green: 0.061, blue: 0.073, alpha: 1).cgColor
        Chrome.Palette.overMedia.apply(to: self)
        isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Scene Atlas")
        setAccessibilityHidden(true)
        for label in [title, summary, status, page] {
            label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            label.textColor = Chrome.Palette.overMedia.secondaryText
            label.lineBreakMode = .byTruncatingTail
            addSubview(label)
        }
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.textColor = Chrome.Palette.overMedia.text
        page.alignment = .center
        more.target = self
        more.action = #selector(sampleMore)
        more.controlSize = .small
        more.refusesFirstResponder = true
        addSubview(more)
        button(back, "chevron.backward", "Back to all groups (Esc)", #selector(goBack))
        button(previous, "chevron.left", "Previous page", #selector(previousPage))
        button(next, "chevron.right", "Next page", #selector(nextPage))
        button(exit, "xmark", "Close Scene Atlas", #selector(cancel))
        for _ in 0..<SceneAtlas.batchSize {
            let card = SceneAtlasCard(frame: .zero)
            card.owner = self
            cards.append(card)
            addSubview(card)
        }
    }

    required init?(coder: NSCoder) { nil }

    private func button(_ view: NSButton, _ icon: String, _ label: String, _ action: Selector) {
        view.image = NSImage(systemSymbolName: icon, accessibilityDescription: label)
        view.contentTintColor = Chrome.Palette.overMedia.text
        view.isBordered = false
        view.refusesFirstResponder = true
        view.toolTip = label
        view.setAccessibilityLabel(label)
        view.target = self
        view.action = action
        addSubview(view)
    }

    func open(source: GridPreviewSource, duration: Double, at seconds: Double, allowWork: Bool = true) {
        close()
        self.source = source
        self.duration = duration
        aspect = source.rotationClockwise % 180 == 0 ? source.sampleAspect : 1 / source.sampleAspect
        jobs = SceneAtlas.targets(duration: duration, time: seconds, index: source.index).enumerated().map {
            GridPreviewScheduler.Job(slot: $0.offset, cell: $0.element, animated: false, detail: false, hasPoster: false, requiresExactTarget: true)
        }
        limit = min(SceneAtlas.batchSize, jobs.count)
        isHidden = false
        setAccessibilityHidden(false)
        allowed = allowWork
        startBatch()
        refresh()
    }

    func close() {
        stopBatch()
        isHidden = true
        setAccessibilityHidden(true)
        for card in cards { card.reset() }
        source = nil
        jobs = []
        attempted = []
        index = SceneAtlas()
        groups = []
        sampleCount = 0
        limit = 0
        selection = 0
        activeGroup = nil
        members = []
        allowed = false
        failed = false
        travel = 0
    }

    func setWorkAllowed(_ allowed: Bool) {
        guard source != nil, allowed != self.allowed else { return }
        self.allowed = allowed
        if allowed { startBatch() } else { stopBatch() }
        refresh()
    }

    func resumeWorkIfNeeded() {
        if deferred { startBatch() }
    }

    private func stopBatch() {
        generation.cancel()
        scheduler.cancel()
        loading = false
        deferred = false
    }

    private func startBatch() {
        guard allowed, activeGroup == nil, !loading, let source else { return }
        let pending = jobs.prefix(limit).filter { !attempted.contains($0.slot) }
        guard !pending.isEmpty else { deferred = false; return }
        if source.foregroundIsBusy { deferred = true; return }
        loading = true
        deferred = false
        failed = false
        let ticket = generation.begin()
        // One private copy per batch. Only commit the classifier snapshot with its
        // corresponding picture; cancellation cannot leave a group without its cover.
        let batch = SceneAtlasBatch(index)
        scheduler.submit(source: source, jobs: pending, ticket: ticket, onPoster: { [weak self] slot, sample in
            guard !ticket.cancellation.isCancelled else { return }
            let signature = SceneSignature.of(CIImage(cgImage: sample.image))
            let (group, snapshot) = batch.working.withLock { state in
                let group = state.insert(pts: sample.pts, signature: signature)
                return (group, state)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation.accepts(ticket) else { return }
                self.attempted.insert(slot)
                self.index = snapshot
                guard let group else { return }
                if group == self.groups.count { self.groups.append([]) }
                self.groups[group].append(sample)
                self.sampleCount += 1
                self.refresh()
            }
        }) { [weak self] ticket, update in
            guard let self, self.generation.accepts(ticket),
                  case let .finished(deferred, failed, _) = update else { return }
            self.loading = false
            self.deferred = deferred
            self.failed = failed
            if !deferred, !failed { self.attempted.formUnion(pending.map(\.slot)) }
            self.refresh()
            // Readiness may have arrived between worker deferral and this callback.
            if deferred, self.source?.foregroundIsBusy == false { self.resumeWorkIfNeeded() }
        }
    }

    private var columns: Int { bounds.width >= 780 ? 4 : bounds.width >= 500 ? 3 : 2 }
    private var rows: Int { bounds.height >= 485 ? 3 : 2 }
    private var capacity: Int { rows * columns }
    private var count: Int { activeGroup.map { groups[$0].count } ?? groups.count }
    private var offset: Int { selection / capacity * capacity }

    override func layout() {
        super.layout()
        guard source != nil else { return }
        refresh()
    }

    private func refresh() {
        guard source != nil else { return }
        let width = bounds.width, height = bounds.height
        let pad: CGFloat = width < 500 ? 9 : 15
        let header: CGFloat = width < 565 ? 57 : 42
        let gap: CGFloat = 8
        let left = pad + (activeGroup == nil ? 0 : 26)
        back.isHidden = activeGroup == nil
        back.frame = NSRect(x: pad - 4, y: 7, width: 25, height: 24)
        title.stringValue = activeGroup.map { "Group \($0 + 1)" } ?? "Scene Atlas"
        title.frame = NSRect(x: left, y: 9, width: 98, height: 21)
        exit.frame = NSRect(x: width - pad - 22, y: 7, width: 24, height: 24)
        more.isHidden = activeGroup != nil || (limit == jobs.count && !failed)
        more.title = failed ? "Retry" : "Sample More"
        more.isEnabled = !loading && !deferred && allowed
        more.frame = NSRect(x: exit.frame.minX - 123, y: 6, width: 115, height: 26)
        let end = more.isHidden ? exit.frame.minX : more.frame.minX
        summary.frame = width < 565
            ? NSRect(x: pad, y: 33, width: max(1, width - 2 * pad), height: 16)
            : NSRect(x: title.frame.maxX, y: 11, width: max(1, end - title.frame.maxX), height: 17)
        if let activeGroup {
            let items = groups[activeGroup]
            summary.stringValue = "\(items.count) sampled frame\(items.count == 1 ? "" : "s") in time order"
        } else {
            let state = loading ? "  ·  Sampling…" : deferred ? "  ·  Waiting for playback" : failed ? "  ·  Some previews unavailable" : ""
            summary.stringValue = "\(groups.count) group\(groups.count == 1 ? "" : "s")  ·  \(sampleCount) of \(limit) sample\(limit == 1 ? "" : "s")" + state
        }
        previous.frame = NSRect(x: width - pad - 108, y: height - 33, width: 24, height: 25)
        next.frame = NSRect(x: width - pad - 24, y: height - 33, width: 24, height: 25)
        page.frame = NSRect(x: previous.frame.maxX, y: height - 28, width: 60, height: 17)
        previous.isEnabled = offset > 0
        next.isEnabled = offset + capacity < count
        page.stringValue = "\(offset / capacity + 1) / \(max(1, (count + capacity - 1) / capacity))"
        status.frame = NSRect(x: pad, y: height - 28, width: max(1, previous.frame.minX - pad - 5), height: 16)
        status.stringValue = activeGroup == nil
            ? "Select a group to see visually similar frames"
            : "Return to open frame  ·  Esc to show groups"
        let available = max(1, height - header - 39)
        let remaining = loading ? min(limit, capacity) : count - offset
        let n = min(columns, max(1, remaining))
        let lines = min(rows, max(1, (remaining + n - 1) / n))
        let w = floor((width - 2 * pad - gap * CGFloat(n - 1)) / CGFloat(n))
        let h = floor((available - gap * CGFloat(lines - 1)) / CGFloat(lines))
        for (i, card) in cards.enumerated() {
            let id = offset + i
            guard i < capacity, id < count else { card.reset(); continue }
            let list = activeGroup == nil ? groups[id] : [members[id]]
            card.frame = NSRect(x: pad + CGFloat(i % n) * (w + gap), y: header + CGFloat(i / n) * (h + gap),
                                width: max(1, w), height: max(1, h))
            card.show(item: id, samples: list, cover: activeGroup == nil, selected: id == selection,
                      duration: duration, aspect: aspect)
        }
    }

    @objc func sampleMore() {
        guard !loading, activeGroup == nil else { return }
        if !failed { limit = min(jobs.count, limit + SceneAtlas.batchSize) }
        startBatch()
        refresh()
    }

    @objc func goBack() {
        guard let group = activeGroup else { cancel(); return }
        activeGroup = nil
        members = []
        selection = group
        startBatch()
        refresh()
    }

    fileprivate func activate(_ id: Int) {
        guard allowed, (0..<count).contains(id) else { return }
        if activeGroup != nil {
            onSelect?(members[id])
        } else {
            stopBatch()
            activeGroup = id
            members = groups[id].sorted { $0.pts < $1.pts }
            selection = 0
            refresh()
        }
    }

    func confirmSelected() { activate(selection) }
    @objc private func cancel() { onCancel?() }
    @objc private func previousPage() { navigate(to: offset - capacity) }
    @objc private func nextPage() { navigate(to: offset + capacity) }

    private func navigate(to id: Int) {
        guard count > 0 else { return }
        selection = max(0, min(count - 1, id))
        refresh()
    }

    @discardableResult func handleKey(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return false }
        switch event.keyCode {
        case 53: goBack()
        case 36, 76: if !event.isARepeat { confirmSelected() }
        case 123: navigate(to: selection - 1)
        case 124: navigate(to: selection + 1)
        case 125: navigate(to: selection + columns)
        case 126: navigate(to: selection - columns)
        case 116: previousPage()
        case 121: nextPage()
        default: return false
        }
        return true
    }

    override func keyDown(with event: NSEvent) {
        if !handleKey(event) { super.keyDown(with: event) }
    }

    override func scrollWheel(with event: NSEvent) {
        guard event.momentumPhase.isEmpty else { return }
        if event.phase == .began || event.timestamp - lastWheel > GestureAxisLock.restGap { travel = 0 }
        lastWheel = event.timestamp
        let delta = abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) ? event.scrollingDeltaY : event.scrollingDeltaX
        guard delta != 0 else { return }
        travel += event.hasPreciseScrollingDeltas ? delta : delta > 0 ? 32 : -32
        guard abs(travel) >= 32 else { return }
        if travel > 0, previous.isEnabled { previousPage() }
        if travel < 0, next.isEnabled { nextPage() }
        travel = 0
    }
}

private final class SceneAtlasBatch: Sendable {
    let working: Mutex<SceneAtlas>
    init(_ state: SceneAtlas) { working = Mutex(state) }
}

@MainActor private final class SceneAtlasCard: NSView {
    weak var owner: SceneAtlasView?
    private var item: Int?
    private var pressed: Int?
    private var samples: [GridPreviewSample] = []
    private var coverPTS: Int64?
    private var duration = 1.0
    private var aspect: CGFloat = 1
    private var selected = false
    private var caption = ""

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        isHidden = true
    }

    required init?(coder: NSCoder) { nil }

    func reset() {
        guard item != nil else { return }
        item = nil
        pressed = nil
        samples = []
        coverPTS = nil
        isHidden = true
        layer?.contents = nil
        setAccessibilityHidden(true)
    }

    func show(item: Int, samples: [GridPreviewSample], cover: Bool, selected: Bool, duration: Double, aspect: CGFloat) {
        let name = cover
            ? "Group \(item + 1)   ·   \(samples.count) frame\(samples.count == 1 ? "" : "s")"
            : FrameNaming.timecode(samples[0].seconds)
        guard self.item != item || self.selected != selected || caption != name || coverPTS != samples[0].pts else { return }
        self.item = item
        coverPTS = samples[0].pts
        self.samples = samples.count > 1 ? samples.sorted { $0.pts < $1.pts } : samples
        self.selected = selected
        self.duration = duration
        self.aspect = aspect
        caption = name
        isHidden = false
        setAccessibilityHidden(false)
        setAccessibilityLabel(name)
        setAccessibilitySelected(selected)
        needsDisplay = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let sample = samples.first, let context = NSGraphicsContext.current?.cgContext else { return }
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8)
        NSColor(white: 0.1, alpha: 1).setFill()
        path.fill()
        path.addClip()
        let picture = NSRect(x: 0, y: 33, width: bounds.width, height: max(1, bounds.height - 33))
        let ratio = CGFloat(sample.image.width) * aspect / CGFloat(sample.image.height)
        // An almost static recording may have just one group. Show a spread of its
        // appearances instead of stretching one low-resolution poster across the window.
        let limit = min(9, samples.count)
        let columns = min(limit, max(1, Int(min(9, ceil(picture.width / (320 * min(1, ratio)))))))
        let rows = min(limit / columns, max(1, Int(min(9, ceil(picture.height * ratio / 320)))))
        let slots = columns * rows
        let w = picture.width / CGFloat(columns), h = picture.height / CGFloat(rows)
        let height = max(1, min(h - 2, (w - 2) / ratio))
        context.interpolationQuality = .low
        for slot in 0..<slots {
            let index = slot * (samples.count - 1) / max(1, slots - 1)
            let x = picture.minX + w * (CGFloat(slot % columns) + 0.5)
            let y = picture.maxY - h * (CGFloat(slot / columns) + 0.5)
            context.draw(samples[index].image, in: NSRect(x: x - height * ratio / 2, y: y - height / 2,
                                                          width: height * ratio, height: height))
        }
        let accent = FilmstripPlayhead.accent
        let track = NSRect(x: 9, y: 7, width: max(1, bounds.width - 18), height: 2)
        NSColor.white.withAlphaComponent(0.18).setFill()
        track.fill()
        accent.setFill()
        for frame in samples {
            let position = max(0, min(1, frame.seconds / duration))
            NSRect(x: track.minX + position * (track.width - 3), y: 6, width: 3, height: 4).fill()
        }
        let font = NSFont.monospacedDigitSystemFont(ofSize: bounds.width < 136 ? 10 : 11, weight: .medium)
        (caption as NSString).draw(at: NSPoint(x: 9, y: 14), withAttributes: [
            .font: font, .foregroundColor: Chrome.Palette.overMedia.text
        ])
        (selected ? accent : NSColor.white.withAlphaComponent(0.18)).setStroke()
        path.lineWidth = selected ? 4 : 1
        path.stroke()
    }

    override func mouseDown(with event: NSEvent) { pressed = item }

    override func mouseUp(with event: NSEvent) {
        defer { pressed = nil }
        guard let item, pressed == item, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        owner?.activate(item)
    }

    override func accessibilityPerformPress() -> Bool {
        guard let item, let owner else { return false }
        owner.activate(item)
        return true
    }
}
