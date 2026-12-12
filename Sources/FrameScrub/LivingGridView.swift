import AppKit
import FrameScrubCore
import HomeChrome
import QuartzCore

/// The contact sheet retains its views across visits. Only the current page can receive a picture.
@MainActor final class LivingGridView: NSView {
    enum WheelMode { case pan, zoom }

    private struct WaveRequest {
        let autoAnimate: Bool
        let hoverDetail: Int?
        let explicitlyAnimate: Bool
    }

    var onSelect: ((GridPreviewSample) -> Void)?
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
            + "entry=\(needsEntryWave) deferred=\(deferredRequest != nil) \(scheduler.status) "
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
        return bytes
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { !isHiddenOrHasHiddenAncestor }

    private let title = NSTextField(labelWithString: "Contact Sheet")
    private let rangeLabel = NSTextField(labelWithString: "")
    private let hint = NSTextField(labelWithString: "")
    private let backward = NSButton()
    private let forward = NSButton()
    private let zoomOut = NSButton()
    private let zoomIn = NSButton()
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
    private var pointerAtOpen: NSPoint?
    private var detail: Int?
    private var pressed: (tile: Int, sample: GridPreviewSample)?
    private var sizeChangePending = false
    private var columns = 0
    private var capacity = 0
    private var dense = false
    private var motion: GridPreviewScheduler.Motion = .group
    private var workAllowed = false
    private var needsEntryWave = false
    private var pressureRestricted = false
    private var scheduler = GridPreviewScheduler()
    private var generation = GridPreviewGeneration()
    private var waveRequest: WaveRequest?
    private var deferredRequest: WaveRequest?
    private var lastPreviewDiagnostic: String?
    private var hoverDelay: DispatchWorkItem?
    private var waveTimer: Timer?
    private var movingSlots: [Int] = []
    private var batchBeganMoving = false
    private var waveStarted = 0.0
    private var lastTick = 0.0
    private var laggedTicks = 0
    private var reduceMotion = false
    private var memoryPressure: DispatchSourceMemoryPressure?
    private var optionsObserver: NSObjectProtocol?
    private var tracking: NSTrackingArea?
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
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.textColor = Chrome.Palette.overMedia.text
        rangeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        rangeLabel.textColor = Chrome.Palette.overMedia.secondaryText
        rangeLabel.lineBreakMode = .byTruncatingTail
        hint.font = .systemFont(ofSize: 10, weight: .medium)
        hint.textColor = Chrome.Palette.overMedia.secondaryText
        hint.lineBreakMode = .byTruncatingTail
        for label in [title, rangeLabel, hint] { addSubview(label) }
        button(backward, "chevron.left", "Previous row or page", #selector(previousPage))
        button(forward, "chevron.right", "Next row or page", #selector(nextPage))
        button(zoomOut, "minus", "Zoom out", #selector(backLevel))
        button(zoomIn, "plus", "Zoom in", #selector(zoomSelected))
        button(replay, "arrow.clockwise", "Replay moving previews", #selector(replayWave))
        button(density, "square.grid.3x3", "Dense poster sheet", #selector(toggleDensity))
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
        workAllowed = allowWork
        needsEntryWave = true
        pointerAtOpen = NSEvent.mouseLocation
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
        updateProjection(force: true)
        needsLayout = true
    }

    func close() {
        stopWork()
        memoryPressure?.cancel()
        memoryPressure = nil
        if let optionsObserver { NSWorkspace.shared.notificationCenter.removeObserver(optionsObserver) }
        optionsObserver = nil
        source = nil
        model = nil
        pointerAtOpen = nil
        workAllowed = false
        needsEntryWave = false
        isHidden = true
        setAccessibilityHidden(true)
        cells.removeAll()
        for tile in tiles { tile.reset() }
        pressed = nil
        sizeChangePending = false
        wheelAxis.reset()
        wheelTravel = 0
        lastWheelTime = 0
    }

    func setWorkAllowed(_ allowed: Bool) {
        guard model != nil, allowed != workAllowed else { return }
        workAllowed = allowed
        if allowed {
            // A wave that was already shown never restarts after the window regains focus.
            schedule(autoAnimate: needsEntryWave)
        } else {
            pressed = nil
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
        if model != nil { schedule(autoAnimate: true) }
    }

    func togglePreviewMotion() {
        if waveTimer != nil { schedule(autoAnimate: false) }
        else { replayWave() }
    }

    override func layout() {
        super.layout()
        guard model != nil else { return }
        updateProjection(force: false)
        arrange()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let tracking = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow],
                                      owner: self, userInfo: nil)
        self.tracking = tracking
        addTrackingArea(tracking)
    }

    private func updateProjection(force: Bool) {
        guard let model, let source else { return }
        let columns = dense ? min(10, max(3, Int(bounds.width / 110))) : bounds.width >= 780 ? 4 : bounds.width >= 490 ? 3 : 2
        let rows = dense ? min(6, max(2, Int((bounds.height - 70) / 83))) : bounds.height >= 300 ? 3 : 2
        let capacity = columns * rows
        guard force || self.capacity != capacity || self.columns != columns else { return }
        if pressed != nil {
            sizeChangePending = true
            return
        }
        self.columns = columns
        self.capacity = capacity
        let updated = model.cells(capacity: capacity, index: source.index)
        let oldPosters = Dictionary(uniqueKeysWithValues: zip(cells.map(\.range), tiles.prefix(cells.count).map(\.poster)))
        stopWork()
        cells = updated
        selected = model.selected(in: updated) ?? 0
        while tiles.count < cells.count {
            let tile = GridTileView(frame: .zero)
            tile.slot = tiles.count
            tile.owner = self
            // Leave all toolbar views above tiles, including the magnified hover tile.
            addSubview(tile, positioned: .below, relativeTo: title)
            tiles.append(tile)
        }
        for (slot, tile) in tiles.enumerated() {
            guard cells.indices.contains(slot) else { tile.reset(); continue }
            let cell = cells[slot]
            let pixelAspect = source.rotationClockwise % 180 == 0 ? source.sampleAspect : 1 / source.sampleAspect
            tile.prepare(for: cell, pixelAspect: pixelAspect)
            tile.setPoster(oldPosters[cell.range] ?? nil)
            if tile.poster == nil {
                tile.setPoster(source.readyPoster(for: cell, maximumBytes: GridPreviewScheduler.posterBytes))
            }
        }
        updateChrome()
        arrange()
        schedule(autoAnimate: true)
    }

    private func arrange() {
        let width = bounds.width
        let height = bounds.height
        let margin: CGFloat = width < 440 ? 9 : 15
        let buttonWidth: CGFloat = width < 350 ? 20 : width < 440 ? 24 : 28
        let titleWidth: CGFloat = width < 410 ? 95 : 122
        title.frame = NSRect(x: margin, y: 9, width: titleWidth, height: 20)
        for (offset, button) in buttons.reversed().enumerated() {
            button.frame = NSRect(x: width - margin - CGFloat(offset + 1) * buttonWidth, y: 6, width: buttonWidth, height: 24)
        }
        let timeAvail = (backward.frame.minX - title.frame.maxX - 10)
        let wrapTime = timeAvail < 100
        rangeLabel.frame = wrapTime
            ? NSRect(x: margin, y: 33, width: max(0, width - margin * 2), height: 14)
            : NSRect(x: title.frame.maxX + 5, y: 12, width: timeAvail, height: 15)
        hint.frame = NSRect(x: margin, y: max(0, height - 19), width: max(0, width - margin * 2), height: 14)
        let top: CGFloat = wrapTime ? 53 : 39
        let gap: CGFloat = dense ? 5 : 8
        let displayColumns = max(1, min(columns, cells.count))
        let displayRows = max(1, (cells.count + displayColumns - 1) / displayColumns)
        let tileWidth = max(1, floor((width - margin * 2 - gap * CGFloat(displayColumns - 1)) / CGFloat(displayColumns)))
        let tileHeight = max(1, floor((height - top - 25 - gap * CGFloat(displayRows - 1)) / CGFloat(displayRows)))
        for (slot, tile) in tiles.prefix(cells.count).enumerated() {
            tile.frame = NSRect(x: margin + CGFloat(slot % displayColumns) * (tileWidth + gap),
                                y: top + CGFloat(slot / displayColumns) * (tileHeight + gap),
                                width: tileWidth, height: tileHeight)
        }
        updateDetailTransform()
    }

    private func updateChrome() {
        guard let model else { return }
        if let page = model.pageInfo(capacity: capacity) {
            rangeLabel.stringValue = "Page \(page.page) of \(page.count)"
            backward.isEnabled = page.page > 1
            forward.isEnabled = page.page < page.count
            hint.stringValue = "Scroll to change pages · Return to watch · Esc to close"
        } else {
            let showTenths = model.range.upperBound - model.range.lowerBound < 2
            let start = TimelinePositionText.clock(model.range.lowerBound, tenths: showTenths)
            let end = TimelinePositionText.clock(model.range.upperBound, tenths: showTenths)
            let position = TimelinePositionText.clock(model.focus, tenths: showTenths)
            rangeLabel.stringValue = "\(position)  ·  \(start) – \(end)"
            backward.isEnabled = model.range.lowerBound > 0
            forward.isEnabled = model.range.upperBound < model.duration
            hint.stringValue = model.canGoBack
                ? "Scroll to move · Option-scroll to zoom · Return to watch · Esc to close"
                : "Option-scroll or pinch to zoom · Return to watch · Esc to close"
        }
        zoomOut.isEnabled = model.canGoBack
        zoomIn.isEnabled = cells[safe: selected]?.canZoom == true
        density.contentTintColor = dense ? FilmstripPlayhead.accent : Chrome.Palette.overMedia.text
        density.setAccessibilityLabel(dense ? "Roomier contact sheet" : "Dense poster sheet")
        replay.isEnabled = !dense && motion != .posters && !cells.isEmpty
        for (offset, tile) in tiles.prefix(cells.count).enumerated() { tile.highlight(offset == selected) }
    }

    private func schedule(autoAnimate: Bool, hoverDetail: Int? = nil, explicitlyAnimate: Bool = false) {
        guard workAllowed, let source, !cells.isEmpty else { return }
        generation.cancel()
        scheduler.cancel()
        deferredRequest = nil
        batchBeganMoving = false
        waveRequest = WaveRequest(autoAnimate: autoAnimate, hoverDetail: hoverDetail,
                                  explicitlyAnimate: explicitlyAnimate)
        clearWave()
        let canAnimate = !dense && !pressureRestricted && (!reduceMotion || explicitlyAnimate) && motion != .posters
        detail = canAnimate ? hoverDetail : nil
        updateDetailTransform()
        let order = cells.indices.sorted {
            let lhs = abs($0 - selected)
            let rhs = abs($1 - selected)
            return lhs == rhs ? $0 < $1 : lhs < rhs
        }
        let animated: Set<Int>
        if let detail { animated = [detail] }
        else if canAnimate, autoAnimate {
            switch motion {
            case .posters: animated = []
            case .focus: animated = Set(order.prefix(1))
            case .group: animated = Set(order.prefix(GridPreviewScheduler.maximumMotion))
            case .all: animated = Set(order)
            }
        } else { animated = [] }
        let work = order.sorted { animated.contains($0) && !animated.contains($1) }.compactMap { offset in
            let moving = animated.contains(offset)
            let hasPoster = tiles[offset].poster != nil
            guard moving || !hasPoster else { return nil as GridPreviewScheduler.Job? }
            return GridPreviewScheduler.Job(slot: offset, cell: cells[offset], animated: moving, detail: offset == detail, hasPoster: hasPoster)
        }
        guard !work.isEmpty else { return }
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
            if tile.poster == nil { tile.setPoster(first); pictureUpdates += 1 }
            // Start the focus immediately. Neighbors join the same clock, without
            // extending a finite wave or restarting it on a slow volume.
            guard images.count > 1, !isDetail || detail == slot else { return }
            if batchBeganMoving {
                guard waveTimer != nil, laggedTicks <= 1, !movingSlots.contains(slot) else { return }
                tile.sequence = images
                movingSlots.append(slot)
                simultaneousMovingTiles = movingSlots.count
            } else {
                tile.sequence = images
                batchBeganMoving = true
                startWave()
            }
        case .finished(let wasDeferred, let failed, let diagnostic):
            deferredRequest = wasDeferred ? waveRequest : nil
            if !wasDeferred, waveRequest?.autoAnimate == true { needsEntryWave = false }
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

    private func startWave() {
        guard workAllowed, waveTimer == nil else { return }
        movingSlots = tiles.prefix(cells.count).filter { $0.sequence.count > 1 }.map(\.slot)
        guard !movingSlots.isEmpty else { return }
        needsEntryWave = false
        simultaneousMovingTiles = movingSlots.count
        waveStarted = CACurrentMediaTime()
        lastTick = waveStarted
        laggedTicks = 0
        let timer = Timer(timeInterval: 1 / 24, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = 0.008
        waveTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        tick()
    }

    private func tick() {
        let now = CACurrentMediaTime()
        let elapsed = now - waveStarted
        guard workAllowed, elapsed < 2 * GridPreviewScheduler.loopSeconds else {
            clearWave()
            return
        }
        if now - lastTick > 0.2 { laggedTicks += 1 }
        lastTick = now
        if laggedTicks > 1, simultaneousMovingTiles > 1 {
            let survivor = detail ?? selected
            for tile in tiles where tile.slot != survivor && !tile.sequence.isEmpty {
                tile.sequence.removeAll()
                if pressed?.tile != tile.slot { tile.show(tile.poster) }
            }
            movingSlots = movingSlots.filter { $0 == survivor }
            simultaneousMovingTiles = movingSlots.count
            if simultaneousMovingTiles == 0 { clearWave(); return }
        }
        let seconds = elapsed.truncatingRemainder(dividingBy: GridPreviewScheduler.loopSeconds)
        for slot in movingSlots where pressed?.tile != slot {
            let tile = tiles[slot]
            guard let first = tile.sequence.first else { continue }
            let frame = tile.sequence.last { $0.seconds <= first.seconds + seconds } ?? first
            if tile.shown?.pts != frame.pts { pictureUpdates += 1; motionTransitions += 1 }
            tile.show(frame)
        }
    }

    private func shedMotion() {
        pressureRestricted = true
        schedule(autoAnimate: false)
    }

    private func accessibilityOptionsChanged() {
        let updated = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard reduceMotion != updated else { return }
        reduceMotion = updated
        schedule(autoAnimate: false)
    }

    private func point(_ event: NSEvent) -> NSPoint { convert(event.locationInWindow, from: nil) }
    private func slot(at point: NSPoint) -> Int? { tiles.prefix(cells.count).first { $0.frame.contains(point) }?.slot }

    override func mouseMoved(with event: NSEvent) {
        guard acceptsPointerPreview, workAllowed, pressed == nil else { return }
        if let pointerAtOpen {
            let pointer = NSEvent.mouseLocation
            guard hypot(pointer.x - pointerAtOpen.x, pointer.y - pointerAtOpen.y) >= 3 else { return }
            self.pointerAtOpen = nil
        }
        let next = slot(at: point(event))
        guard next != hover else { return }
        hover = next
        hoverDelay?.cancel()
        if detail != nil { schedule(autoAnimate: needsEntryWave) }
        guard let next, !reduceMotion, !dense, motion != .posters else { return }
        let pending = DispatchWorkItem { [weak self] in
            guard let self, self.hover == next, self.pressed == nil else { return }
            self.schedule(autoAnimate: false, hoverDetail: next)
        }
        hoverDelay = pending
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: pending)
    }

    override func mouseExited(with event: NSEvent) {
        hover = nil
        hoverDelay?.cancel()
        if detail != nil { schedule(autoAnimate: needsEntryWave) }
    }

    private func updateDetailTransform() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for tile in tiles {
            let expanded = tile.slot == detail && !reduceMotion
            tile.layer?.zPosition = expanded ? 1 : 0
            let expandedFrame = tile.frame.insetBy(dx: -tile.frame.width * 0.07, dy: -tile.frame.height * 0.07)
            let shiftX = max(0, bounds.minX + 4 - expandedFrame.minX) - max(0, expandedFrame.maxX - bounds.maxX + 4)
            let shiftY = max(0, rangeLabel.frame.maxY + 4 - expandedFrame.minY)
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

    override func scrollWheel(with event: NSEvent) {
        let momentum = !event.momentumPhase.isEmpty
        let now = event.timestamp
        let began = event.phase == .began || (!momentum && event.phase.isEmpty && now - lastWheelTime >= GestureAxisLock.restGap)
        if began {
            wheelMode = event.modifierFlags.contains(.option) ? .zoom : .pan
            wheelTravel = 0
            wheelZoomed = false
        }
        lastWheelTime = now
        let change = wheelAxis.filter(x: event.scrollingDeltaX, y: event.scrollingDeltaY,
                                     precise: event.hasPreciseScrollingDeltas, momentum: momentum,
                                     began: began, phased: !event.phase.isEmpty, at: now)
        // A gesture has one owner and a coast never starts another page or zoom.
        guard !momentum, pressed == nil else { return }
        let points = change.x == 0 ? change.y : change.x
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

    override func magnify(with event: NSEvent) {
        if event.phase == .began { pinched = false; pinchTravel = 0 }
        pinchTravel += event.magnification
        guard !pinched, abs(pinchTravel) >= 0.07, pressed == nil else { return }
        pinched = true
        if pinchTravel > 0 { zoom(at: slot(at: point(event)) ?? selected) }
        else { backLevel() }
    }

    override func keyDown(with event: NSEvent) {
        if !handleKey(event) { super.keyDown(with: event) }
    }

    @discardableResult
    func handleKey(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard modifiers.isEmpty || modifiers == .shift else { return false }
        switch event.keyCode {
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
            case "r": replayWave()
            case "d": toggleDensity()
            default: return false
            }
        }
        return true
    }

    private func navigate(_ amount: Int) {
        guard !cells.isEmpty else { return }
        let target = min(max(0, selected + amount), cells.count - 1)
        if target != selected {
            select(target)
            if !reduceMotion, !dense { schedule(autoAnimate: false, hoverDetail: target) }
        }
    }

    @objc func zoomSelected() { zoom(at: selected) }

    private func zoom(at slot: Int) {
        guard let cell = cells[safe: slot], cell.canZoom else { return }
        if slot != selected { select(slot) }
        guard model?.zoom(to: cell) == true else { return }
        updateProjection(force: true)
    }

    @objc private func backLevel() {
        guard model?.back() == true else { return }
        updateProjection(force: true)
    }

    @objc private func previousPage() { movePage(-1) }
    @objc private func nextPage() { movePage(1) }

    func movePage(_ rows: Int) {
        guard model?.pan(rows: rows, columns: columns, capacity: capacity) == true else { return }
        updateProjection(force: true)
    }

    @objc func replayWave() {
        pressureRestricted = false
        schedule(autoAnimate: true, explicitlyAnimate: true)
    }

    @objc private func toggleDensity() {
        dense.toggle()
        updateProjection(force: true)
    }

    func confirmSelected() { _ = activate(slot: selected) }
    @objc private func showHighlights() { onHighlights?() }
    @objc private func cancel() { onCancel?() }
}

@MainActor private final class GridTileView: NSView {
    var slot = 0
    weak var owner: LivingGridView?
    private(set) var poster: GridPreviewSample?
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

    func prepare(for cell: LivingGridLayout.Cell, pixelAspect: Double) {
        aspect = pixelAspect
        preciseTimes = cell.range.upperBound - cell.range.lowerBound < 1
        placeholder = captionTime(cell.target)
        isHidden = false
        setAccessibilityHidden(false)
        poster = nil
        shown = nil
        show(nil)
    }

    func reset() {
        isHidden = true
        setAccessibilityHidden(true)
        sequence.removeAll()
        poster = nil
        shown = nil
        show(nil)
    }

    func setPoster(_ image: GridPreviewSample?) {
        poster = image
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

    override func mouseDown(with event: NSEvent) { owner?.arm(slot: slot) }
    override func mouseUp(with event: NSEvent) {
        owner?.release(slot: slot, inside: bounds.contains(convert(event.locationInWindow, from: nil)))
    }
    override func accessibilityPerformPress() -> Bool { owner?.activate(slot: slot) ?? false }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
