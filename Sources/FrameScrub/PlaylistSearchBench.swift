import AppKit
import FrameScrubCore
import SlotChrome

/// Exercises the same capsule field, delegate commands and Clear Filter button as the playlist slot.
@MainActor enum PlaylistSearchBench {
    static func run() -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 480),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let panel = PlaylistPanelView()
        let capsule = SlotCapsuleView(edge: .right)
        window.contentView = panel
        capsule.frame = NSRect(x: 8, y: 432, width: 224, height: 40)
        panel.addSubview(capsule)
        capsule.setVisible(true, animated: false)
        window.makeKeyAndOrderFront(nil)
        let rows = ["Match A", "Current", "Match B"].map { PlaylistRow(title: $0) }
        var opened: [Int] = []
        var confirmations = 0
        var escaped = 0
        panel.onSelect = { opened.append($0) }
        panel.onConfirmCurrent = { confirmations += 1 }
        let player = SearchFocusReceiver()
        panel.addSubview(player)
        panel.onEndFilter = {
            escaped += 1
            window.makeFirstResponder(player)
        }
        panel.onDismissFilter = { capsule.endFilter() }
        panel.onBeginFilter = { capsule.beginFilter(text: panel.filterText) }
        panel.editingFilter = { capsule.isEditingFilter }
        panel.onFilter = { text in
            let query = text.trimmingCharacters(in: .whitespaces)
            let shown = rows.filter { $0 == rows[1] || query.isEmpty || $0.title.localizedStandardContains(query) }
            panel.update(rows: shown, current: shown.firstIndex(of: rows[1])!, totalCount: rows.count)
        }
        capsule.onFilterText = { panel.filterEdited($0) }
        capsule.onFilterCommand = { panel.filterCommand($0) }
        capsule.onFilterEnd = { panel.filterEnded() }
        capsule.onFilterClosed = { panel.filterClosed() }
        func visibleLabel(_ text: String) -> NSTextField? {
            panel.subviews.compactMap { $0 as? NSTextField }.first { !$0.isHidden && $0.stringValue == text }
        }
        panel.showSort(.standard)
        for mode in PlaylistView.allCases {
            opened = []
            panel.mode = mode
            panel.update(rows: rows, current: 1, totalCount: rows.count)
            panel.beginFilter()
            let field = capsule.subviews.compactMap { $0 as? NSSearchField }.first!
            func edit(_ text: String) {
                let editor = field.currentEditor() as! NSTextView
                editor.insertText(text, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
                precondition(panel.filterText == text)
            }
            func key(_ selector: Selector) {
                precondition(capsule.control(field, textView: field.currentEditor() as! NSTextView, doCommandBy: selector))
            }
            edit("Match")
            let labels = ["2 matches of 3", "Current video outside results", "Previous/Next follow matches"]
                .compactMap { visibleLabel($0) }
            precondition(labels.count == 3)
            let button = panel.subviews.compactMap { $0 as? NSButton }.first { $0.title == "Clear" }!
            precondition(!button.isHidden)
            panel.layoutSubtreeIfNeeded()
            precondition(panel.bounds.contains(button.frame) && button.frame.width > 0)
            precondition(labels.allSatisfy { panel.bounds.contains($0.frame) && $0.frame.width >= $0.intrinsicContentSize.width })
            key(#selector(NSResponder.moveDown(_:)))
            key(#selector(NSResponder.moveUp(_:)))
            key(#selector(NSResponder.moveDown(_:)))
            precondition(opened.isEmpty)
            key(#selector(NSResponder.insertNewline(_:)))
            precondition(opened == [2])
            edit("no such title")
            precondition(visibleLabel("No videos match “no such title”") != nil && !button.isHidden)
            precondition(visibleLabel("0 matches of 3") != nil)
            key(#selector(NSResponder.insertNewline(_:)))
            precondition(opened == [2])
            button.performClick(nil)
            precondition(panel.filterText.isEmpty && field.stringValue.isEmpty && button.isHidden)
            precondition(visibleLabel("No videos match “no such title”") == nil)
            let before = confirmations
            key(#selector(NSResponder.insertNewline(_:)))
            precondition(confirmations == before + 1 && opened == [2], "\(mode) confirmed \(confirmations) vs \(before), opened \(opened), editing \(capsule.isEditingFilter)")
            edit(" ")
            precondition(button.isHidden)
            edit("t")
            precondition(visibleLabel("3 matches of 3") != nil && !button.isHidden)
            panel.showList(name: "Queue")
            edit("Current")
            precondition(visibleLabel("1 match of 3") != nil)
            precondition(visibleLabel("Current video outside results") == nil)
            precondition(visibleLabel("Previous/Next follow queue order") != nil)
            precondition(window.makeFirstResponder(player) && !capsule.isEditingFilter)
            precondition(visibleLabel("1 match of 3") != nil && !button.isHidden)
            button.performClick(nil)
            precondition(panel.filterText.isEmpty && button.isHidden)
            panel.showSort(.standard)
            panel.beginFilter()
            edit("Match")
            let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                          windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
                                          charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
            let beforeEscape = escaped
            let editor = field.currentEditor() as! NSTextView
            editor.setMarkedText("あ", selectedRange: NSRange(location: 1, length: 0),
                                 replacementRange: NSRange(location: NSNotFound, length: 0))
            precondition(!panel.handleFilterEscape(escape) && capsule.isEditingFilter)
            editor.unmarkText()
            precondition(panel.handleFilterEscape(escape))
            precondition(panel.filterText.isEmpty && escaped == beforeEscape + 1 && !capsule.isEditingFilter)
            precondition(window.firstResponder === player)
            print("PASS playlist search \(mode.rawValue)")
        }
        exit(0)
    }
}

private final class SearchFocusReceiver: NSView {
    override var acceptsFirstResponder: Bool { true }
}
