import AppKit
import FrameScrubCore
import HomeChrome
import HomeScreenModel
import SlotChrome

/// The playlist (shown in a slot): the folder's videos or a page's list, current one highlighted; a click opens a row.
/// Its filter, view mode and folder order are tools in the slot's capsule (`tools`); the capsule's filter field drives
/// the filter here (`filterEdited`, `filterCommand`, `filterEnded`).
final class PlaylistPanelView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    /// A click or Return opens this index in the navigation playlist.
    var onSelect: ((Int) -> Void)?
    /// The filter text changed (live, as it is typed).
    var onFilter: ((String) -> Void)?
    /// The order picked from the menu.
    var onSort: ((PlaylistSort) -> Void)?
    /// The view picked from the menu.
    var onMode: ((PlaylistView) -> Void)?
    /// Return on the playing video restores keyboard focus without reopening the file.
    var onConfirmCurrent: (() -> Void)?
    /// Esc in the filter field (after clearing it): the keys go back to the player.
    var onEndFilter: (() -> Void)?
    /// 🔍 or ⌘F: the slot opens its capsule's filter field (with `filterText`).
    var onBeginFilter: (() -> Void)?
    var onDismissFilter: (() -> Void)?
    /// The tools changed (the filter's accent, the order).
    var onToolsChanged: (() -> Void)?
    /// Whether the capsule's filter field has the keyboard (set by the slots).
    var editingFilter: (() -> Bool)?
    /// The filter's text, kept while the field is closed.
    private(set) var filterText = ""
    /// The folder's order; nil for a page's list, which keeps the page's order.
    private var sort: BrowserSort?
    private var listName: String?
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private let emptyMessage = NSTextField(wrappingLabelWithString: "No videos in the playlist")
    private let filterCount = NSTextField(labelWithString: "")
    private let filterNavigation = NSTextField(labelWithString: "")
    private let filterCurrent = NSTextField(labelWithString: "Current video outside results")
    private var rows: [PlaylistRow] = []
    private var listBrowse: Int?
    private var omittedCurrent: Int?
    private lazy var clearButton = NSButton(title: "Clear", target: self, action: #selector(clearFilter))
    private lazy var contentTop = scroll.topAnchor.constraint(equalTo: topAnchor)
    private lazy var emptyTop = emptyMessage.topAnchor.constraint(equalTo: topAnchor, constant: PluginPanel.topInset + 16)
    private var filterQuery: String { filterText.trimmingCharacters(in: .whitespaces) }
    /// `playlist-font-size`; the rows grow with it.
    var fontSize: CGFloat = 14 {
        didSet {
            guard fontSize != oldValue else { return }
            table.rowHeight = max(28, (fontSize * 2).rounded())
            table.reloadData()
            if rows.indices.contains(table.selectedRow) { table.scrollRowToVisible(table.selectedRow) }
        }
    }
    private var updating = false
    /// `playlist-view`: the table, or the strip (made the first time it is asked for).
    var mode = PlaylistView.list {
        didSet { if mode != oldValue { applyMode() } }
    }
    /// `playlist-strip-return`.
    var stripReturn: Double = 3 {
        didSet { strip?.returnDelay = stripReturn }
    }
    private var strip: PlaylistStripView?
    private var current = -1
    /// The rows last given, whichever view shows them.
    private var latest: [PlaylistRow] = []

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        // The table refuses first responder, so the selected row is drawn unemphasized (light gray in a light
        // appearance), which would make the white labels unreadable. A dark appearance (inherited by the table
        // and scroll view) keeps the selection colours consistent with the dark overlay.
        Chrome.Palette.overMedia.apply(to: self)   // the slot draws the backdrop
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.backgroundColor = .clear
        table.rowHeight = max(28, (fontSize * 2).rounded())
        table.style = .plain
        table.intercellSpacing = .zero   // rows touch: the stripes and the selection fill the whole row
        table.refusesFirstResponder = true   // clicks still select, but keys keep going to the video view
        table.dataSource = self
        table.delegate = self
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        // The first row starts under the slot's capsule, which lies over the list.
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: PluginPanel.topInset, left: 0, bottom: 0, right: 0)
        addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor), scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            contentTop, scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        installFilterStatus()
        emptyMessage.translatesAutoresizingMaskIntoConstraints = false
        emptyMessage.alignment = .center
        emptyMessage.maximumNumberOfLines = 2
        emptyMessage.lineBreakMode = .byTruncatingTail
        emptyMessage.font = .systemFont(ofSize: 13)
        emptyMessage.textColor = Chrome.Palette.overMedia.secondaryText
        addSubview(emptyMessage)
        NSLayoutConstraint.activate([
            emptyMessage.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            emptyMessage.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            emptyTop,
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Where the names start in a row.
    private let nameInset: CGFloat = 14
    private let filterCountHeight: CGFloat = 20
    private let filterDetailHeight: CGFloat = 14
    private let filterVerticalPadding: CGFloat = 2

    private func installFilterStatus() {
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.9)
        shadow.shadowBlurRadius = 1.5
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        for label in [filterCount, filterNavigation, filterCurrent] {
            label.font = .systemFont(ofSize: 11, weight: label === filterCount ? .semibold : .regular)
            label.textColor = label === filterCount ? Chrome.Palette.overMedia.text : Chrome.Palette.overMedia.secondaryText
            label.lineBreakMode = .byTruncatingTail
            label.shadow = shadow
            label.translatesAutoresizingMaskIntoConstraints = false
            label.isHidden = true
            addSubview(label)
        }
        clearButton.controlSize = .small
        clearButton.toolTip = "Clear playlist filter"
        clearButton.setAccessibilityLabel("Clear playlist filter")
        clearButton.translatesAutoresizingMaskIntoConstraints = false
        clearButton.isHidden = true
        addSubview(clearButton)
        NSLayoutConstraint.activate([
            filterCount.topAnchor.constraint(equalTo: topAnchor, constant: PluginPanel.topInset + filterVerticalPadding),
            filterCount.leadingAnchor.constraint(equalTo: leadingAnchor, constant: nameInset),
            filterCount.trailingAnchor.constraint(lessThanOrEqualTo: clearButton.leadingAnchor, constant: -8),
            filterCount.heightAnchor.constraint(equalToConstant: filterCountHeight),
            clearButton.centerYAnchor.constraint(equalTo: filterCount.centerYAnchor),
            clearButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -nameInset),
            filterNavigation.topAnchor.constraint(equalTo: filterCount.bottomAnchor),
            filterNavigation.leadingAnchor.constraint(equalTo: filterCount.leadingAnchor),
            filterNavigation.trailingAnchor.constraint(lessThanOrEqualTo: clearButton.trailingAnchor),
            filterNavigation.heightAnchor.constraint(equalToConstant: filterDetailHeight),
            filterCurrent.topAnchor.constraint(equalTo: filterNavigation.bottomAnchor),
            filterCurrent.leadingAnchor.constraint(equalTo: filterCount.leadingAnchor),
            filterCurrent.trailingAnchor.constraint(lessThanOrEqualTo: clearButton.trailingAnchor),
            filterCurrent.heightAnchor.constraint(equalToConstant: filterDetailHeight),
        ])
    }

    /// The strip instead of the table, or back.
    private func applyMode() {
        if mode == .strip, strip == nil {
            let strip = PlaylistStripView()
            strip.returnDelay = stripReturn
            strip.onSelect = { [weak self] row in self?.activate(row) }
            strip.isEditingFilter = { [weak self] in self?.isEditingFilter == true }
            strip.translatesAutoresizingMaskIntoConstraints = false
            addSubview(strip, positioned: .below, relativeTo: filterCount)
            NSLayoutConstraint.activate([
                strip.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
                strip.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
                strip.topAnchor.constraint(equalTo: scroll.topAnchor), strip.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
            ])
            self.strip = strip
        }
        strip?.isHidden = mode != .strip
        scroll.isHidden = mode == .strip
        if mode == .strip { strip?.update(rows: latest, current: current) } else { updateTable() }
    }

    /// Whether the filter field has the keyboard (the panel stays while it does).
    var isEditingFilter: Bool { editingFilter?() ?? false }

    func beginFilter() {
        onBeginFilter?()
        if mode == .list { updateTable() }
        strip?.filterEdited()
    }

    @objc private func clearFilter() {
        if isEditingFilter, let editor = window?.firstResponder as? NSTextView, editor.isFieldEditor {
            let range = NSRange(location: 0, length: (editor.string as NSString).length)
            editor.insertText("", replacementRange: range)
        }
        if !filterText.isEmpty { filterEdited("") }
    }

    func handleFilterEscape(_ event: NSEvent) -> Bool {
        guard event.keyCode == 53,
              event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
              isEditingFilter, let editor = window?.firstResponder as? NSTextView,
              editor.isFieldEditor, !editor.hasMarkedText() else { return false }
        if !filterText.isEmpty { clearFilter() }
        onDismissFilter?()
        return true
    }

    private func activate(_ row: Int) {
        guard latest.indices.contains(row) else { return }
        if row == current { onConfirmCurrent?(); return }
        if let omittedCurrent, row >= omittedCurrent { onSelect?(row + 1) }
        else { onSelect?(row) }
    }

    private func setListBrowse(_ row: Int?) {
        let previous = listBrowse
        listBrowse = row
        for index in [previous, row].compactMap({ $0 }) where rows.indices.contains(index) {
            (table.rowView(atRow: index, makeIfNecessary: false) as? StripedRowView)?.isBrowsed = index == row
        }
        if let row { table.scrollRowToVisible(row) }
    }

    /// Filter and playlist options share the same space in folder playlists and page queues.
    var tools: [SlotTool] {
        let query = filterQuery
        let tip = query.isEmpty ? (listName.map { "Filter \($0) (⌘F)" } ?? "Filter (⌘F)") : "Filter: \(query)"
        return [
            SlotTool(id: "filter", symbol: "magnifyingglass", accent: !query.isEmpty, tip: tip,
                     action: { [weak self] in self?.beginFilter() }),
            SlotTool(id: "playlist-options", symbol: "slider.horizontal.3",
                     tip: sort.map { "Playlist View · Order: \(Self.title($0))" } ?? "Playlist View",
                     menu: { [weak self] in self?.optionsMenu() ?? NSMenu() }),
        ]
    }

    private func optionsMenu() -> NSMenu {
        let menu = NSMenu()
        for view in PlaylistView.allCases {
            let item = menu.addItem(withTitle: view == .list ? "List" : "Strip",
                                    action: #selector(modePicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = view.rawValue
            item.state = view == mode ? .on : .off
        }
        guard let sort else { return menu }
        menu.addItem(.separator())
        for key in PlaylistSort.allCases {
            let chosen = key.rawValue == sort.key.rawValue
            let item = menu.addItem(withTitle: chosen ? Self.title(sort) : key.shortTitle,
                                    action: #selector(sortPicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = key.rawValue
            item.state = chosen ? .on : .off
        }
        return menu
    }

    @objc private func modePicked(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String, let view = PlaylistView(rawValue: raw), view != mode else { return }
        onMode?(view)
    }

    /// A folder: its order (Home's too) can be picked; the chosen field shows its direction, picking it again turns it.
    func showSort(_ sort: BrowserSort) {
        self.sort = sort
        listName = nil
        onToolsChanged?()
    }

    private static func title(_ sort: BrowserSort) -> String {
        switch sort.key {
        case .name: sort.ascending ? "Name" : "Name Z–A"
        case .date: sort.ascending ? "Oldest" : "Newest"
        case .size: sort.ascending ? "Smallest" : "Largest"
        }
    }

    /// A page's list: kept in the page's order; `name` (if the page gave one) shows in the filter's tip.
    func showList(name: String?) {
        sort = nil
        listName = name
        onToolsChanged?()
    }

    /// The capsule's field changed.
    func filterEdited(_ text: String) {
        let wasActive = !filterQuery.isEmpty
        setListBrowse(nil)
        filterText = text
        onFilter?(text)
        strip?.filterEdited()
        if wasActive != !filterQuery.isEmpty { onToolsChanged?() }
    }

    /// The capsule's field closed without the user's Esc (a tab switch, a hide, its keys gone elsewhere).
    func filterClosed() {
        setListBrowse(nil)
        strip?.filterEdited()
        onToolsChanged?()
    }

    /// The capsule's field closed by the user's Esc: the keys go back to the player.
    func filterEnded() {
        setListBrowse(nil)
        strip?.filterEdited()
        onToolsChanged?()
        onEndFilter?()
    }

    @objc private func sortPicked(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String, let sort = PlaylistSort(rawValue: raw) else { return }
        onSort?(sort)
    }

    /// Keyboard browsing keeps playback on its current row until Return.
    func filterCommand(_ selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            if let row = mode == .strip ? strip?.browsedRow : listBrowse { activate(row) }
            return true
        case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveDown(_:)):
            let delta = selector == #selector(NSResponder.moveUp(_:)) ? -1 : 1
            if mode == .strip { strip?.step(by: delta) }
            else if !rows.isEmpty { setListBrowse(min(rows.count - 1, max(0, (listBrowse ?? 0) + delta))) }
            return true
        case #selector(NSResponder.scrollPageUp(_:)) where mode == .strip,
             #selector(NSResponder.pageUp(_:)) where mode == .strip:
            strip.map { $0.step(by: -$0.pageRows) }
            return true
        case #selector(NSResponder.scrollPageDown(_:)) where mode == .strip,
             #selector(NSResponder.pageDown(_:)) where mode == .strip:
            strip.map { $0.step(by: $0.pageRows) }
            return true
        default:
            return false
        }
    }

    /// `current`: the row of the item playing; -1 when it is not shown.
    func update(rows: [PlaylistRow], current: Int, totalCount: Int) {
        // Navigation keeps the playing item as an anchor even when its name fails the filter.
        // Hide that one extra item in the search results and translate clicks back to navigation indices.
        let query = filterQuery
        omittedCurrent = !query.isEmpty && rows.indices.contains(current)
            && !rows[current].title.localizedStandardContains(query) ? current : nil
        var rows = rows
        if let omittedCurrent { rows.remove(at: omittedCurrent) }
        let oldCurrent = self.current
        self.current = omittedCurrent == nil ? current : -1
        if listBrowse != nil && (oldCurrent != self.current || rows != latest) { setListBrowse(nil) }
        latest = rows
        updateFilterStatus(matchCount: rows.count, totalCount: totalCount, active: !query.isEmpty)
        emptyMessage.isHidden = !rows.isEmpty
        if rows.isEmpty {
            let message = query.isEmpty
                ? "No videos in the playlist" : "No videos match “\(filterText)”"
            if emptyMessage.stringValue != message {
                emptyMessage.stringValue = message
                emptyMessage.toolTip = message
            }
        }
        // Only the one shown is kept up to date; the other catches up when it is shown (`applyMode`).
        if mode == .strip {
            strip?.update(rows: rows, current: self.current)
        } else {
            updateTable()
        }
    }

    private func updateFilterStatus(matchCount: Int, totalCount: Int, active: Bool) {
        let currentOutsideResults = active && omittedCurrent != nil
        filterCount.isHidden = !active
        filterNavigation.isHidden = !active
        filterCurrent.isHidden = !currentOutsideResults
        clearButton.isHidden = !active
        if active {
            let count = matchCount == 1 ? "1 match of \(totalCount)" : "\(matchCount) matches of \(totalCount)"
            let navigation = sort == nil ? "Previous/Next follow queue order" : "Previous/Next follow matches"
            if filterCount.stringValue != count { filterCount.stringValue = count }
            if filterNavigation.stringValue != navigation { filterNavigation.stringValue = navigation }
        }
        let headerHeight = 2 * filterVerticalPadding + filterCountHeight + filterDetailHeight
            + (currentOutsideResults ? filterDetailHeight : 0)
        let contentOffset = active ? PluginPanel.topInset + headerHeight : 0
        if contentTop.constant != contentOffset {
            contentTop.constant = contentOffset
            emptyTop.constant = active ? contentOffset + 4 : PluginPanel.topInset + 16
            scroll.contentInsets = NSEdgeInsets(top: active ? 0 : PluginPanel.topInset, left: 0, bottom: 0, right: 0)
        }
    }

    private func updateTable() {
        let rows = latest
        updating = true
        defer { updating = false }
        if rows != self.rows {   // unchanged list: only move the selection, no reload inside the table's own callback
            self.rows = rows
            table.reloadData()
        }
        if rows.indices.contains(current) { table.selectRowIndexes([current], byExtendingSelection: false) }
        else { table.deselectAll(nil) }
        if isEditingFilter && !rows.isEmpty {
            setListBrowse(listBrowse ?? (rows.indices.contains(current) ? current : 0))
        } else if rows.indices.contains(current) { table.scrollRowToVisible(current) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("cell")
        let cell = (tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView) ?? {
            let cell = NSTableCellView()
            cell.identifier = id
            let field = NSTextField(labelWithString: "")
            field.lineBreakMode = .byTruncatingMiddle
            field.textColor = Chrome.Palette.overMedia.text
            field.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(field)
            cell.textField = field
            let baseline = field.firstBaselineAnchor.constraint(equalTo: cell.centerYAnchor)
            baseline.identifier = "baseline"
            let leading = field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: nameInset)
            leading.identifier = "leading"
            NSLayoutConstraint.activate([
                leading,
                field.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -8),
                baseline,
            ])
            return cell
        }()
        let font = NSFont.systemFont(ofSize: fontSize)
        cell.textField?.font = font
        // Optical centring: the middle of the capitals on the row's middle (centring the field would count the
        // room for descenders and sit the names low).
        cell.constraints.first { $0.identifier == "baseline" }?.constant = (font.capHeight / 2).rounded()
        cell.constraints.first { $0.identifier == "leading" }?.constant = nameInset
        cell.textField?.stringValue = rows[row].title
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let id = NSUserInterfaceItemIdentifier("row")
        let view = (tableView.makeView(withIdentifier: id, owner: self) as? StripedRowView) ?? StripedRowView()
        view.identifier = id
        view.isBrowsed = row == listBrowse
        view.isOdd = row % 2 == 1
        return view
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !updating, rows.indices.contains(table.selectedRow) else { return }
        activate(table.selectedRow)
    }
}

/// A playlist row: every other one slightly lighter, so long lists are easy to follow across.
private final class StripedRowView: NSTableRowView {
    var isOdd = false { didSet { needsDisplay = true } }

    var isBrowsed = false { didSet { if oldValue != isBrowsed { needsDisplay = true } } }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard isBrowsed else { return }
        NSColor.controlAccentColor.setStroke()
        let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 1), xRadius: 4, yRadius: 4)
        ring.lineWidth = 2
        ring.stroke()
    }

    override func drawBackground(in dirtyRect: NSRect) {
        guard isOdd else { return }
        NSColor(white: 1, alpha: 0.05).setFill()
        bounds.fill()
    }
}
