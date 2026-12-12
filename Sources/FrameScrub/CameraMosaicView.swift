import AppKit
import FrameScrubCore
import HomeChrome
import QuartzCore

/// Both rows use one time axis. Each column advances as a pair, even when the frame rates differ.
@MainActor final class CameraMosaicView: NSView {
    var onSelect: ((Int, GridPreviewSample) -> Void)?
    var onAlternateVersion: ((String) -> Void)?
    var onCancel: (() -> Void)?

    private(set) var selectedCamera = 0
    private(set) var selectedColumn = 0
    private(set) var comparing = false
    private(set) var pictureUpdates = 0
    private(set) var motionTransitions = 0
    var selectedTime: Double { projection?.times[selectedColumn] ?? 0 }
    var selectedSample: GridPreviewSample? { tile(selectedCamera, selectedColumn)?.shown }
    var visibleTileCount: Int { tiles.count { !$0.isHidden } }
    var readyTileCount: Int { tiles.count { !$0.isHidden && $0.shown != nil } }
    var benchState: String {
        "mosaic ready=\(readyTileCount)/\(visibleTileCount) camera=\(selectedCamera) column=\(selectedColumn) "
            + "target=\(selectedTime) changes=\(motionTransitions) comparison=\(comparing) issue=\(issue ?? "none")"
    }

    private let title = NSTextField(labelWithString: "Camera Mosaic")
    private let interval = NSTextField(labelWithString: "")
    private let status = NSTextField(labelWithString: "")
    private let previous = NSButton()
    private let next = NSButton()
    private let wider = NSButton()
    private let closer = NSButton()
    private let compare = NSButton()
    private let replay = NSButton()
    private let exit = NSButton()
    private lazy var buttons = [previous, next, wider, closer, compare, replay, exit]
    private let slider = NSSlider()
    private let clock = NSTextField(labelWithString: "")
    private let duration = NSTextField(labelWithString: "")
    private let rows = [MosaicRowLabel(frame: .zero), MosaicRowLabel(frame: .zero)]
    private var tiles: [MosaicTile] = []
    private var source: CameraMosaicSource?
    private var projection: CameraMosaicLayout?
    private var spacing: Double = 30
    private let scheduler = CameraMosaicScheduler()
    private var allowed = false
    private var deferredMotion: Bool?
    private var issue: String?
    private var version: String?
    private var pressure: DispatchSourceMemoryPressure?
    private var observer: NSObjectProtocol?
    private var wave: Timer?
    private var waveStep = 0
    private var lastSubmission = -Double.infinity
    private var navigationDwell: DispatchWorkItem?
    private var hold: DispatchWorkItem?
    private var pressed: (tile: MosaicTile, sample: GridPreviewSample?, wasComparing: Bool)?
    private var holding = false
    private var axis = GestureAxisLock()
    private var wheelTravel: CGFloat = 0
    private var lastScroll = 0.0
    private var magnification: CGFloat = 0
    private var pinched = false

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { !isHidden }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor(srgbRed: 0.055, green: 0.061, blue: 0.073, alpha: 1).cgColor
        layer?.masksToBounds = true
        Chrome.Palette.overMedia.apply(to: self)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Camera Mosaic")
        setAccessibilityHidden(true)
        isHidden = true
        for label in [title, interval, status, clock, duration] {
            label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            label.textColor = Chrome.Palette.overMedia.secondaryText
            label.lineBreakMode = .byTruncatingTail
            addSubview(label)
        }
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.textColor = Chrome.Palette.overMedia.text
        clock.textColor = FilmstripPlayhead.accent
        duration.alignment = .right
        status.alignment = .center
        slider.target = self
        slider.action = #selector(scrub)
        slider.controlSize = .small
        slider.isContinuous = true
        slider.setAccessibilityLabel("Time for both cameras")
        addSubview(slider)
        for row in rows { addSubview(row) }
        configure(previous, "chevron.left", "Earlier (←)", #selector(back))
        configure(next, "chevron.right", "Later (→)", #selector(forward))
        configure(wider, "minus", "Increase time between columns (−)", #selector(zoomOut))
        configure(closer, "plus", "Decrease time between columns (+)", #selector(zoomIn))
        configure(compare, "rectangle.split.1x2", "Enlarge selected column (Space)", #selector(toggleCompare))
        configure(replay, "arrow.clockwise", "Replay selected column (R)", #selector(replayWave))
        configure(exit, "xmark", "Close Camera Mosaic (Esc)", #selector(cancel))
    }

    required init?(coder: NSCoder) { nil }

    private func configure(_ button: NSButton, _ icon: String, _ label: String, _ action: Selector) {
        button.image = NSImage(systemSymbolName: icon, accessibilityDescription: label)
        button.contentTintColor = Chrome.Palette.overMedia.text
        button.isBordered = false
        button.refusesFirstResponder = true
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.target = self
        button.action = action
        addSubview(button)
    }

    func open(source: CameraMosaicSource, at seconds: Double, allowWork: Bool = true) {
        close()
        guard source.duration.isFinite, source.duration > 0, source.group.cameras.indices.contains(source.current) else { return }
        self.source = source
        version = source.expectedVersion
        selectedCamera = source.current
        allowed = allowWork
        pictureUpdates = 0
        motionTransitions = 0
        spacing = min(30, max(0.25, floor(source.duration / 6)))
        for (i, camera) in source.group.cameras.enumerated() {
            rows[i].configure(camera: camera, current: i == source.current)
        }
        slider.maxValue = source.duration
        duration.stringValue = FrameNaming.timecode(source.duration)
        isHidden = false
        setAccessibilityHidden(false)
        let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        pressure.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.shedMotion() }
        }
        pressure.resume()
        self.pressure = pressure
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { self?.schedule(motion: false) }
            }
        }
        project(at: seconds)
        needsLayout = true
    }

    func close() {
        allowed = false
        stopWork()
        pressure?.cancel()
        pressure = nil
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observer = nil
        for tile in tiles { tile.reset() }
        projection = nil
        source = nil
        version = nil
        lastSubmission = -.infinity
        comparing = false
        isHidden = true
        setAccessibilityHidden(true)
        axis.reset()
        lastScroll = 0
        wheelTravel = 0
    }

    func setWorkAllowed(_ allowed: Bool) {
        guard let source else { return }
        if allowed == self.allowed {
            if allowed, let deferredMotion, !source.primary.foregroundIsBusy { schedule(motion: deferredMotion) }
            return
        }
        self.allowed = allowed
        updateSelection()
        if allowed { schedule(motion: false) }
        else { stopWork() }
    }

    private func shedMotion() {
        guard wave != nil else { return }
        stopWave()
    }

    private func stopWork(keepDeadline: Bool = false) {
        if !keepDeadline {
            navigationDwell?.cancel()
            navigationDwell = nil
        }
        scheduler.cancel()
        deferredMotion = nil
        stopWave()
        hold?.cancel()
        hold = nil
        if holding { setComparing(pressed?.wasComparing ?? false) }
        pressed = nil
        holding = false
    }

    // Three time columns fit typical player windows. Only add neighbors in extra-wide windows.
    private var columns: Int {
        bounds.width >= 1450 ? 5 : 3
    }

    override func layout() {
        super.layout()
        guard let projection else { return }
        if columns != projection.times.count, pressed == nil { project(at: selectedTime) }
        arrange()
    }

    private func arrange() {
        guard let projection else { return }
        let w = bounds.width, h = bounds.height
        let pad: CGFloat = w < 480 ? 8 : 15
        let width = max(1, w - 2 * pad)
        let buttonWidth: CGFloat = w < 370 ? 22 : 28
        for (i, button) in buttons.reversed().enumerated() {
            button.frame = NSRect(x: w - pad - CGFloat(i + 1) * buttonWidth, y: 6, width: buttonWidth, height: 24)
        }
        let space = max(0, previous.frame.minX - pad - 4)
        title.isHidden = space < 110
        title.frame = NSRect(x: pad, y: 8, width: min(120, space), height: 21)
        let start = title.isHidden ? pad : title.frame.maxX + 6
        interval.frame = NSRect(x: start, y: 11, width: max(0, previous.frame.minX - start), height: 16)
        let top: CGFloat = 35
        let showHint = h >= 310
        let bottom: CGFloat = showHint ? 54 : 31
        let rowHeight = max(1, floor((h - top - bottom) / 2))
        let labelHeight: CGFloat = rowHeight > 80 ? 25 : 17
        let gap: CGFloat = w < 480 ? 5 : 9
        let n = CGFloat(projection.times.count)
        let columnWidth = floor(max(1, (width - (n - 1) * gap) / n))
        for (row, label) in rows.enumerated() {
            let y = top + CGFloat(row) * rowHeight
            label.frame = NSRect(x: pad, y: y, width: width, height: labelHeight)
            for column in projection.times.indices {
                guard let tile = tile(row, column) else { continue }
                tile.isHidden = comparing && column != selectedColumn
                tile.setAccessibilityHidden(tile.isHidden)
                let x = comparing ? pad : pad + CGFloat(column) * (columnWidth + gap)
                tile.frame = NSRect(x: x, y: y + labelHeight, width: comparing ? width : columnWidth,
                                    height: max(1, rowHeight - labelHeight - 4))
            }
        }
        let y = h - bottom + 7
        let readout: CGFloat = 88
        clock.frame = NSRect(x: pad, y: y, width: readout, height: 17)
        duration.frame = NSRect(x: w - pad - readout, y: y, width: readout, height: 17)
        slider.frame = NSRect(x: clock.frame.maxX, y: y, width: max(1, duration.frame.minX - clock.frame.maxX), height: 18)
        if issue == nil {
            let hint = w < 560 ? "Arrows to browse  ·  Space to compare  ·  Return to open"
                : "← →  Time     ↑ ↓  Camera     Hold to compare     Return to open     Esc to go back"
            if status.stringValue != hint { status.stringValue = hint }
        }
        status.isHidden = !showHint && issue == nil
        status.frame = NSRect(x: pad, y: showHint ? h - 23 : top, width: width, height: 16)
        rows[0].isHidden = !showHint && issue != nil
    }

    private func tile(_ camera: Int, _ column: Int) -> MosaicTile? {
        guard let projection, projection.times.indices.contains(column) else { return nil }
        return tiles[camera * projection.times.count + column]
    }

    private func project(at seconds: Double) {
        guard let source else { return }
        stopWork(keepDeadline: true)
        let oldTiles = tiles.filter(\.resolved).map { ($0.camera, $0.target, $0.poster, $0.aspect) }
        let model = CameraMosaicLayout(center: seconds, duration: source.duration, columns: columns, spacing: spacing)
        projection = model
        selectedColumn = model.focus
        let count = model.times.count * rows.count
        while tiles.count < count {
            let tile = MosaicTile(frame: .zero)
            tile.owner = self
            tiles.append(tile)
            addSubview(tile)
        }
        for (slot, tile) in tiles.enumerated() {
            tile.reset()
            guard slot < count else { continue }
            let camera = slot / model.times.count, column = slot % model.times.count
            let time = model.times[column]
            tile.prepare(camera: camera, column: column, name: source.group.cameras[camera].name, time: time)
            if let old = oldTiles.first(where: { $0.0 == camera && $0.1 == time }) {
                tile.setPoster(old.2, aspect: old.3)
            }
        }
        updateSelection()
        arrange()
        // Use the existing network dwell and never issue new camera opens faster than
        // the paired preview cadence. Rapid navigation replaces only the coordinates.
        guard allowed, navigationDwell == nil else { return }
        let delay = max(source.primary.policy.previewSettle, 1.0 / 6) - (CACurrentMediaTime() - lastSubmission)
        if delay > 0 {
            let item = DispatchWorkItem { [weak self] in
                self?.navigationDwell = nil
                self?.schedule(motion: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
            }
            navigationDwell = item
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        } else {
            schedule(motion: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        }
    }

    private func schedule(motion: Bool, retry: Bool = true) {
        guard allowed, let source, let projection else { return }
        navigationDwell?.cancel()
        navigationDwell = nil
        stopWave()
        setIssue(nil)
        deferredMotion = nil
        if source.primary.foregroundIsBusy {
            scheduler.cancel()
            deferredMotion = motion
            setIssue("Waiting for playback…")
            return
        }
        lastSubmission = CACurrentMediaTime()
        let ready = Set(projection.times.indices.filter {
            tile(0, $0)?.resolved == true && tile(1, $0)?.resolved == true
        })
        scheduler.submit(source: source, times: projection.times, focus: selectedColumn,
                         animate: motion, expectedVersion: version, readyColumns: ready) { [weak self] update in
            guard let self, self.allowed else { return }
            switch update {
            case let .alternateVersion(version):
                if let previous = self.version, previous != version {
                    self.stopWork()
                    for tile in self.tiles where tile.camera != source.current { tile.setPoster(nil, aspect: 1) }
                    self.setIssue("The other camera changed. Close Camera Mosaic and open it again.")
                    return
                }
                self.version = version
                self.onAlternateVersion?(version)
            case let .column(column, frames):
                guard let first = frames.first else { return }
                if frames.count == 1 || self.tile(source.current, column)?.poster == nil {
                    for row in self.rows.indices {
                        self.tile(row, column)?.setPoster(first.samples[row], aspect: first.pixelAspects[row])
                    }
                    if column == self.selectedColumn { self.updateReadout() }
                    self.pictureUpdates += 1
                }
                if column == self.selectedColumn, frames.count > 1, self.pressed == nil {
                    self.startWave(frames, column: column)
                }
            case .deferred:
                self.deferredMotion = motion
                self.setIssue("Waiting for playback…")
                if !source.primary.foregroundIsBusy {
                    if retry { self.schedule(motion: motion, retry: false) }
                    else { self.setIssue("Previews paused. Replay to retry.") }
                }
            case let .finished(message):
                if message != nil {
                    for tile in self.tiles where !tile.resolved { tile.markUnavailable() }
                    self.setIssue(message)
                }
            }
        }
    }

    func setIssue(_ message: String?) {
        issue = message
        if let message { status.stringValue = message }
        status.textColor = message == nil ? Chrome.Palette.overMedia.secondaryText : .systemOrange
        status.toolTip = message
        needsLayout = true
    }

    private func stopWave() {
        wave?.invalidate()
        wave = nil
        for tile in tiles { tile.restorePoster() }
        updateReadout()
    }

    /// The slider anchors the column. Its readout follows the frame that Return would open.
    private func updateReadout() {
        let value = FrameNaming.timecode(selectedSample?.seconds ?? selectedTime)
        if value != clock.stringValue { clock.stringValue = value }
    }

    /// The scheduler returns pairs at one common instant. Never run a separate animation clock per camera.
    private func startWave(_ frames: [CameraMosaicFrame], column: Int) {
        stopWave()
        let start = CACurrentMediaTime()
        waveStep = 0
        let timer = Timer(timeInterval: 1.0 / 6, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            MainActor.assumeIsolated {
                guard self.allowed, self.pressed == nil else { self.stopWave(); return }
                let index = Int((CACurrentMediaTime() - start) * 6)
                guard index < 2 * frames.count else { self.stopWave(); return }
                guard index != self.waveStep else { return }
                self.waveStep = index
                let frame = frames[index % frames.count]
                for row in self.rows.indices {
                    self.tile(row, column)?.show(frame.samples[row])
                }
                self.updateReadout()
                self.motionTransitions += 1
                self.pictureUpdates += 1
            }
        }
        wave = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func updateSelection() {
        guard let projection, let source else { return }
        for (i, row) in rows.enumerated() { row.select(i == selectedCamera) }
        for tile in tiles {
            let focus = tile.column == selectedColumn
            tile.highlight(column: focus, selected: focus && tile.camera == selectedCamera)
        }
        let step = String(format: "%.3g", projection.spacing)
        interval.stringValue = "\(step) s apart"
        updateReadout()
        slider.doubleValue = selectedTime
        slider.setAccessibilityValueDescription(FrameNaming.timecode(selectedTime))
        slider.isEnabled = allowed
        compare.isEnabled = allowed
        replay.isEnabled = allowed
        previous.isEnabled = allowed && selectedTime > 0
        next.isEnabled = allowed && selectedTime < source.duration.nextDown
        closer.isEnabled = allowed && projection.spacing > 0.25
        wider.isEnabled = allowed && projection.spacing < source.duration / Double(projection.times.count - 1) - 0.001
        compare.contentTintColor = comparing ? FilmstripPlayhead.accent : Chrome.Palette.overMedia.text
        compare.setAccessibilityValue(comparing)
    }

    func setComparing(_ active: Bool) {
        guard projection != nil, comparing != active else { return }
        comparing = active
        updateSelection()
        arrange()
    }

    func select(camera: Int) {
        guard allowed, source != nil, rows.indices.contains(camera) else { return }
        selectedCamera = camera
        updateSelection()
    }

    func move(by columns: Int) {
        guard allowed, pressed == nil, let projection, let source else { return }
        let next = min(source.duration.nextDown, max(0, selectedTime + Double(columns) * projection.spacing))
        guard next != selectedTime else { return }
        project(at: next)
    }

    @objc private func scrub() { project(at: slider.doubleValue) }
    @objc private func back() { move(by: -1) }
    @objc private func forward() { move(by: 1) }
    @objc private func toggleCompare() { setComparing(!comparing) }
    @objc private func cancel() { onCancel?() }
    @objc func replayWave() { schedule(motion: true) }

    @objc private func zoomIn() {
        guard let projection, closer.isEnabled else { return }
        spacing = max(0.25, projection.spacing / 2)
        project(at: selectedTime)
    }

    @objc private func zoomOut() {
        guard let projection, wider.isEnabled else { return }
        spacing = projection.spacing * 2
        project(at: selectedTime)
    }

    func confirmSelected() {
        guard allowed, let sample = selectedSample else { NSSound.beep(); return }
        onSelect?(selectedCamera, sample)
    }

    fileprivate func arm(_ tile: MosaicTile) {
        guard allowed, pressed == nil else { return }
        // Capture at mouse-down. A moving pair cannot advance while the user is choosing.
        wave?.invalidate()
        wave = nil
        pressed = (tile, tile.shown, comparing)
        selectedCamera = tile.camera
        selectedColumn = tile.column
        updateSelection()
        let pending = DispatchWorkItem { [weak self] in
            guard let self, self.pressed != nil else { return }
            self.holding = true
            self.setComparing(true)
        }
        hold = pending
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.32, execute: pending)
    }

    fileprivate func release(_ tile: MosaicTile, inside: Bool) {
        hold?.cancel()
        hold = nil
        guard let pressed, pressed.tile === tile else { return }
        self.pressed = nil
        if holding {
            holding = false
            setComparing(pressed.wasComparing)
        } else if inside, let sample = pressed.sample {
            onSelect?(tile.camera, sample)
        }
        needsLayout = true
    }

    fileprivate func activate(_ tile: MosaicTile) -> Bool {
        guard allowed, !tile.isHidden, let sample = tile.shown else { return false }
        selectedColumn = tile.column
        select(camera: tile.camera)
        onSelect?(tile.camera, sample)
        return true
    }

    override func keyDown(with event: NSEvent) {
        if !handleKey(event) { super.keyDown(with: event) }
    }

    @discardableResult func handleKey(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard modifiers.isEmpty || modifiers == .shift else { return false }
        if event.keyCode == 53 { cancel(); return true }
        guard allowed, pressed == nil else { return true }
        switch event.keyCode {
        case 36, 76: if !event.isARepeat { confirmSelected() }
        case 49: if !event.isARepeat { toggleCompare() }
        case 123: back()
        case 124: forward()
        case 125: select(camera: 1)
        case 126: select(camera: 0)
        case 116: move(by: -columns)
        case 121: move(by: columns)
        default:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "+", "=": zoomIn()
            case "-": zoomOut()
            case "r": if !event.isARepeat { replayWave() }
            default: return false
            }
        }
        return true
    }

    override func magnify(with event: NSEvent) {
        if event.phase == .began { magnification = 0; pinched = false }
        magnification += event.magnification
        guard !pinched, abs(magnification) >= 0.07, pressed == nil else { return }
        pinched = true
        if magnification > 0 { zoomIn() } else { zoomOut() }
    }

    override func scrollWheel(with event: NSEvent) {
        let momentum = !event.momentumPhase.isEmpty
        let now = event.timestamp
        let began = event.phase == .began || (!momentum && event.phase.isEmpty && now - lastScroll >= GestureAxisLock.restGap)
        if began { wheelTravel = 0 }
        lastScroll = now
        let change = axis.filter(x: event.scrollingDeltaX, y: event.scrollingDeltaY,
                                 precise: event.hasPreciseScrollingDeltas, momentum: momentum,
                                 began: began, phased: !event.phase.isEmpty, at: now)
        guard allowed, !momentum, pressed == nil else { return }
        let points = change.x == 0 ? change.y : change.x
        guard points != 0 else { return }
        wheelTravel += event.hasPreciseScrollingDeltas ? points : points < 0 ? -32 : 32
        guard abs(wheelTravel) >= 32 else { return }
        let forward = wheelTravel < 0
        wheelTravel = 0
        if event.modifierFlags.contains(.option) {
            if forward { zoomIn() } else { zoomOut() }
        } else if change.x != 0 {
            move(by: forward ? 1 : -1)
        } else {
            select(camera: forward ? 1 : 0)
        }
    }
}

@MainActor private final class MosaicRowLabel: NSView {
    private let camera = NSTextField(labelWithString: "")
    private let file = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        camera.font = .systemFont(ofSize: 12, weight: .semibold)
        file.font = .systemFont(ofSize: 11)
        file.lineBreakMode = .byTruncatingMiddle
        file.textColor = Chrome.Palette.overMedia.secondaryText
        addSubview(camera)
        addSubview(file)
    }

    required init?(coder: NSCoder) { nil }

    func configure(camera value: CameraGroup.Camera, current: Bool) {
        camera.stringValue = value.name + (current ? "  ·  Current" : "")
        file.stringValue = value.url.lastPathComponent
        file.toolTip = file.stringValue
        needsLayout = true
    }

    func select(_ active: Bool) {
        camera.textColor = active ? FilmstripPlayhead.accent : Chrome.Palette.overMedia.text
    }

    override func layout() {
        super.layout()
        let width = min(camera.intrinsicContentSize.width.rounded(.up), bounds.width)
        camera.frame = NSRect(x: 0, y: floor(bounds.midY - 8), width: width, height: 16)
        file.frame = NSRect(x: width + 10, y: floor(bounds.midY - 8), width: max(0, bounds.width - width - 10), height: 16)
    }
}

/// A tile always reports the actual timestamp of its own frame, including at a frame-rate mismatch.
@MainActor private final class MosaicTile: NSView {
    weak var owner: CameraMosaicView?
    private(set) var camera = 0
    private(set) var column = 0
    private(set) var target: Double = 0
    private(set) var aspect: CGFloat = 1
    /// A known gap on the shorter camera is also a finished result.
    private(set) var resolved = false
    private(set) var poster: GridPreviewSample?
    private(set) var shown: GridPreviewSample?
    private var name = ""
    private let picture = CALayer()
    private let caption = CATextLayer()
    private let placeholder = CATextLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor(srgbRed: 0.10, green: 0.115, blue: 0.13, alpha: 1).cgColor
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        caption.fontSize = 11
        caption.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        caption.alignmentMode = .center
        caption.backgroundColor = NSColor.black.withAlphaComponent(0.78).cgColor
        caption.cornerRadius = 4
        placeholder.alignmentMode = .center
        placeholder.fontSize = 11
        placeholder.font = NSFont.systemFont(ofSize: 11)
        placeholder.foregroundColor = Chrome.Palette.overMedia.secondaryText.cgColor
        for item in [picture, caption, placeholder] { layer?.addSublayer(item) }
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityHelp("Open this camera at the pictured time")
    }

    required init?(coder: NSCoder) { nil }

    func prepare(camera: Int, column: Int, name: String, time: Double) {
        self.camera = camera
        self.column = column
        self.name = name
        target = time
        isHidden = false
        clearPicture()
    }

    func reset() {
        isHidden = true
        setAccessibilityHidden(true)
        clearPicture()
    }

    func clearPicture() {
        resolved = false
        poster = nil
        show(nil, empty: "Loading…")
        setAccessibilityEnabled(false)
        setAccessibilityLabel("\(name), \(FrameNaming.timecode(target)), loading")
    }

    func markUnavailable() {
        show(nil, empty: "Unavailable")
        setAccessibilityLabel("\(name), \(FrameNaming.timecode(target)), unavailable")
        setAccessibilityEnabled(false)
    }

    func setPoster(_ image: GridPreviewSample?, aspect: Double) {
        self.aspect = aspect.isFinite && aspect > 0 ? aspect : 1
        resolved = true
        poster = image
        show(image)
        setAccessibilityEnabled(image != nil)
        let time = FrameNaming.timecode(image?.seconds ?? target)
        setAccessibilityLabel("\(name), \(time)" + (image == nil ? ", unavailable" : ""))
    }

    func restorePoster() {
        if shown?.pts != poster?.pts { show(poster) }
    }

    func show(_ image: GridPreviewSample?, empty: String = "No footage") {
        shown = image
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.contents = image?.image
        placeholder.string = image == nil ? empty : ""
        caption.string = FrameNaming.timecode(image?.seconds ?? target)
        fitPicture()
        CATransaction.commit()
    }

    func highlight(column: Bool, selected: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.borderColor = (column ? FilmstripPlayhead.accent : Chrome.Palette.overMedia.rim).cgColor
        layer?.borderWidth = selected ? 2.5 : 1
        caption.foregroundColor = (selected ? FilmstripPlayhead.accent : Chrome.Palette.overMedia.text).cgColor
        CATransaction.commit()
        setAccessibilitySelected(selected)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        caption.contentsScale = window?.backingScaleFactor ?? 2
        placeholder.contentsScale = caption.contentsScale
        caption.frame = CGRect(x: 7, y: 7, width: max(1, min(94, bounds.width - 14)), height: 16)
        placeholder.frame = CGRect(x: 0, y: floor(bounds.midY - 7), width: bounds.width, height: 15)
        fitPicture()
        CATransaction.commit()
    }

    private func fitPicture() {
        guard let image = shown?.image else { return }
        let width = CGFloat(image.width) * aspect
        let height = CGFloat(image.height)
        let scale = min(bounds.width / width, bounds.height / height)
        picture.frame = CGRect(x: floor((bounds.width - width * scale) / 2),
                               y: floor((bounds.height - height * scale) / 2),
                               width: width * scale, height: height * scale)
    }

    override func mouseDown(with event: NSEvent) { owner?.arm(self) }
    override func mouseUp(with event: NSEvent) {
        owner?.release(self, inside: bounds.contains(convert(event.locationInWindow, from: nil)))
    }
    override func accessibilityPerformPress() -> Bool { owner?.activate(self) ?? false }
}
