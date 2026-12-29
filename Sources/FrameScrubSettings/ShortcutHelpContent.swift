import FrameScrubCore
import SettingsKit

/// Supplies FrameScrub's live bindings and its fixed video gestures to the shared HUD.
public enum ShortcutHelpContent {
    public static func sheet(
        for map: InputMap, pluginActions: [PluginAction], menuRows: [(input: String, title: String)]
    ) -> CheatSheetView.Sheet {
        typealias Section = CheatSheetView.Sheet.Section
        let sections = KeyHelp.sections(for: map, plugin: pluginActions, keyLimit: .max)
        func bindings(_ groups: [KeyHelp.Section]) -> [Section] {
            groups.compactMap { group in
                guard let entries = sections.first(where: { $0.section == group })?.entries else { return nil }
                return Section(title: group.title, rows: entries.map { ($0.keys.joined(separator: "  "), $0.action) })
            }
        }
        return CheatSheetView.Sheet(columns: [
            bindings([.playback, .frames, .navigation, .audio]),
            bindings([.picture, .saving, .plugin]),
            bindings([.window]) + [
                Section(title: "Menu Shortcuts", rows: menuRows.map { ($0.input, $0.title) }),
                Section(title: "Mouse & Trackpad", rows: fixedGestures),
                Section(title: "Highlights", rows: [
                    ("Space or right-click", "Cycle contact sheet preview modes"),
                    ("1 / 2 / 3", "Stills / animate under pointer / animate all"),
                    ("D or TB900 upper left", "Toggle dense stills and the regular grid"),
                    ("R", "Restart moving previews"),
                    ("Option-scroll or pinch", "Zoom the contact sheet"),
                    ("Return", "Open the grid picture or watch from the review"),
                    ("Esc", "Return to the entry frame"),
                ]),
            ],
        ])
    }

    // Scrolls, pinches and mouse clicks that use InputMap are already shown with their effective actions.
    private static let fixedGestures: [(keys: String, title: String)] = [
        ("Hold a trackpad click and swipe with three fingers", "Swipe left for the next video, right for the previous one"),
        ("Two-finger double tap", "Toggle Fit / 100% in 2D or standard / close view in VR"),
        ("Three-finger double tap", "Enter or leave full screen"),
        ("Force Click", "Show or hide video information"),
        ("Drag the picture", "Look around in VR. Pan or move the window in 2D"),
        ("⌥ + drag left / right in VR", "Tilt the horizon"),
        ("⇧ + drag up / down in VR", "Raise / lower the viewer"),
        ("Right-button drag up / down", "Zoom at the press point in 2D or the center in VR"),
    ]
}
