import AppKit
import FrameScrubCore
import HomeScreenKit
import HomeScreenModel

/// A destination in the selected tab, with no listing or thumbnail generation of its own.
@MainActor final class HomeStartPage: NSView {
    static let id = "video-start"
    static let location = BrowserLocation.source(id)
    private final class Canvas: NSView { override var isFlipped: Bool { true } }
    private let scroll = NSScrollView()
    private let canvas = Canvas()
    private let title = NSTextField(labelWithString: "Browse")
    private let heading = NSTextField(labelWithString: "Continue Viewing")
    private let empty = NSTextField(wrappingLabelWithString: "Open a video to see it here.")
    private var routes: [NSButton] = []
    private var cards: [ResumeButton] = []
    private var load: Task<Void, Never>?
    private let reader = ArtworkReader()

    // New tabs share a single reader, including while an old network read unwinds.
    private actor ArtworkReader {
        func read(_ url: URL, recent: ThumbnailStore, posters: ThumbnailStore,
                  positions: ResumeStore) -> (CGImage?, String?, Double?)? {
            guard !Task.isCancelled else { return nil }
            let entry = positions.entry(for: url)
            guard !Task.isCancelled else { return nil }
            let picture = recent.image(for: url, predecode: true) ?? posters.image(for: url, predecode: true)
            return (picture, RecentFiles.timeText(position: entry?.position, duration: entry?.duration),
                    RecentFiles.progress(position: entry?.position, duration: entry?.duration))
        }
    }
    var navigate: ((BrowserLocation) -> Void)?
    var play: ((URL) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        scroll.automaticallyAdjustsContentInsets = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.documentView = canvas
        addSubview(scroll)
        title.font = .systemFont(ofSize: 24, weight: .semibold)
        heading.font = .systemFont(ofSize: 17, weight: .semibold)
        empty.textColor = .secondaryLabelColor
        for label in [title, heading, empty] { canvas.addSubview(label) }
        for (index, route) in [("Files", "folder"), ("Recent", "clock"), ("Favorites", "star"),
                               ("Open Folder…", "folder.badge.plus")].enumerated() {
            let button = NSButton(title: route.0, target: self, action: #selector(visit(_:)))
            button.image = NSImage(systemSymbolName: route.1, accessibilityDescription: nil)
            button.imagePosition = .imageLeading
            button.bezelStyle = .glass
            button.controlSize = .large
            button.tag = index
            routes.append(button)
            canvas.addSubview(button)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func visit(_ sender: NSButton) {
        switch sender.tag {
        case 0: navigate?(.places)
        case 1: navigate?(.source(HomeRecent.source))
        case 2: navigate?(.source(HomeFavorites.sourceID))
        default:
            guard let window else { return }
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.allowsMultipleSelection = false
            panel.beginSheetModal(for: window) { [weak self] result in
                guard result == .OK, let url = panel.url, self?.isHidden == false else { return }
                self?.navigate?(.folder(url))
            }
        }
    }

    @objc private func resume(_ sender: ResumeButton) { play?(sender.url) }

    override func viewDidHide() {
        super.viewDidHide()
        load?.cancel()
        load = nil
    }

    func present(_ urls: [URL], recent: ThumbnailStore, posters: ThumbnailStore, positions: ResumeStore) {
        load?.cancel()
        let videos = Array(urls.prefix(3))
        empty.isHidden = !videos.isEmpty
        heading.isHidden = videos.isEmpty
        while cards.count > videos.count { cards.removeLast().removeFromSuperview() }
        for (index, url) in videos.enumerated() {
            if cards.indices.contains(index), cards[index].url == url { continue }
            let card = ResumeButton(url)
            card.target = self
            card.action = #selector(resume(_:))
            canvas.addSubview(card)
            if cards.indices.contains(index) {
                cards[index].removeFromSuperview()
                cards[index] = card
            } else { cards.append(card) }
        }
        needsLayout = true
        scroll.contentView.scroll(to: .zero)
        // Read only cached artwork, one card at a time. Never start playback or decode a video here.
        load = Task(priority: .utility) { [weak self, reader] in
            for (index, url) in videos.enumerated() {
                guard !Task.isCancelled,
                      let result = await reader.read(url, recent: recent, posters: posters, positions: positions),
                      !Task.isCancelled, let self else { return }
                cards[index].show(result.0, detail: result.1, progress: result.2)
            }
        }
    }

    override func layout() {
        super.layout()
        scroll.frame = bounds
        let width = scroll.contentSize.width
        let gap: CGFloat = 12
        let span = min(960, max(1, width - (width < 500 ? 28 : 64)))
        let left = floor((width - span) / 2)
        title.frame = CGRect(x: left, y: 22, width: span, height: 32)
        let cols = span >= 610 ? 4 : span >= 300 ? 2 : 1
        let buttonWidth = floor((span + gap) / CGFloat(cols)) - gap
        for (i, button) in routes.enumerated() {
            button.frame = CGRect(x: left + CGFloat(i % cols) * (buttonWidth + gap), y: 72 + 54 * CGFloat(i / cols),
                                  width: buttonWidth, height: 44)
        }
        let y = (routes.last?.frame.maxY ?? 0) + 28
        heading.frame = CGRect(x: left, y: y, width: span, height: 24)
        empty.frame = CGRect(x: left, y: y, width: span, height: 44)
        let columns = span >= 630 ? 3 : span >= 410 ? 2 : 1
        let w = floor((span + gap) / CGFloat(columns)) - gap
        let h = floor(w * 9 / 16) + 44
        for (i, card) in cards.enumerated() {
            card.frame = CGRect(x: left + CGFloat(i % columns) * (w + gap),
                                y: y + 38 + CGFloat(i / columns) * (h + gap), width: w, height: h)
        }
        canvas.frame.size = CGSize(width: width, height: max(scroll.contentSize.height, (cards.last?.frame.maxY ?? empty.frame.maxY) + 24))
    }
}

@MainActor private final class ResumeButton: NSButton {
    override var isFlipped: Bool { false }
    let url: URL
    private let art = CALayer()
    private let progress = CALayer()
    private var fraction: CGFloat = 0
    private var detail = ""

    init(_ url: URL) {
        self.url = url
        super.init(frame: .zero)
        title = ""
        isBordered = false
        wantsLayer = true
        art.cornerRadius = 10
        art.masksToBounds = true
        art.backgroundColor = NSColor(white: 0.5, alpha: 0.16).cgColor
        art.contentsGravity = .resizeAspect
        layer?.addSublayer(art)
        progress.backgroundColor = NSColor.controlAccentColor.cgColor
        art.addSublayer(progress)
        toolTip = url.path
        setAccessibilityLabel(url.lastPathComponent)
    }

    required init?(coder: NSCoder) { fatalError() }
    func show(_ image: CGImage?, detail: String?, progress: Double?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        art.contents = image
        CATransaction.commit()
        self.detail = detail ?? ""
        fraction = min(1, max(0, progress ?? 0))
        needsDisplay = true
        needsLayout = true
    }
    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        art.frame = CGRect(x: 0, y: 44, width: bounds.width, height: max(0, bounds.height - 44))
        progress.frame = CGRect(x: 0, y: 0, width: fraction * bounds.width, height: 3)
        CATransaction.commit()
    }
    override func draw(_ dirtyRect: NSRect) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingMiddle
        let name = CGRect(x: 2, y: 20, width: bounds.width-4, height: 18)
        (url.lastPathComponent as NSString).draw(in: name, withAttributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.labelColor, .paragraphStyle: style])
        (detail as NSString).draw(in: name.offsetBy(dx: 0, dy: -18), withAttributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular), .foregroundColor: NSColor.secondaryLabelColor])
    }
}
