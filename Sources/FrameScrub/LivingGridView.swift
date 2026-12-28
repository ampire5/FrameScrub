import AppKit
import FrameScrubCore
import HomeChrome
import MouseContract
import QuartzCore

private final class GridViewport: NSView {
    override var isFlipped: Bool { true }
}

/// The contact sheet retains its views across visits. Only the current page can receive a picture.
@MainActor final class LivingGridView: NSView {
    enum WheelMode { case pan, zoom }

    private struct WaveRequest {
        let autoAnimate: Bool
        let hoverDetail: Int?
        let explicitlyAnimate: Bool
    }

    var onSelect: ((GridPreviewSample) -> Void)?
    var onStepVideo: ((Int) -> Void)?
    var selectedPictureRect: CGRect? {
        guard let tile = tiles[safe: selected] else { return nil }
        return tile.convert(tile.bounds, to: nil)
    }
    private var videoSwipe: CGFloat = 0
    private var steppedVideo = false
    var onCancel: (() -> Void)?
    var onHighlights: (() -> Void)?
    var acceptsPointerPreview = true
    var selectedSample: GridPreviewSample? { tiles[safe: selected]?.shown }
    var selectedSpanID: Int? { cells[safe: selected]?.spanID }
    var visibleSourceRange: Range<Double>? {
        if model?.isProgram == true, let first = cells.first, let last = cells.last {
            return first.range.lowerBound..<last.range.upperBound
        }
        return model?.range
    }
    private(set) var pictureUpdates = 0
    private(set) var motionTransitions = 0
    private(set) var simultaneousMovingTiles = 0
    var readyTileCount: Int { tiles.prefix(cells.count).filter { $0.poster != nil }.count }
    var visibleTileCount: Int { cells.count }
    var benchState: String {
        "allowed=\(workAllowed) hidden=\(isHidden) tiles=\(readyTileCount)/\(visibleTileCount) "
            + "deferred=\(deferredRequest != nil) \(scheduler.status) "
            + "mode=\(motion.title) changes=\(motionTransitions) reduced=\(reduceMotion) pressure=\(pressureRestricted) "
            + "foreground=\(source?.foregroundIsBusy ?? false) result=\(lastPreviewDiagnostic ?? "none")"
    }
    var retainedImageBytes: Int {
        var seen = Set<ObjectIdentifier>()
        var bytes = 0
        for tile in tiles {
            for sample in tile.sequence + [tile.poster, tile.shown].compactMap({ $0 }) {
                if seen.insert(ObjectIdentifier(sample.image)).inserted { bytes += sample.bytes }
            }
        }
        for tile in alternate {
            for sample in tile.frames + [tile.poster].compactMap({ $0 }) {
                if seen.insert(ObjectIdentifier(sample.image)).inserted { bytes += sample.bytes }
            }
        }
        return bytes
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { !isHiddenOrHasHiddenAncestor }

    private let ruler = GridPositionView(frame: .zero)
    private var entryTime = 0.0
    private var tileTop: CGFloat = 0
    var topClearance: CGFloat = 0 {
        didSet { if oldValue != topClearance { needsLayout = true } }
    }
    var toolbarVisible: Bool {
        !title.isHidden && title.frame.minY >= topClearance &&
            (buttons + [modeButton]).allSatisfy { bounds.contains($0.frame) && $0.frame.minY >= topClearance }
    }

    private let title = NSTextField(labelWithString: "Contact Sheet")
    private let rangeLabel = NSTextField(labelWithString: "")
    private let hint = NSTextField(labelWithString: "")
    private let backward = NSButton()
    private let forward = NSButton()
    private let zoomOut = NSButton()
    private let zoomIn = NSButton()
    private let modeButton = NSButton()
    private let replay = NSButton()
    private let density = NSButton()
    private let highlights = NSButton()
    private let closeButton = NSButton()
    private lazy var buttons = [backward, forward, zoomOut, zoomIn, replay, density, highlights, closeButton]
    private var tiles: [GridTileView] = []
    private var source: GridPreviewSource?
    private var model: LivingGridLayout?
    private var cells: [LivingGridLayout.Cell] = []
    private var selected = 0
    private var hover: Int?
    private var simulatedPointer: NSPoint?
    private var detail: Int?
    private var pressed: (tile: Int, sample: GridPreviewSample)?
    private var sizeChangePending = false
    private var columns = 0
    private var capacity = 0
    private(set) var dense = false
    private var regularMotion: GridPreviewScheduler.Motion = .all
    private struct SavedTile {
        let range: Range<Double>
        let poster: GridPreviewSample?
        let side: Int
        let frames: [GridPreviewSample]
    }
    // Only the other density of this viewport can be parked. No file-to-file cache.
    private var alternate: [SavedTile] = []
    private var scheduledSide = 0
    private(set) var motion: GridPreviewScheduler.Motion = .all
    private var workAllowed = false
    private var pressureRestricted = false
    private var scheduler = GridPreviewScheduler()
    private var generation = GridPreviewGeneration()
    private var waveRequest: WaveRequest?
    private var deferredRequest: WaveRequest?
    private var lastPreviewDiagnostic: String?
    private var hoverDelay: DispatchWorkItem?
    private var waveTimer: Timer?
    private(set) var movingSlots: [Int] = []
    private var playbackOrigin = 0.0
    private var reduceMotion = false
    private var memoryPressure: DispatchSourceMemoryPressure?
    private var optionsObserver: NSObjectProtocol?
    private var tracking: NSTrackingArea?
    private var ringSteps = RelativeStepAccumulator()
    private var rollerSteps = RelativeStepAccumulator()
    private var lastRoll = 0.0
    private var wheelAxis = GestureAxisLock()
    private var wheelMode = WheelMode.pan
    private var wheelTravel = 0.0
    private var lastWheelTime: TimeInterval = 0
    private var wheelZoomed = false
    private var pinched = false
    private var pinchTravel = 0.0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor(srgbRed: 0.055, green: 0.061, blue: 0.073, alpha: 1).cgColor
        layer?.masksToBounds = true
        Chrome.Palette.overMedia.apply(to: self)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Living Contact Sheet")
        setAccessibilityHidden(true)
        isHidden = true
        viewport.wantsLayer = true
        viewport.layer?.masksToBounds = true
        addSubview(viewport)
        ruler.onJump = { [weak self] time in
            guard let self, self.model != nil else { return }
            self.model?.center(on: time)
            self.updateProjection(force: true)
        }
        addSubview(ruler)
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.textColor = Chrome.Palette.overMedia.text
        rangeLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        rangeLabel.textColor = Chrome.Palette.overMedia.secondaryText
        rangeLabel.lineBreakMode = .byTruncatingTail
        hint.font = .systemFont(ofSize: 11, weight: .medium)
        hint.textColor = Chrome.Palette.overMedia.secondaryText
        hint.lineBreakMode = .byTruncatingTail
        for label in [title, rangeLabel, hint] { addSubview(label) }
        button(backward, "chevron.left", "Previous row or page", #selector(previousPage))
        button(forward, "chevron.right", "Next row or page", #selector(nextPage))
        button(zoomOut, "minus", "Zoom out", #selector(backLevel))
        button(zoomIn, "plus", "Zoom in", #selector(zoomSelected))
        button(modeButton, "play.fill", "Toggle moving previews (Space)", #selector(togglePreviewMotion))
        button(replay, "arrow.clockwise", "Replay moving previews (R)", #selector(replayWave))
        button(density, "square.grid.3x3", "Dense poster sheet (D)", #selector(toggleDensity))
        for control in [modeButton, density] {
            control.wantsLayer = true
            control.layer?.cornerRadius = 7
            control.imageHugsTitle = true
            control.imagePosition = .imageLeading
            control.font = .systemFont(ofSize: 12, weight: .semibold)
        }
        button(highlights, "slider.horizontal.3", "Highlights options", #selector(showHighlights))
        button(closeButton, "xmark", "Close contact sheet", #selector(cancel))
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

    func open(source: GridPreviewSource, duration: Double, at seconds: Double, spans: [LivingGridLayout.Span]? = nil,
              allowWork: Bool = true) {
        close()
        guard let layout = LivingGridLayout(duration: duration, focus: seconds, spans: spans) else { return }
        self.source = source
        model = layout
        entryTime = layout.focus
        workAllowed = allowWork
        pictureUpdates = 0
        motionTransitions = 0
        simultaneousMovingTiles = 0
        lastPreviewDiagnostic = nil
        pressureRestricted = false
        isHidden = false
        setAccessibilityHidden(false)
        reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        optionsObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.accessibilityOptionsChanged() }
        }
        let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        pressure.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.shedMotion() }
        }
        pressure.resume()
        memoryPressure = pressure
        if !bounds.isEmpty { updateProjection(force: true) }
        needsLayout = true
    }

    func close() {
        layer?.removeAnimation(forKey: "fromCard")
        onStepVideo = nil
        endScroll()
        stopWork()
        memoryPressure?.cancel()
        memoryPressure = nil
        if let optionsObserver { NSWorkspace.shared.notificationCenter.removeObserver(optionsObserver) }
        optionsObserver = nil
        alternate.removeAll()
        source = nil
        model = nil
        simulatedPointer = nil
        workAllowed = false
        isHidden = true
        setAccessibilityHidden(true)
        capacity = 0
        cells.removeAll()
        for tile in tiles { tile.reset() }
        pressed = nil
        sizeChangePending = false
        ringSteps = RelativeStepAccumulator()
        rollerSteps = RelativeStepAccumulator()
        wheelAxis.reset()
        wheelTravel = 0
        lastWheelTime = 0
    }

    func setWorkAllowed(_ allowed: Bool) {
        guard model != nil, allowed != workAllowed else { return }
        workAllowed = allowed
        if allowed {
            schedule(autoAnimate: true)
        } else {
            endScroll()
            pressed = nil
            alternate.removeAll()
            stopWork()
        }
    }

    func resumeWorkIfNeeded() {
        guard workAllowed, let request = deferredRequest else { return }
        schedule(autoAnimate: request.autoAnimate, hoverDetail: request.hoverDetail,
                 explicitlyAnimate: request.explicitlyAnimate)
    }

    func updateIndex(_ index: FrameIndex) {
        guard source != nil, source?.index.isExact != true || !index.isExact else { return }
        source?.index = index
        if pressed != nil { sizeChangePending = true }
        else { updateProjection(force: true) }
    }

    func setMotion(_ mode: GridPreviewScheduler.Motion) {
        guard motion != mode else { return }
        motion = mode
        guard model != nil else { return }
        if dense, mode == .all {
            regularMotion = mode
            toggleDensity()
            return
        }
        stopWork()
        updateChrome()
        schedule(autoAnimate: mode != .posters, explicitlyAnimate: mode != .posters)
    }

    @objc func togglePreviewMotion() {
        setMotion(motion.next)
    }

    // Round up in 64-pixel steps to avoid new decodes for small size changes.
    private var posterSide: Int {
        guard let tile = tiles.first else { return 0 }
        let points = max(tile.bounds.width, tile.bounds.height - 21)
        let pixels = Int(ceil(points * (window?.backingScaleFactor ?? 2)))
        let ceiling = pressureRestricted ? 256 : dense ? 512 : 1280
        return min(ceiling, max(128, (pixels + 63) / 64 * 64))
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        refineIfNeeded()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        refineIfNeeded()
    }

    private func refineIfNeeded() {
        if model != nil, !inLiveResize, pressed == nil, posterSide > scheduledSide {
            schedule(autoAnimate: true)
        }
    }

    override func layout() {
        super.layout()
        guard model != nil else { return }
        updateProjection(force: false)
        arrange()
        refineIfNeeded()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let tracking = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow],
                                      owner: self, userInfo: nil)
        self.tracking = tracking
        addTrackingArea(tracking)
    }

    private func updateProjection(force: Bool, scrolling: Bool = false, switchingDensity: Bool = false,
                                  returning: [GridPreviewSample] = []) {
        guard let model, let source else { return }
        let columns = dense ? min(10, max(3, Int(bounds.width / 110))) : bounds.width >= 780 ? 4 : bounds.width >= 490 ? 3 : 2
        let rows = dense ? min(6, max(2, Int((bounds.height - 96) / 83))) : bounds.height >= 300 ? 3 : 2
        let capacity = columns * rows
        guard force || self.capacity != capacity || self.columns != columns else { return }
        if pressed != nil {
            sizeChangePending = true
            return
        }
        if !scrolling { endScroll() }
        self.columns = columns
        self.capacity = capacity
        let updated = model.cells(capacity: capacity, index: source.index)
        // Panning adds the same step in a different order. Compare bounds with
        // rounding tolerance and still validate every retained presentation time.
        let tolerance = model.duration.ulp * 16
        let current = zip(cells, tiles).map { cell, tile in
            SavedTile(range: cell.range, poster: tile.poster, side: tile.completedSide,
                      frames: tile.sequence)
        }
        let previous = switchingDensity ? alternate : current
        alternate = switchingDensity && !pressureRestricted ? current : []
        var carried: [Int: [GridPreviewSample]] = [:]
        stopWork()
        cells = updated
        selected = model.selected(in: updated) ?? 0
        while tiles.count < cells.count {
            let tile = GridTileView(frame: .zero)
            tile.slot = tiles.count
            tile.owner = self
            // Leave all toolbar views above tiles, including the magnified hover tile.
            viewport.addSubview(tile)
            tiles.append(tile)
        }
        for (slot, tile) in tiles.enumerated() {
            guard cells.indices.contains(slot) else { tile.reset(); continue }
            let cell = cells[slot]
            let pixelAspect = source.rotationClockwise % 180 == 0 ? source.sampleAspect : 1 / source.sampleAspect
            tile.prepare(for: cell, pixelAspect: pixelAspect)
            let match = previous.first {
                abs($0.range.lowerBound - cell.range.lowerBound) <= tolerance &&
                abs($0.range.upperBound - cell.range.upperBound) <= tolerance
            }
            if scrolling || switchingDensity, let frames = match?.frames, frames.count > 1,
               frames.allSatisfy({ cell.range.contains($0.seconds) }) {
                carried[slot] = frames
            }
            var poster = match?.poster.flatMap { cell.range.contains($0.seconds) ? $0 : nil }
            if poster == nil, scrolling {
                poster = returning.first { cell.range.contains($0.seconds) }
            }
            if poster == nil, switchingDensity, dense {
                // A regular loop can cover several dense cells. Borrow the closest
                // actual picture in each cell before requesting another decode.
                for saved in current where saved.range.overlaps(cell.range) {
                    for frame in saved.frames where cell.range.contains(frame.seconds) {
                        if let best = poster, abs(best.seconds - cell.target) <= abs(frame.seconds - cell.target) { continue }
                        poster = frame
                    }
                }
            }
            tile.setPoster(poster ?? source.readyPoster(for: cell, maximumBytes: dense ? 1 << 20 : 4 << 20))
            if poster != nil, let match { tile.completedSide = match.side }
        }
        updateChrome()
        arrange()
        schedule(autoAnimate: true, carried: carried)
    }

    private func arrange() {
        let width = bounds.width
        let height = bounds.height
        let margin: CGFloat = width < 440 ? 9 : 15
        let compact = width < 560
        let narrow = width < 405
        let buttonWidth: CGFloat = narrow ? min(28, max(18, (width - margin * 2 - 16) / 9)) : compact ? 27 : 32
        let y = topClearance + 8
        let controlsY = narrow ? y + 24 : y
        title.frame = NSRect(x: margin, y: y + (narrow ? 0 : 4), width: 112, height: 21)
        var trailing = width - margin
        for button in [closeButton, highlights, replay, density, modeButton, zoomIn, zoomOut, forward, backward] {
            let labeled = button === density || button === modeButton
            let span: CGFloat = labeled && !compact ? 88 : buttonWidth
            if button === zoomIn || button === density { trailing -= 6 }
            trailing -= span
            button.frame = NSRect(x: trailing, y: controlsY, width: span, height: 28)
            if labeled {
                button.imagePosition = compact ? .imageOnly : .imageLeading
                trailing -= 3
            }
        }
        let timeAvail = (narrow ? width - margin : trailing) - title.frame.maxX - 8
        let wrapTime = timeAvail < 285
        let rulerTop = controlsY + 30 + (wrapTime ? 20 : 0)
        rangeLabel.frame = wrapTime
            ? NSRect(x: margin, y: controlsY + 30, width: max(0, width - margin * 2), height: 17)
            : NSRect(x: title.frame.maxX + 4, y: y + 5, width: timeAvail, height: 18)
        ruler.frame = NSRect(x: margin, y: rulerTop, width: max(0, width - margin * 2), height: 22)
        hint.frame = NSRect(x: margin, y: max(0, height - 22), width: max(0, width - margin * 2), height: 16)
        let top = ruler.frame.maxY + 5
        let band = NSRect(x: 0, y: top, width: width, height: max(1, height - top - 28))
        if viewport.frame != band {
            endScroll()
            viewport.frame = band
            viewport.setBoundsOrigin(band.origin)
        }
        tileTop = top
        let gap: CGFloat = dense ? 5 : 8
        let displayColumns = max(1, min(columns, cells.count))
        let displayRows = max(1, (cells.count + displayColumns - 1) / displayColumns)
        let tileWidth = max(1, floor((width - margin * 2 - gap * CGFloat(displayColumns - 1)) / CGFloat(displayColumns)))
        let tileHeight = max(1, floor((height - top - 28 - gap * CGFloat(displayRows - 1)) / CGFloat(displayRows)))
        for (slot, tile) in tiles.prefix(cells.count).enumerated() {
            tile.frame = NSRect(x: margin + CGFloat(slot % displayColumns) * (tileWidth + gap),
                                y: top + CGFloat(slot / displayColumns) * (tileHeight + gap),
                                width: tileWidth, height: tileHeight)
        }
        updateDetailTransform()
    }

    private func updateChrome() {
        guard let model else { return }
        let range = visibleSourceRange ?? model.range
        let focus = range.contains(model.focus) ? model.focus : cells[safe: selected]?.target ?? model.focus
        ruler.display(duration: model.duration, entry: entryTime, focus: focus, range: range, canJump: !model.isProgram)
        let position = TimelinePositionText.position(focus, duration: model.duration)
        if let page = model.pageInfo(capacity: capacity) {
            rangeLabel.stringValue = "Page \(page.page) of \(page.count)   ·   \(position)"
            backward.isEnabled = page.page > 1
            forward.isEnabled = page.page < page.count
            hint.stringValue = "Scroll to change pages · Return to watch · Esc to close"
        } else {
            let showTenths = model.range.upperBound - model.range.lowerBound < 2
            let start = TimelinePositionText.clock(model.range.lowerBound, tenths: showTenths)
            let end = TimelinePositionText.clock(model.range.upperBound, tenths: showTenths)
            let zoom = model.duration / (model.range.upperBound - model.range.lowerBound)
            let extent = model.canGoBack ? "   ·   \(start) – \(end)" : ""
            rangeLabel.stringValue = "\(position)   ·   \(Int(100 * focus / model.duration))%\(extent)" +
                (model.canGoBack ? String(format: "   ·   %.1f×", zoom) : "")
            backward.isEnabled = model.range.lowerBound > 0
            forward.isEnabled = model.range.upperBound < model.duration
            hint.stringValue = model.canGoBack
                ? "Scroll to move · Option-scroll to zoom · Return to watch · Esc to close"
                : "Option-scroll or pinch to zoom · Return to watch · Esc to close"
        }
        zoomOut.isEnabled = model.canGoBack
        zoomIn.isEnabled = cells[safe: selected]?.canZoom == true
        density.contentTintColor = dense ? FilmstripPlayhead.accent : Chrome.Palette.overMedia.text
        density.title = dense ? "Regular" : "Dense"
        density.toolTip = dense ? "Restore regular grid (D)" : "Show more stills (D)"
        density.setAccessibilityLabel(density.toolTip)
        let tint = FilmstripPlayhead.accent.withAlphaComponent(0.16).cgColor
        let neutral = NSColor.white.withAlphaComponent(0.08).cgColor
        density.layer?.backgroundColor = dense ? tint : neutral
        modeButton.layer?.backgroundColor = motion == .posters ? neutral : tint
        let moving = motion != .posters
        modeButton.title = motion.title
        modeButton.image = NSImage(systemSymbolName: motion.symbol, accessibilityDescription: nil)
        modeButton.contentTintColor = moving ? FilmstripPlayhead.accent : Chrome.Palette.overMedia.text
        modeButton.setAccessibilityLabel("Previews: \(motion.title). Switch to \(motion.next.title)")
        modeButton.toolTip = "Space or right-click · Change preview mode\n1 · Stills   2 · Hover   3 · All"
        hint.stringValue = "Right-click / Space · \(motion.next.title)     TB900 upper left / D · \(density.title)     " + hint.stringValue
        replay.isEnabled = motion == .all && !cells.isEmpty
        for (offset, tile) in tiles.prefix(cells.count).enumerated() { tile.highlight(offset == selected) }
    }

    private func schedule(autoAnimate: Bool, hoverDetail: Int? = nil, explicitlyAnimate: Bool = false,
                          carried: [Int: [GridPreviewSample]] = [:]) {
        guard workAllowed, let source, !cells.isEmpty else { return }
        generation.cancel()
        scheduler.cancel()
        deferredRequest = nil
        waveRequest = WaveRequest(autoAnimate: autoAnimate, hoverDetail: hoverDetail,
                                  explicitlyAnimate: explicitlyAnimate)
        clearWave()
        let canAnimate = !pressureRestricted && (!reduceMotion || explicitlyAnimate)
        if motion == .hover, autoAnimate { hover = pointedSlot }
        detail = canAnimate && motion == .hover ? (autoAnimate ? hover : hoverDetail) : nil
        updateDetailTransform()
        let order = cells.indices.sorted {
            let lhs = abs($0 - selected)
            let rhs = abs($1 - selected)
            return lhs == rhs ? $0 < $1 : lhs < rhs
        }
        let animated: Set<Int>
        if let detail { animated = [detail] }
        else if canAnimate, autoAnimate, motion == .all { animated = Set(order) }
        else { animated = [] }
        for (slot, frames) in carried where animated.contains(slot) {
            tiles[slot].sequence = frames
        }
        if !animated.isDisjoint(with: carried.keys) {
            startWave(continuing: true)
        }
        scheduledSide = posterSide
        // Sweep dense posters in presentation order to reuse the decoder cursor.
        let priority = dense ? [selected] + cells.indices.filter { $0 != selected } : order
        let work = priority.sorted { animated.contains($0) && !animated.contains($1) }.compactMap { offset in
            let moving = animated.contains(offset)
            if moving, carried[offset] != nil { return nil as GridPreviewScheduler.Job? }
            // Bound aggregate decoded RGBA residency, including square video.
            let limit = motion == .all ? 512 : 1280
            let side = moving ? min(limit, offset == detail ? scheduledSide + 192 : scheduledSide) : scheduledSide
            let hasPoster = tiles[offset].completedSide >= side
            guard moving || !hasPoster else { return nil as GridPreviewScheduler.Job? }
            return GridPreviewScheduler.Job(slot: offset, cell: cells[offset], animated: moving,
                                            detail: offset == detail, hasPoster: hasPoster, pixelSide: side)
        }
        guard !work.isEmpty else { waveRequest = nil; return }
        for job in work { tiles[job.slot].requestedSide = job.pixelSide ?? 0 }
        let ticket = generation.begin()
        scheduler.submit(source: source, jobs: work, ticket: ticket) { [weak self] ticket, update in
            self?.receive(update, for: ticket)
        }
    }

    private func receive(_ update: GridPreviewScheduler.Update, for ticket: GridPreviewGeneration.Ticket) {
        guard workAllowed, generation.accepts(ticket) else { return }
        switch update {
        case .pictures(let slot, let images, let isDetail):
            guard let first = images.first, cells.indices.contains(slot), let tile = tiles[safe: slot] else { return }
            // A source smaller than the request is already at full quality.
            tile.completedSide = max(tile.completedSide, tile.requestedSide)
            if tile.posterSide < max(first.image.width, first.image.height) {
                tile.setPoster(first)
                pictureUpdates += 1
            }
            guard images.count > 1, !isDetail || detail == slot, !movingSlots.contains(slot) else { return }
            tile.sequence = images
            if waveTimer == nil { startWave() }
            else {
                movingSlots.append(slot)
                simultaneousMovingTiles = movingSlots.count
            }
        case .finished(let wasDeferred, let failed, let diagnostic):
            deferredRequest = wasDeferred ? waveRequest : nil
            waveRequest = nil
            lastPreviewDiagnostic = diagnostic
            if failed, readyTileCount < visibleTileCount { hint.stringValue = "Some previews are unavailable · Replay to retry" }
            // Foreground readiness may have arrived while this deferred result was on its way.
            if wasDeferred, source?.foregroundIsBusy == false { resumeWorkIfNeeded() }
        }
    }

    private func stopWork() {
        generation.cancel()
        scheduler.cancel()
        hoverDelay?.cancel()
        hoverDelay = nil
        hover = nil
        detail = nil
        deferredRequest = nil
        waveRequest = nil
        clearWave()
        updateDetailTransform()
    }

    private func clearWave() {
        waveTimer?.invalidate()
        waveTimer = nil
        simultaneousMovingTiles = 0
        movingSlots.removeAll(keepingCapacity: true)
        for tile in tiles where !tile.sequence.isEmpty {
            tile.sequence.removeAll()
            if pressed?.tile != tile.slot { tile.show(tile.poster) }
        }
    }

    private func startWave(continuing: Bool = false) {
        guard workAllowed, waveTimer == nil else { return }
        movingSlots = tiles.prefix(cells.count).filter { $0.sequence.count > 1 }.map(\.slot)
        guard !movingSlots.isEmpty else { return }
        simultaneousMovingTiles = movingSlots.count
        if !continuing { playbackOrigin = CACurrentMediaTime() }
        let timer = Timer(timeInterval: detail == nil ? 1 / 16 : 1 / 24, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            MainActor.assumeIsolated { self.tick() }
        }
        timer.tolerance = 0.008
        waveTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        tick()
    }

    private func tick() {
        let now = CACurrentMediaTime()
        // Never decode on a loop. Skip missed ticks using the original PTS clock.
        guard workAllowed, !isHiddenOrHasHiddenAncestor, !movingSlots.isEmpty,
              motion == .all || (motion == .hover && detail == hover && hover != nil) else {
            clearWave()
            return
        }
        for slot in movingSlots where pressed?.tile != slot {
            let tile = tiles[slot]
            guard let first = tile.sequence.first else { continue }
            // A zoomed cell may contain much less than a two-second clip.
            let length = min(GridPreviewScheduler.loopSeconds, cells[slot].range.upperBound - first.seconds)
            guard length > 0 else { continue }
            let seconds = (now - playbackOrigin).truncatingRemainder(dividingBy: length)
            let frame = tile.sequence.last { $0.seconds <= first.seconds + seconds } ?? first
            if tile.shown?.pts != frame.pts {
                pictureUpdates += 1
                motionTransitions += 1
            }
            tile.show(frame)
        }
    }

    private func shedMotion() {
        endScroll()
        alternate.removeAll()
        pressureRestricted = true
        schedule(autoAnimate: false)
    }

    private func accessibilityOptionsChanged() {
        let updated = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard reduceMotion != updated else { return }
        endScroll()
        reduceMotion = updated
        schedule(autoAnimate: false)
    }

    private func point(_ event: NSEvent) -> NSPoint { convert(event.locationInWindow, from: nil) }
    private func slot(at point: NSPoint) -> Int? {
        guard viewport.frame.contains(point) else { return nil }
        let local = viewport.convert(point, from: self)
        return tiles.prefix(cells.count).first { $0.frame.contains(local) }?.slot
    }

    private var pointedSlot: Int? {
        guard !scrolling else { return nil }
        if !acceptsPointerPreview { return simulatedPointer.flatMap { slot(at: $0) } }
        guard let window else { return nil }
        return slot(at: convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }

    override func mouseMoved(with event: NSEvent) {
        guard acceptsPointerPreview else { return }
        updatePointer(point(event))
    }

    override func mouseExited(with event: NSEvent) {
        guard acceptsPointerPreview else { return }
        updatePointer(nil)
    }

    func updatePointer(_ point: NSPoint?) {
        if !acceptsPointerPreview { simulatedPointer = point }
        guard workAllowed, !scrolling, motion == .hover, pressed == nil else { return }
        let next = point.flatMap { slot(at: $0) }
        guard next != hover else { return }
        hover = next
        hoverDelay?.cancel()
        // Stop the old tile immediately. Only starting the next decoder is delayed.
        if detail != nil { schedule(autoAnimate: false) }
        guard let next, !reduceMotion, !pressureRestricted else { return }
        let pending = DispatchWorkItem { [weak self] in
            guard let self, self.motion == .hover, self.hover == next, self.pressed == nil else { return }
            self.schedule(autoAnimate: false, hoverDetail: next)
        }
        hoverDelay = pending
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: pending)
    }

    private func updateDetailTransform() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for tile in tiles {
            let expanded = tile.slot == detail && !reduceMotion
            tile.layer?.zPosition = expanded ? 1 : 0
            let expandedFrame = tile.frame.insetBy(dx: -tile.frame.width * 0.07, dy: -tile.frame.height * 0.07)
            let shiftX = max(0, bounds.minX + 4 - expandedFrame.minX) - max(0, expandedFrame.maxX - bounds.maxX + 4)
            let shiftY = max(0, tileTop - expandedFrame.minY)
                - max(0, expandedFrame.maxY - hint.frame.minY + 3)
            // Only the card layer moves; the underlying hit area stays over the original tile.
            tile.emphasize(expanded, shiftX: shiftX, shiftY: -shiftY)
        }
        CATransaction.commit()
    }

    fileprivate func arm(slot: Int) {
        guard let sample = tiles[safe: slot]?.shown else { return }
        hoverDelay?.cancel()
        pressed = (slot, sample)
        // Keep the tap's actual PTS even if a decode finishes before mouse-up.
        select(slot, seconds: sample.seconds)
    }

    fileprivate func release(slot: Int, inside: Bool) {
        let captured = pressed
        pressed = nil
        if inside, let captured, captured.tile == slot {
            onSelect?(captured.sample)
            return
        }
        if sizeChangePending { sizeChangePending = false; updateProjection(force: true) }
    }

    fileprivate func activate(slot: Int) -> Bool {
        guard let sample = tiles[safe: slot]?.shown else { return false }
        select(slot, seconds: sample.seconds)
        onSelect?(sample)
        return true
    }

    private func select(_ slot: Int, seconds: Double? = nil) {
        guard let cell = cells[safe: slot] else { return }
        selected = slot
        model?.select(seconds ?? cell.target)
        updateChrome()
    }

    override func rightMouseDown(with event: NSEvent) {
        guard workAllowed, pressed == nil else { return }
        togglePreviewMotion()
    }

    func handlePointing(_ command: PointingCommand) {
        guard workAllowed, pressed == nil else { return }
        switch command {
        case .pause: togglePreviewMotion()
        case .speedHoldDown: toggleDensity()
        case .seekForward, .seekBackward:
            let now = CACurrentMediaTime()
            if now - lastRoll > 1 { rollerSteps = RelativeStepAccumulator() }
            lastRoll = now
            let forward = command == .seekForward
            guard rollerSteps.accepts(delta: forward ? 1 : -1, reportsPerStep: 3) else { return }
            if forward { zoom(at: pointedSlot ?? selected) }
            else { backLevel() }
        case .frameNext, .framePrevious:
            let direction = command == .frameNext ? 1 : -1
            if model?.canGoBack == true || model?.isProgram == true { movePage(direction) }
            else { navigate(direction) }
        default: break
        }
    }

    override func scrollWheel(with event: NSEvent) {
        if let reports = NativeWheel.reportsPerStep(event.cgEvent), !event.modifierFlags.contains(.option) {
            if event.momentumPhase.isEmpty, ringSteps.accepts(delta: event.scrollingDeltaY, reportsPerStep: reports) {
                handlePointing(event.scrollingDeltaY < 0 ? .frameNext : .framePrevious)
            }
            return
        }
        let momentum = !event.momentumPhase.isEmpty
        let now = event.timestamp
        let began = event.phase == .began || (!momentum && event.phase.isEmpty && now - lastWheelTime >= GestureAxisLock.restGap)
        if began {
            videoSwipe = 0
            steppedVideo = false
            wheelMode = event.modifierFlags.contains(.option) ? .zoom : .pan
            wheelTravel = 0
            wheelZoomed = false
        }
        lastWheelTime = now
        let change = wheelAxis.filter(x: event.scrollingDeltaX, y: event.scrollingDeltaY,
                                     precise: event.hasPreciseScrollingDeltas, momentum: momentum,
                                     began: began, phased: !event.phase.isEmpty, at: now)
        // A horizontal two-finger gesture at the root belongs to the folder.
        // A zoomed range still owns both axes for timeline navigation.
        if let onStepVideo, wheelMode == .pan, event.hasPreciseScrollingDeltas,
           model?.canGoBack == false, model?.isProgram == false, change.x != 0 {
            if !momentum, !steppedVideo {
                videoSwipe += change.x
                if abs(videoSwipe) >= 75 {
                    steppedVideo = true
                    onStepVideo(videoSwipe < 0 ? 1 : -1)
                }
            }
            return
        }
        let delta = change.x == 0 ? change.y : change.x
        if wheelMode == .pan, event.hasPreciseScrollingDeltas, allowsSmoothScroll {
            dragScroll(by: delta)
            if event.momentumPhase == .ended || event.phase == .cancelled { snapScroll() }
            return
        }
        // A coast never starts a zoom.
        guard !momentum, pressed == nil else { return }
        let points = delta
        guard points != 0 else { return }
        wheelTravel += event.hasPreciseScrollingDeltas ? points : points < 0 ? -32 : 32
        let threshold = wheelMode == .zoom ? 22.0 : 32.0
        guard abs(wheelTravel) >= threshold else { return }
        let forward = wheelTravel < 0
        wheelTravel = 0
        if wheelMode == .zoom {
            guard !event.hasPreciseScrollingDeltas || !wheelZoomed else { return }
            wheelZoomed = true
            if forward { zoom(at: slot(at: point(event)) ?? selected) }
            else { backLevel() }
        } else { movePage(forward ? 1 : -1) }
    }

    var onRootPinch: (() -> Void)?

    func reveal(from rect: CGRect) {
        guard !reduceMotion, let layer, let parent = superview, bounds.width > 0, bounds.height > 0 else { return }
        let origin = parent.convert(rect, from: nil)
        let move = CABasicAnimation(keyPath: "position")
        move.fromValue = NSValue(point: CGPoint(x: origin.midX, y: origin.midY))
        move.toValue = NSValue(point: layer.position)
        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = min(1, max(origin.width / bounds.width, origin.height / bounds.height))
        scale.toValue = 1
        let group = CAAnimationGroup()
        group.animations = [move, scale]
        group.duration = 0.17
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(group, forKey: "fromCard")
    }

    override func smartMagnify(with event: NSEvent) { onRootPinch?() }

    override func magnify(with event: NSEvent) {
        if event.phase == .began { pinched = false; pinchTravel = 0 }
        pinchTravel += event.magnification
        guard !pinched, abs(pinchTravel) >= 0.07, pressed == nil else { return }
        pinched = true
        if pinchTravel > 0 { zoom(at: slot(at: point(event)) ?? selected) }
        else if model?.back() == true { transitionZoom() }
        else { onRootPinch?() }
    }

    override func keyDown(with event: NSEvent) {
        if !handleKey(event) { super.keyDown(with: event) }
    }

    @discardableResult
    func handleKey(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard modifiers.isEmpty || modifiers == .shift else { return false }
        switch event.keyCode {
        case 49 where modifiers.isEmpty:
            if !event.isARepeat { togglePreviewMotion() }
        case 18, 19, 20:
            if !event.isARepeat { setMotion(event.keyCode == 18 ? .posters : event.keyCode == 19 ? .hover : .all) }
        case 15: if !event.isARepeat { replayWave() }
        case 2: if !event.isARepeat { toggleDensity() }
        case 53: cancel()
        case 36, 76: confirmSelected()
        case 123: navigate(-1)
        case 124: navigate(1)
        case 125: navigate(max(1, columns))
        case 126: navigate(-max(1, columns))
        case 116: movePage(-1)
        case 121: movePage(1)
        default:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "+", "=": zoomSelected()
            case "-": backLevel()
            default: return false
            }
        }
        return true
    }

    private func navigate(_ amount: Int) {
        guard !cells.isEmpty else { return }
        let target = min(max(0, selected + amount), cells.count - 1)
        if target != selected { select(target) }
    }

    @objc func zoomSelected() { zoom(at: selected) }

    private func zoom(at slot: Int) {
        guard let cell = cells[safe: slot], cell.canZoom else { return }
        if slot != selected { select(slot) }
        guard model?.zoom(to: cell) == true else { return }
        transitionZoom()
    }

    @objc private func backLevel() {
        guard model?.back() == true else { return }
        transitionZoom()
    }

    private func transitionZoom() {
        if workAllowed, !reduceMotion, !pressureRestricted {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.16
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            for tile in tiles.prefix(cells.count) {
                tile.layer?.add(fade, forKey: "timeZoom")
            }
        }
        updateProjection(force: true)
    }

    @objc private func previousPage() { movePage(-1) }
    @objc private func nextPage() { movePage(1) }

    // Keep the controls fixed. Only this clipped band moves, with the same
    // coordinate system as the root at rest so hit testing follows the pictures.
    private let viewport = GridViewport()
    private var departures: [GridTileView] = []
    private var scrollTimer: Timer?
    private var snapDelay: Timer?
    private var originPage: LivingGridLayout?
    private var scrollDistance: CGFloat = 0
    private(set) var scrollOffset: CGFloat = 0
    var scrolling: Bool { scrollTimer != nil || snapDelay != nil || scrollOffset != 0 }
    var allowsSmoothScroll: Bool { workAllowed && !reduceMotion && !pressureRestricted }

    private func positionScroll(_ offset: CGFloat) {
        scrollOffset = offset
        viewport.setBoundsOrigin(NSPoint(x: 0, y: tileTop - offset))
        ruler.interpolate(from: originPage, fraction: scrollDistance == 0 ? 0 : offset / scrollDistance)
    }

    private func endScroll() {
        scrollTimer?.invalidate()
        scrollTimer = nil
        snapDelay?.invalidate()
        snapDelay = nil
        originPage = nil
        scrollDistance = 0
        if scrollOffset != 0 { positionScroll(0) }
        for tile in departures { tile.removeFromSuperview() }
        departures.removeAll()
    }

    private func settleScroll() {
        snapDelay?.invalidate()
        snapDelay = nil
        scrollTimer?.invalidate()
        let start = scrollOffset
        guard abs(start) > 0.5 else { finishScroll(); return }
        let began = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            MainActor.assumeIsolated {
                let remaining = 1 - (CACurrentMediaTime() - began) / 0.21
                if remaining <= 0 { self.finishScroll() }
                else { self.positionScroll(start * remaining * remaining * remaining) }
            }
        }
        scrollTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func finishScroll() {
        endScroll()
        if motion == .hover {
            hover = nil
            if acceptsPointerPreview, let window {
                updatePointer(convert(window.mouseLocationOutsideOfEventStream, from: nil))
            } else { updatePointer(simulatedPointer) }
        }
    }

    private func shift(to next: LivingGridLayout, direction: Int) {
        guard let old = model, let first = tiles.first else { return }
        let gap: CGFloat = dense ? 5 : 8
        let stride = old.isProgram ? viewport.frame.height + gap : first.frame.height + gap
        let distance = CGFloat(direction) * stride
        let limit = viewport.frame.height + gap
        let offset = min(limit, max(-limit, scrollOffset + distance))
        let returning = scrollDistance * distance < 0 ? departures.compactMap(\.shown) : []
        scrollTimer?.invalidate()
        scrollTimer = nil
        // Rebase a second wheel step on the current on-screen positions.
        // Keep at most one viewport of outgoing stills, never a decode queue.
        let visible = viewport.frame.offsetBy(dx: 0, dy: -offset)
        for tile in departures { tile.frame.origin.y -= distance }
        departures.removeAll { tile in
            if tile.frame.intersects(visible), !tile.frame.intersects(viewport.frame) { return false }
            tile.removeFromSuperview()
            return true
        }
        for tile in tiles.prefix(cells.count) {
            // Core Animation can store CATransition under its own key.
            tile.layer?.removeAllAnimations()
            let frame = tile.frame.offsetBy(dx: 0, dy: -distance)
            guard !frame.intersects(viewport.frame), frame.intersects(visible) else { continue }
            let copy = tile.still(at: frame)
            viewport.addSubview(copy)
            departures.append(copy)
        }
        originPage = old
        scrollDistance = distance
        scrollOffset = offset
        model = next
        updateProjection(force: true, scrolling: true, returning: returning)
        positionScroll(offset)
    }

    func movePage(_ rows: Int) {
        guard pressed == nil, var next = model,
              next.pan(rows: rows, columns: columns, capacity: capacity) else { return }
        guard allowsSmoothScroll, !cells.isEmpty else {
            endScroll()
            model = next
            updateProjection(force: true, scrolling: true)
            return
        }
        shift(to: next, direction: rows.signum())
        settleScroll()
    }

    // Precise devices supply points. Stage the adjacent row once, then move
    // only the clip until another boundary is crossed or the gesture settles.
    func dragScroll(by points: CGFloat) {
        guard allowsSmoothScroll, pressed == nil, !cells.isEmpty, points != 0 else { return }
        scrollTimer?.invalidate()
        scrollTimer = nil
        snapDelay?.invalidate()
        var target = scrollOffset + points
        if target * scrollDistance <= 0 {
            let direction = target < 0 ? 1 : -1
            guard target != 0, var next = model,
                  next.pan(rows: direction, columns: columns, capacity: capacity) else {
                finishScroll()
                return
            }
            shift(to: next, direction: direction)
            target += scrollDistance
        } else if abs(target) >= abs(scrollDistance), let previous = originPage {
            shift(to: previous, direction: scrollDistance > 0 ? -1 : 1)
            target += scrollDistance
        }
        positionScroll(min(max(0, scrollDistance), max(min(0, scrollDistance), target)))
        // Unphased wheels and interrupted gestures may never send an end.
        let timer = Timer(timeInterval: 0.12, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.snapScroll() }
        }
        snapDelay = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func snapScroll() {
        guard snapDelay != nil else { return }
        if abs(scrollOffset) > abs(scrollDistance) / 2, let previous = originPage {
            shift(to: previous, direction: scrollDistance > 0 ? -1 : 1)
        }
        settleScroll()
    }

    @objc func replayWave() {
        guard motion == .all else { return }
        pressureRestricted = false
        if waveTimer != nil { playbackOrigin = CACurrentMediaTime(); tick() }
        else { schedule(autoAnimate: true, explicitlyAnimate: true) }
    }

    @objc private func toggleDensity() {
        guard pressed == nil else { return }
        if dense { motion = regularMotion }
        else { regularMotion = motion; motion = .posters }
        dense.toggle()
        updateProjection(force: true, switchingDensity: true)
    }

    func confirmSelected() { _ = activate(slot: selected) }
    @objc private func showHighlights() { onHighlights?() }
    @objc private func cancel() { onCancel?() }
}

@MainActor private final class GridTileView: NSView {
    var slot = 0
    weak var owner: LivingGridView?
    private(set) var poster: GridPreviewSample?
    var requestedSide = 0
    var completedSide = 0
    var posterSide: Int {
        guard let image = poster?.image else { return 0 }
        return max(image.width, image.height)
    }
    private(set) var shown: GridPreviewSample?
    var sequence: [GridPreviewSample] = []
    private let card = CALayer()
    private let picture = CALayer()
    private let caption = CATextLayer()
    private var aspect = 1.0
    private var preciseTimes = false
    private var placeholder = ""

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        card.backgroundColor = NSColor(srgbRed: 0.13, green: 0.142, blue: 0.16, alpha: 1).cgColor
        card.cornerRadius = 7
        card.cornerCurve = .continuous
        card.masksToBounds = true
        card.borderWidth = 1
        picture.contentsGravity = .resize
        caption.fontSize = 11
        caption.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        caption.alignmentMode = .left
        caption.foregroundColor = Chrome.Palette.overMedia.text.cgColor
        caption.truncationMode = .end
        card.addSublayer(picture)
        card.addSublayer(caption)
        layer?.addSublayer(card)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { nil }

    func still(at frame: NSRect) -> GridTileView {
        let copy = GridTileView(frame: frame)
        copy.aspect = aspect
        copy.preciseTimes = preciseTimes
        copy.placeholder = placeholder
        copy.show(shown)
        copy.highlight(false)
        copy.setAccessibilityHidden(true)
        return copy
    }

    func prepare(for cell: LivingGridLayout.Cell, pixelAspect: Double) {
        aspect = pixelAspect
        preciseTimes = cell.range.upperBound - cell.range.lowerBound < 1
        placeholder = captionTime(cell.target)
        isHidden = false
        setAccessibilityHidden(false)
        completedSide = 0
        poster = nil
        shown = nil
        show(nil)
    }

    func reset() {
        isHidden = true
        setAccessibilityHidden(true)
        sequence.removeAll()
        completedSide = 0
        poster = nil
        shown = nil
        show(nil)
    }

    func setPoster(_ image: GridPreviewSample?) {
        poster = image
        completedSide = max(completedSide, posterSide)
        show(image)
        if let image {
            setAccessibilityLabel("Watch at \(captionTime(image.seconds))")
        } else { setAccessibilityLabel("Preview at \(placeholder), loading") }
        setAccessibilityEnabled(image != nil)
    }

    func show(_ image: GridPreviewSample?) {
        guard let image else {
            shown = nil
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            picture.contents = nil
            caption.string = placeholder
            caption.opacity = 0.58
            CATransaction.commit()
            return
        }
        guard shown?.pts != image.pts || shown.map({ $0.image !== image.image }) == true else { return }
        shown = image
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.contents = image.image
        caption.string = captionTime(image.seconds)
        caption.opacity = 1
        fitPicture()
        CATransaction.commit()
    }

    func highlight(_ active: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        card.borderColor = (active ? FilmstripPlayhead.accent : Chrome.Palette.overMedia.rim).cgColor
        card.borderWidth = active ? 1.5 : 1
        caption.foregroundColor = (active ? FilmstripPlayhead.accent : Chrome.Palette.overMedia.text).cgColor
        CATransaction.commit()
        setAccessibilitySelected(active)
    }

    func emphasize(_ active: Bool, shiftX: CGFloat, shiftY: CGFloat) {
        let transform = active ? CGAffineTransform(a: 1.14, b: 0, c: 0, d: 1.14, tx: shiftX, ty: shiftY) : .identity
        if card.affineTransform() != transform { card.setAffineTransform(transform) }
    }

    override func layout() {
        super.layout()
        let inset = bounds.insetBy(dx: 1, dy: 1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        card.bounds = CGRect(origin: .zero, size: inset.size)
        card.position = CGPoint(x: inset.midX, y: inset.midY)
        caption.contentsScale = window?.backingScaleFactor ?? 2
        caption.frame = CGRect(x: 8, y: 3, width: max(1, inset.width - 16), height: 14)
        fitPicture()
        CATransaction.commit()
    }

    private func fitPicture() {
        guard let image = shown?.image else { return }
        let width = CGFloat(image.width) * aspect
        let height = CGFloat(image.height)
        let availableHeight = max(1, card.bounds.height - 21)
        let scale = min(card.bounds.width / width, availableHeight / height)
        let fittedWidth = width * scale
        let fittedHeight = height * scale
        picture.frame = CGRect(x: floor((card.bounds.width - fittedWidth) / 2),
                               y: 20 + floor((availableHeight - fittedHeight) / 2),
                               width: fittedWidth, height: fittedHeight)
    }

    private func captionTime(_ seconds: Double) -> String {
        preciseTimes ? FrameNaming.timecode(seconds) : TimelinePositionText.clock(seconds)
    }

    override func rightMouseDown(with event: NSEvent) { owner?.rightMouseDown(with: event) }
    override func mouseDown(with event: NSEvent) { owner?.arm(slot: slot) }
    override func mouseUp(with event: NSEvent) {
        owner?.release(slot: slot, inside: bounds.contains(convert(event.locationInWindow, from: nil)))
    }
    override func accessibilityPerformPress() -> Bool { owner?.activate(slot: slot) ?? false }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
