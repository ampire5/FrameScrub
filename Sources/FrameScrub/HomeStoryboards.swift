import AppKit
import FrameScrubCore
import HomeScreenKit

extension MediaPresentation {
    var index: Int { Self.allCases.firstIndex(of: self)! }
    var tip: String {
        switch self {
        case .posters: "Posters — move across a card to skim"
        case .cover: "Cover — poster and three moments"
        case .sheets: "Sheets — nine frames per video (hold ⌥ to preview)"
        case .strips: "Strips — three to nine moments"
        case .scenes: "Scenes — visually distinct moments"
        case .cinema: "Cinema — fit original proportions"
        }
    }
    var symbol: String { toolbarSymbol }
}

@MainActor final class HomeStoryboards: NSObject, NSMenuDelegate {
    typealias Mode = MediaPresentation
    private struct Card: Hashable {
        let id: String
        let url: URL
        let date: Date?
        let size: Int64?
    }

    private struct Request: Hashable {
        let card: Card
        let format: CardStoryboard.Format
    }

    private weak var browser: HomeBrowserView?
    private var visible: [Card] = []
    private var scaleWidth: CGFloat = 0
    private var cache: [Request: CGImage] = [:]
    private var transientSkim: Request?
    private var moments: [Request: [Int]] = [:]
    private var smart: Bool { UserDefaults.standard.bool(forKey: "homeSmartPoster") }
    private var manual = UserDefaults.standard.dictionary(forKey: "homePosterSlots") as? [String: Int] ?? [:]
    private var actionTask: Task<Void, Never>?
    private var actionFlag: CancellationFlag?
    private var failed = Set<Request>()
    private var overlays: [String: (Request, CALayer)] = [:]
    private var hover: String?
    private var position: CGFloat = 0
    private var scrub: Int?
    private var delay: Task<Void, Never>?
    private var worker: (Request, CancellationFlag)?
    private var paused = false
    private var temporary = false
    private var effective: Mode { temporary ? .sheets : mode }
    private(set) var mode = Mode(rawValue: UserDefaults.standard.string(forKey: "homeStoryboardMode") ?? "") ?? .posters
    var shownCount: Int { overlays.count }

    var benchCovers: [String: CALayer] {
        overlays.compactMapValues { $0.1 as? CoverLayer }
    }

    var hasPreviewWork: Bool { worker != nil || delay != nil || hover != nil }

    func install(_ browser: HomeBrowserView, source: FrameScrubHomeSource) {
        self.browser = browser
        browser.mediaPresentation = mode
        browser.onTabPresentation = { [weak self] value in self?.choose(value, persist: false) }
        browser.gridDensity = GridDensity(rawValue: UserDefaults.standard.string(forKey: "homeDensity") ?? "") ?? .regular
        let menu = NSMenu(title: "Card Details")
        menu.delegate = self
        applyDetails()
        menuNeedsUpdate(menu)
        browser.setVideoDetailsMenu(menu)
        browser.configureVideoCards(Mode.allCases.map { ($0.symbol, $0.rawValue, $0.tip) },
                                    selected: mode.index) { [weak self] index in
            self?.choose(Mode.allCases[index])
        }
        locationChanged(browser.location)
        source.onPausePreviews = { [weak self] pause in
            guard let self else { return }
            paused = pause
            if pause { cancelAction() }
            refresh()
        }
        browser.onPreviewViewport = { [weak self, weak source, weak browser] entries in
            guard let self, let browser, let source else { return }
            update(entries.filter { source.canShowContactSheet($0, in: browser.location) })
        }
        browser.onPreviewPointer = { [weak self] id, fraction in self?.pointer(id, fraction) }
    }

    private enum Metadata: String { case always, hover, hidden }
    private var metadata: Metadata {
        UserDefaults.standard.string(forKey: "homeVideoMetadata").flatMap(Metadata.init) ?? .always
    }

    private func applyDetails() {
        browser?.minimalCards = UserDefaults.standard.bool(forKey: "homeMinimal")
        browser?.selectedVideoFields = UserDefaults.standard.stringArray(forKey: "homeFields") ?? fields.map { $0.0 }
        browser?.showsCardData = metadata == .always
        browser?.videoMetadataOnHover = metadata == .hover
        browser?.showsVideoDuration = !UserDefaults.standard.bool(forKey: "homeHideDuration")
    }

    private let fields = [("codec", "Codec"), ("bitrate", "Bitrate"), ("resolution", "Resolution"),
                          ("transfer", "Dynamic Range"), ("rate", "Frame Rate"), ("dimensions", "Dimensions"), ("size", "File Size")]

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let browser else { return }
        menu.removeAllItems()
        func option(_ title: String, _ value: Any, _ active: Bool, in parent: NSMenu? = nil) {
            let item = (parent ?? menu).addItem(withTitle: title, action: #selector(detailChosen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = value
            item.state = active ? .on : .off
        }
        let density = NSMenu()
        menu.addItem(withTitle: "Spacing", action: nil, keyEquivalent: "").submenu = density
        for value in GridDensity.allCases { option(value.rawValue, value, browser.gridDensity == value, in: density) }
        option("Minimal — Details on Hover", "homeMinimal", browser.minimalCards)
        option("Smart Posters", "homeSmartPoster", smart)
        menu.addItem(.sectionHeader(title: "File Names"))
        for (name, title) in [(GridNames.auto, "Automatic"), (.below, "Below Picture"), (.photo, "On Picture"), (.off, "Hide Names")] {
            option(title, name, browser.names == name)
        }
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: "Metadata"))
        for (mode, title) in [(Metadata.always, "Always Show Metadata"), (.hover, "Show Metadata on Hover"), (.hidden, "Hide Metadata")] {
            option(title, mode, metadata == mode)
        }
        menu.addItem(.separator())
        let choices = NSMenu(), order = NSMenu()
        menu.addItem(withTitle: "Visible Fields", action: nil, keyEquivalent: "").submenu = choices
        menu.addItem(withTitle: "Move Badge to Front", action: nil, keyEquivalent: "").submenu = order
        for (id, name) in fields { option(name, id, browser.selectedVideoFields.contains(id), in: choices) }
        for id in browser.selectedVideoFields where id != "dimensions" && id != "size" {
            if let name = fields.first(where: { $0.0 == id })?.1 { option(name, "+" + id, false, in: order) }
        }
        option("Show Duration and Progress", !browser.showsVideoDuration, browser.showsVideoDuration)
    }

    @objc private func detailChosen(_ sender: NSMenuItem) {
        switch sender.representedObject {
        case let value as GridDensity:
            browser?.gridDensity = value
            UserDefaults.standard.set(value.rawValue, forKey: "homeDensity")
        case let key as String:
            if key.hasPrefix("home") {
                UserDefaults.standard.set(!UserDefaults.standard.bool(forKey: key), forKey: key)
                resetPresentation()
            } else {
                var selected = browser?.selectedVideoFields ?? []
                if key.hasPrefix("+") {
                    let id = String(key.dropFirst())
                    selected.removeAll { $0 == id }
                    selected.insert(id, at: 0)
                } else if selected.contains(key) { selected.removeAll { $0 == key } }
                else { selected.append(key) }
                UserDefaults.standard.set(selected, forKey: "homeFields")
            }
        case let names as GridNames: browser?.onNames?(names)
        case let mode as Metadata: UserDefaults.standard.set(mode.rawValue, forKey: "homeVideoMetadata")
        case let show as Bool: UserDefaults.standard.set(!show, forKey: "homeHideDuration")
        default: return
        }
        applyDetails()
    }

    func locationChanged(_ location: BrowserLocation) {
        cancelAction()
        let supported = location == .source(HomeRecent.source) || FileViewClipboard.folder(in: location) != nil
        browser?.showVideoCards(supported)
        browser?.filmstripCards = supported && effective == .strips
    }

    func choose(_ value: Mode, persist: Bool = true) {
        mode = value
        browser?.mediaPresentation = value
        if persist { UserDefaults.standard.set(value.rawValue, forKey: "homeStoryboardMode") }
        if let browser, browser.canChooseCardStyle, browser.cardStyle != .posters {
            browser.chooseCardStyle(.posters)
        }
        resetPresentation()
    }

    func peek(_ active: Bool) {
        guard temporary != active else { return }
        temporary = active
        resetPresentation()
    }

    private func resetPresentation() {
        delay?.cancel()
        delay = nil
        hover = nil
        scrub = nil
        clearLayers()
        browser?.selectVideoCards(effective.index)
        if let browser { locationChanged(browser.location) }
        refresh()
    }

    func cancelAction() {
        actionFlag?.cancel()
        actionTask?.cancel()
        actionTask = nil
        actionFlag = nil
    }

    func cardAction(_ item: String, url: URL, source: FrameScrubHomeSource) {
        guard let browser else { return }
        cancelAction()
        let flag = CancellationFlag()
        actionFlag = flag
        let location = browser.location
        let list = browser.pilotEntries
        let store = source.posterStore(recent: location == .source(HomeRecent.source))
        let point = browser.convert(browser.window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil)
        actionTask = Task { [weak self, weak browser] in
            let menu = NSMenu()
            if item == "poster-slot" {
                let image = await Task.detached(priority: .userInitiated) {
                    try? CardStoryboard.cached(url: url, format: .skim, cancel: flag)
                }.value
                guard let self, !flag.isCancelled else { return }
                if let image {
                    for i in 0..<9 {
                        guard let frame = CardStoryboard.sample(i, in: image) else { continue }
                        let option = menu.addItem(withTitle: "Frame " + String(i + 1), action: #selector(setPoster(_:)), keyEquivalent: "")
                        option.image = NSImage(cgImage: frame, size: NSSize(width: 96, height: 54))
                        option.target = self
                        option.tag = i
                        option.representedObject = url.path
                        option.state = manual[url.path] == i ? .on : .off
                    }
                }
                let reset = menu.addItem(withTitle: "Automatic Poster", action: #selector(setPoster(_:)), keyEquivalent: "")
                reset.target = self
                reset.tag = -1
                reset.representedObject = url.path
            } else {
                let results = await Task.detached(priority: .utility) { () -> [BrowserEntry] in
                    guard let image = store.image(for: url) else { return [] }
                    let target = SceneSignature.of(CIImage(cgImage: image))
                    var best: [(Double, BrowserEntry)] = []
                    for entry in list where entry.isFile && entry.url != url {
                        guard !flag.isCancelled else { return [] }
                        autoreleasepool {
                            guard let image = store.image(for: entry.url) else { return }
                            let distance = target.difference(SceneSignature.of(CIImage(cgImage: image)))
                            best.append((distance, entry))
                            best.sort { $0.0 < $1.0 }
                            if best.count > 10 { best.removeLast() }
                        }
                    }
                    return best.map { $0.1 }
                }.value
                guard let self, !flag.isCancelled else { return }
                menu.addItem(.sectionHeader(title: "Closest Cached Posters"))
                for entry in results {
                    let option = menu.addItem(withTitle: entry.name, action: #selector(selectMatch(_:)), keyEquivalent: "")
                    option.target = self
                    option.representedObject = entry.id
                    option.toolTip = entry.url.path
                }
            }
            guard let browser, browser.location == location, !flag.isCancelled,
                  !browser.isHiddenOrHasHiddenAncestor, browser.window?.occlusionState.contains(.visible) == true else { return }
            if menu.items.count < 2 && item != "poster-slot" { browser.showToast("No cached previews available"); return }
            menu.popUp(positioning: nil, at: point, in: browser)
        }
    }

    @objc private func setPoster(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        manual[path] = sender.tag < 0 ? nil : sender.tag
        UserDefaults.standard.set(manual, forKey: "homePosterSlots")
        choose(.posters)
    }

    @objc private func selectMatch(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        browser?.select(id: id)
    }

    func stop() {
        temporary = false
        update([])
        browser?.selectVideoCards(mode.index)
        transientSkim = nil
        cache.removeAll()
        moments.removeAll()
        cancelAction()
    }

    private func pixels(_ id: String) -> CGFloat {
        guard let browser else { return 0 }
        return (browser.previewRect(id)?.width ?? browser.cardSize) * (browser.window?.backingScaleFactor ?? 1)
    }

    func update(_ entries: [BrowserEntry]) {
        let next = entries.compactMap { entry -> Card? in
            guard let rect = browser?.previewRect(entry.id), VideoCardScale(rect.size).allowsMosaic else { return nil }
            return Card(id: entry.id, url: entry.url, date: entry.date, size: entry.size)
        }
        let lostHover = hover.map { id in !canSkim(id) || !next.contains { $0.id == id } } ?? false
        let width = next.first.map { pixels($0.id) } ?? 0
        if !lostHover && next == visible && width == scaleWidth {
            for (id, (_, layer)) in overlays {
                if layer.superlayer == nil { browser?.attachPreview(layer, to: id) }
                if let cover = layer as? CoverLayer { showCover(cover, id: id) }
            }
            return
        }
        visible = next
        scaleWidth = width
        let cards = Set(next)
        failed = failed.filter { cards.contains($0.card) }
        if lostHover {
            self.hover = nil
            delay?.cancel()
            delay = nil
            scrub = nil
        }
        refresh()
    }

    private func showCover(_ layer: CoverLayer, id: String) {
        if let request = overlays[id]?.0, let atlas = cache[request],
           let slot = manual[request.card.url.path] ?? (smart ? moments[request]?.first : nil) {
            layer.showSlot(slot, atlas: atlas)
        } else { layer.show(browser?.previewPicture(id)) }
    }

    private func canSkim(_ id: String) -> Bool {
        guard let rect = browser?.previewRect(id) else { return false }
        return VideoCardScale(rect.size).allowsSkim
    }

    private func pointer(_ id: String, _ value: CGFloat?) {
        guard let value, !paused, canSkim(id) else {
            guard hover == id else { return }
            delay?.cancel()
            delay = nil
            hover = nil
            scrub = nil
            refresh()
            return
        }
        guard !temporary, effective != .strips, effective != .cinema, visible.contains(where: { $0.id == id }) else { return }
        if hover != id {
            delay?.cancel()
            hover = id
            position = value
            scrub = nil
            delay = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled, let self, hover == id else { return }
                delay = nil
                if scrub != nil { refresh() }
            }
            refresh()
        } else if abs(position - value) > 0.025 {
            position = value
            let slot = min(8, max(0, Int(value * 9)))
            if scrub != slot {
                scrub = slot
                if delay == nil { refresh() }
            }
        }
    }

    private func clearLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (_, layer) in overlays.values { layer.removeFromSuperlayer() }
        CATransaction.commit()
        overlays.removeAll()
    }

    // Limit visible raster demand and retained alternates by bytes, including
    // high-resolution hover frames. See the Home preview window bench.
    private let budget = 64 * 1024 * 1024
    private func stripCount(_ id: String) -> Int {
        Mode.stripCount(width: browser?.previewRect(id)?.width ?? 0)
    }

    private func requests() -> [Request] {
        var result: [Request] = []
        var remaining = budget
        if let hover, delay == nil, scrub != nil, let card = visible.first(where: { $0.id == hover }) {
            let format = CardStoryboard.Format.skim(pixels: pixels(hover))
            result.append(Request(card: card, format: format))
            remaining -= format.bytes
        }
        if effective == .cover {
            // Keep two grids of covers and one foreground skim. Moving the pointer
            // must never change the requested resolution of a neighbouring card.
            let grids = budget - CardStoryboard.Format.largeSkim.bytes
            let available = max(grids / 2, min(grids, visible.count * CardStoryboard.Format.compactSheet.bytes))
            let format: CardStoryboard.Format = [.skim, .sheet, .compactSheet].first {
                visible.count * $0.bytes <= available
            } ?? .compactSheet
            let active = result.first
            for card in visible.prefix(available / format.bytes) {
                let base = Request(card: card, format: format)
                if base != active { result.append(base) }
            }
            return result
        }
        guard effective != .cinema else { return result }
        let skim = result.first?.card
        let count = visible.count - result.count
        let base: CardStoryboard.Format = remaining >= count * CardStoryboard.Format.sheet.bytes ? .sheet : .compactSheet
        for card in visible where card != skim {
            if effective == .posters && !smart && manual[card.url.path] == nil { continue }
            var format = base
            // A small viewport can retain the skim master immediately. Reserve a
            // sheet for every remaining thumbnail before upgrading the next one.
            if effective == .sheets {
                let reserve = (visible.count - result.count - 1) * format.bytes
                if remaining >= CardStoryboard.Format.skim.bytes + reserve { format = .skim }
            } else {
                let tile = pixels(card.id) / CGFloat(effective == .strips ? stripCount(card.id) : 1)
                let desired = CardStoryboard.Format.skim(pixels: effective == .strips ? tile * 16 / 9 : tile)
                let reserve = (visible.count - result.count - 1) * format.bytes
                if remaining >= desired.bytes + reserve { format = desired }
                else if remaining >= CardStoryboard.Format.skim.bytes + reserve { format = .skim }
            }
            guard remaining >= format.bytes else { break }
            result.append(Request(card: card, format: format))
            remaining -= format.bytes
        }
        return result
    }

    // Share nine-frame atlases across presentations. A small sheet can fill a strip
    // immediately, but only a sufficiently large centre crop replaces the sharp raster.
    private func resident(_ request: Request, preview: Bool = false) -> Request? {
        if cache[request] != nil { return request }
        let format = request.format
        let candidates: [CardStoryboard.Format] = [.sheet, .skim, .wideSkim, .largeSkim, .compactSheet]
        for other in candidates {
            if !preview && other.tileHeight < format.tileHeight { continue }
            let key = Request(card: request.card, format: other)
            if cache[key] != nil { return key }
        }
        return nil
    }

    /// Reusing larger rasters must leave room for every requested card.
    private func sources(for wanted: [Request]) -> [Request: Request] {
        var spare = budget - wanted.reduce(0) { $0 + $1.format.bytes }
        var sources: [Request: Request] = [:]
        for target in wanted {
            // A skim is a temporary replacement, never the backing atlas of a cover.
            if effective == .cover {
                if cache[target] != nil { sources[target] = target }
                continue
            }
            guard let match = resident(target) else { continue }
            let extra = match.format.bytes - target.format.bytes
            guard extra <= spare else { continue }
            sources[target] = match
            spare -= extra
        }
        return sources
    }

    private func refresh() {
        if paused {
            worker?.1.cancel()
            clearLayers()
            return
        }
        let wanted = requests()
        // Retire only the extra raster. The cover underneath remains ready on mouse exit.
        if let transientSkim, !wanted.contains(transientSkim) {
            cache[transientSkim] = nil
            moments[transientSkim] = nil
            self.transientSkim = nil
        }
        let ready = sources(for: wanted)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let ids = Set(wanted.map { $0.card.id })
        for id in Array(overlays.keys) where !ids.contains(id) {
            overlays.removeValue(forKey: id)?.1.removeFromSuperlayer()
        }
        for request in wanted {
            let id = request.card.id
            if effective == .cover, id == hover, scrub != nil, delay == nil, request != wanted.first { continue }
            let strip = effective == .strips
            let source = ready[request] ?? (id != hover ? resident(request, preview: true) : nil)
            let skimming = id == hover && delay == nil && scrub != nil && request.format != .sheet
            let cover = effective == .cover && !skimming
            // Keep the current cover or sheet until the foreground skim is ready.
            if skimming, source == nil, let old = overlays[id]?.0, old.card == request.card, cache[old] != nil { continue }
            if let (old, layer) = overlays[id], old != source
                || (strip && layer.sublayers?.count != stripCount(id))
                || ((layer is MomentsLayer) && skimming) || (layer is CoverLayer) != cover
                || (layer.contentsRect.width < 1) != skimming {
                layer.removeFromSuperlayer()
                overlays[id] = nil
            }
            guard let source, let image = cache[source] else { continue }
            let layer: CALayer
            if let existing = overlays[id]?.1 { layer = existing }
            else if strip && !source.format.isStrip {
                layer = MomentsLayer(sheet: image, slots: Mode.samples(count: stripCount(id), available: 9), strip: true)
            } else if !skimming && effective == .scenes {
                layer = MomentsLayer(sheet: image, slots: (moments[source] ?? [4]).sorted(), strip: false)
            } else if !skimming && effective == .posters {
                let slot = manual[request.card.url.path] ?? moments[source]?.first ?? 4
                layer = MomentsLayer(sheet: image, slots: [slot], strip: false)
            } else if cover {
                layer = CoverLayer(sheet: image)
            } else {
                layer = CALayer()
                layer.contentsGravity = .resizeAspect
                layer.contents = image
            }
            if skimming, let scrub {
                layer.contentsRect = CGRect(x: CGFloat(scrub % 3) / 3, y: CGFloat(scrub / 3) / 3,
                                            width: 1.0 / 3, height: 1.0 / 3)
                if layer.sublayers == nil {
                    let mark = CALayer()
                    mark.backgroundColor = NSColor.systemOrange.cgColor
                    layer.addSublayer(mark)
                }
                let size = browser?.previewRect(id)?.size ?? .zero
                layer.sublayers?.first?.frame = CGRect(x: (CGFloat(scrub) + 0.5) * size.width / 9,
                                                       y: 0, width: 2, height: size.height)
            }
            overlays[id] = (source, layer)
            if let cover = layer as? CoverLayer { showCover(cover, id: id) }
            if layer.superlayer == nil { browser?.attachPreview(layer, to: id) }
        }
        CATransaction.commit()
        if let worker {
            let urgent = wanted.first { $0.card.id == hover && scrub != nil && delay == nil }
            let superseded = urgent.map { $0 != worker.0 && ready[$0] == nil && !failed.contains($0) } ?? false
            if !wanted.contains(worker.0) || superseded { worker.1.cancel() }
            return
        }
        guard let request = wanted.first(where: { ready[$0] == nil && !failed.contains($0) }) else { return }
        let flag = CancellationFlag()
        worker = (request, flag)
        Task.detached(priority: .utility) { [weak self] in
            let image = try? CardStoryboard.cached(url: request.card.url, format: request.format, cancel: flag)
            let picks = flag.isCancelled ? [] : image.map(CardStoryboard.moments) ?? []
            await self?.finish(request, image: image, picks: picks, cancelled: flag.isCancelled)
        }
    }

    private func finish(_ request: Request, image: CGImage?, picks: [Int], cancelled: Bool) {
        worker = nil
        let wanted = requests()
        if !cancelled, wanted.contains(request) {
            if let image {
                var bytes = cache.keys.reduce(request.format.bytes) { $0 + $1.format.bytes }
                let protected = Set(sources(for: wanted).values)
                for old in Array(cache.keys) where bytes > budget && !protected.contains(old) {
                    cache[old] = nil
                    moments[old] = nil
                    bytes -= old.format.bytes
                }
                assert(bytes <= budget)
                if effective == .cover, request == wanted.first,
                   wanted.dropFirst().contains(where: { $0.card == request.card }) {
                    transientSkim = request
                }
                cache[request] = image
                moments[request] = picks
            } else { failed.insert(request) }
        }
        refresh()
    }
}

/// Every tile references a region of the same bitmap. Crop without stretching.
private final class MomentsLayer: CALayer {
    private var slots: [Int] = []
    private var strip = false
    override init(layer: Any) {
        super.init(layer: layer)
        if let other = layer as? MomentsLayer { slots = other.slots; strip = other.strip }
    }
    required init?(coder: NSCoder) { fatalError() }

    init(sheet: CGImage, slots: [Int], strip: Bool) {
        super.init()
        self.slots = slots
        self.strip = strip
        for _ in slots {
            let tile = CALayer()
            tile.contents = sheet
            addSublayer(tile)
        }
    }

    override func layoutSublayers() {
        let rows = !strip && slots.count == 4 ? 2 : 1
        let cols = max(1, slots.count / rows)
        for (i, tile) in (sublayers ?? []).enumerated() where slots.indices.contains(i) {
            let w = bounds.width / CGFloat(cols), h = bounds.height / CGFloat(rows)
            guard w > 1, h > 1 else { continue }
            tile.frame = CGRect(x: CGFloat(i % cols) * w, y: CGFloat(i / cols) * h,
                                width: w - (i % cols == cols - 1 ? 0 : 1), height: h - (i / cols == rows - 1 ? 0 : 1))
            let ratio = (w / h) * 9 / 16
            let cw = min(1, ratio) / 3, ch = min(1, 1 / ratio) / 3
            tile.contentsRect = CGRect(x: (CGFloat(slots[i] % 3) + 0.5) / 3 - cw / 2,
                                       y: (CGFloat(slots[i] / 3) + 0.5) / 3 - ch / 2, width: cw, height: ch)
        }
    }
}

/// The full-resolution poster stays dominant. Three moments share the sheet bitmap.
private final class CoverLayer: CALayer {
    private let poster = CALayer()

    func showSlot(_ slot: Int, atlas: CGImage) {
        poster.contents = atlas
        poster.contentsRect = CGRect(x: CGFloat(slot % 3) / 3, y: CGFloat(slot / 3) / 3,
                                     width: 1.0 / 3, height: 1.0 / 3)
    }

    func show(_ image: CGImage?) {
        guard let image else { return }
        if let current = poster.contents, (current as AnyObject) === image { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        poster.contents = image
        poster.contentsRect = CGRect(x: 0, y: 0, width: 1, height: 1)
        CATransaction.commit()
    }

    init(sheet: CGImage) {
        super.init()
        backgroundColor = NSColor.black.cgColor
        poster.contents = sheet
        poster.contentsRect = CGRect(x: 0, y: 0, width: 1.0 / 3, height: 1.0 / 3)
        poster.contentsGravity = .resizeAspectFill
        poster.masksToBounds = true
        addSublayer(poster)
        for row in 0..<3 {
            let sample = CALayer()
            sample.contents = sheet
            sample.contentsRect = CGRect(x: 0.375, y: CGFloat(row) / 3, width: 0.25, height: 1.0 / 3)
            addSublayer(sample)
        }
    }
    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSublayers() {
        let split = (bounds.width * 0.75).rounded()
        let height = bounds.height / 3
        poster.frame = CGRect(x: 0, y: 0, width: split - 1, height: bounds.height)
        for (index, sample) in (sublayers ?? []).dropFirst().enumerated() {
            sample.frame = CGRect(x: split, y: CGFloat(index) * height,
                                  width: bounds.width - split, height: max(0, height - 1))
        }
    }
}

extension PlayerWindowController {
    /// A single already-decoded frame bridges the two views. The destination
    /// has focus immediately, even when the animation is still running.
    func flyPicture(_ image: CGImage, card: CGRect, opening: Bool) {
        guard let host = window?.contentView, let layer = host.layer,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let small = host.convert(card, from: nil)
        guard !small.isEmpty, small.intersects(host.bounds) else { return }
        let picture = CALayer()
        picture.contents = image
        picture.contentsGravity = .resizeAspectFill
        picture.masksToBounds = true
        picture.cornerRadius = 7
        picture.frame = opening ? small : host.bounds
        layer.addSublayer(picture)
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.17)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        CATransaction.setCompletionBlock { picture.removeFromSuperlayer() }
        picture.frame = opening ? host.bounds : small
        picture.opacity = 0
        CATransaction.commit()
    }
}
