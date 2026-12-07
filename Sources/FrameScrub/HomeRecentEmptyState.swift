import AppKit
import HomeChrome

/// Recent's open action, attached once and reused with the browser.
final class HomeRecentEmptyState: NSStackView {
    @MainActor private struct ToolbarState {
        let item: NSToolbarItem
        let enabled: Bool
        let autovalidates: Bool
        let alpha: CGFloat
        let controls: [(NSControl, Bool)]

        init(_ item: NSToolbarItem) {
            self.item = item
            enabled = item.isEnabled
            autovalidates = item.autovalidates
            alpha = item.view?.alphaValue ?? 1
            controls = (item.view?.subviews ?? []).compactMap { view in
                guard let control = view as? NSControl else { return nil }
                return (control, control.isEnabled)
            }
        }

        func restore() {
            item.isEnabled = enabled
            item.autovalidates = autovalidates
            item.view?.alphaValue = alpha
            for (control, wasEnabled) in controls { control.isEnabled = wasEnabled }
        }
    }

    private let open = NSButton()
    private static let gridItems: Set<String> = ["home.sort", "home.aspect", "home.zoom", "home.search"]
    private var subduedItems: [ToolbarState] = []
    private weak var toolbar: NSToolbar?

    init(in browser: NSView) {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .centerX
        spacing = 10
        open.title = "Open Video…"
        open.bezelStyle = .rounded
        open.bezelColor = .controlAccentColor
        open.controlSize = .large
        open.image = Icons.symbol("film", pointSize: 15, description: nil)
        open.imagePosition = .imageLeading
        open.target = self
        open.action = #selector(openVideo)
        open.keyEquivalent = "\r"
        open.toolTip = "Open a video (⌘O)"
        let hint = NSTextField(wrappingLabelWithString: "Or drop a video here.")
        hint.alignment = .center
        hint.font = Chrome.Text.font(.body)
        hint.textColor = .secondaryLabelColor
        addArrangedSubview(open)
        addArrangedSubview(hint)
        translatesAutoresizingMaskIntoConstraints = false
        browser.addSubview(self, positioned: .above, relativeTo: nil)
        NSLayoutConstraint.activate([
            centerXAnchor.constraint(equalTo: browser.centerXAnchor),
            centerYAnchor.constraint(equalTo: browser.centerYAnchor),
            widthAnchor.constraint(lessThanOrEqualTo: browser.widthAnchor, constant: -32),
        ])
    }

    required init(coder: NSCoder) { fatalError("not used") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let toolbar, !isHidden { subdueGridItems(in: toolbar) }
    }

    func show(_ empty: Bool, toolbar: NSToolbar) {
        self.toolbar = toolbar
        isHidden = !empty
        open.isEnabled = empty
        guard empty else {
            for state in subduedItems { state.restore() }
            subduedItems.removeAll()
            return
        }
        subdueGridItems(in: toolbar)
    }

    private func subdueGridItems(in toolbar: NSToolbar) {
        // NSToolbar retains its items. Remember their original states across the empty listing only.
        for item in toolbar.items where Self.gridItems.contains(item.itemIdentifier.rawValue)
            && !subduedItems.contains(where: { $0.item === item }) {
            let state = ToolbarState(item)
            subduedItems.append(state)
            item.autovalidates = false
            item.isEnabled = false
            item.view?.alphaValue = 0.55
            for (control, _) in state.controls { control.isEnabled = false }
        }
    }

    @objc private func openVideo() {
        NSApp.sendAction(#selector(AppDelegate.openDocument(_:)), to: NSApp.delegate, from: open)
    }
}
