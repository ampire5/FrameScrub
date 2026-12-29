import MouseContract
import AppKit
import FrameScrubCore
import SettingsKit
import SwiftUI

extension SettingsPanel {
    /// The `haptic-*` patterns as framescrub.conf spells them: none, every pattern, then every pattern at the strong
    /// strength.
    static let hapticChoices: [(word: String, title: String)] = {
        let plain = PointerHapticPattern.all.map { (word: $0.configName, title: $0.name.prefix(1).uppercased() + $0.name.dropFirst()) }
        return [(word: "none", title: "None")] + plain + plain.map { (word: $0.word + " strong", title: $0.title + ", strong") }
    }()

    /// What each `haptic-*` key plays on, in `HapticEvent` order.
    private static let hapticRows: [(event: HapticEvent, title: String, text: String)] = [
        (.step, "Step", "A step of the speed, the volume or the auto colour strength; a ±10 s jump from the mouse."),
        (.detent, "Detent", "The speed landing on or passing 1×; the auto colour strength on 25, 50 or 75 %."),
        (.limit, "Limit", "A setting stepped against an end of its range; a mark edge dragged to its bound."),
        (.longArmed, "Long press armed", "A button with chords held to Long press: let go now for its long action."),
        (.toggle, "Switch", "A key or button switched something (not play / pause)."),
        (.end, "First or last", "The first or last frame pushed against, or the first or last video of the folder."),
        (.keyframe, "Keyframe", "A plain wheel scrub passing a keyframe."),
        (.mark, "Mark", "A plain wheel scrub passing a mark's start or end, A or B."),
        (.done, "Done", "A frame or a clip written to disk."),
        (.error, "Error", "A command refused, or a write failed."),
    ]

    /// Mouse & Trackpad: the button profile, the MX Master's haptics and buttons, and the gesture table.
    static var mouse: SettingsPage {
        let defaults = Config()
        let haptics: [SettingsRow] = hapticRows.map { row in
            let key = row.event.configKey
            let word = defaults.text(forKey: key) ?? "none"
            let title = hapticChoices.first { $0.word == word }?.title ?? word
            return .choice(key, row.title, hapticChoices, description: row.text + " Default \(title).")
        }
        return SettingsPage("mouse", "Mouse & Trackpad", symbol: "computermouse", sections: [
            SettingsSection("Buttons", [
                SettingsCard([
                    .choice("mouse-profile", "Profile", MouseProfile.allCases.map { ($0.rawValue, $0.title) },
                            symbol: "button.programmable",
                            description: "Hold SmartShift to switch profiles. Default Viewing."),
                    .custom("Side button actions", searchTexts: {
                        guard let actions = bindingSource?.sideButtonActions else { return [] }
                        return ["Back", actions.back, "Forward", actions.forward]
                    }) {
                        if let source = bindingSource { SideButtonSummary(source: source) }
                    },
                ]),
                SettingsCard([
                    .number("mouse-long-press", "Long press", unit: "ms", step: 50, symbol: "hand.tap",
                            description: "A press held this long is a long one. 150–2000, default 400."),
                ]),
            ]),
            SettingsSection("Haptics", rows: [
                .toggle("mouse-haptics", "MX Master haptics", symbol: "waveform",
                        description: "The MX Master 4's vibration, through the Bolt receiver, without Logi Options+. "
                            + "A pattern per event, or None. Default on.",
                        nested: haptics + [
                            .number("haptic-strong-strength", "Strong strength", step: 5,
                                    description: "For the patterns marked strong. 0–100, default 80."),
                        ]),
            ]),
            SettingsSection("MX Master", rows: [
                .button("MouseService", "Open", symbol: "computermouse",
                        description: "Logitech buttons, haptics and Precision Scroll come from MouseService; without it "
                            + "the mouse works as an ordinary one. Haptic strength and panel force are set there.") {
                    if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "local.mouseservice") {
                        NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
                    }
                },
                .choice("mx-side-buttons", "Back / forward", [
                    (word: "watch", title: "Watch"), (word: "take", title: "Take"), (word: "system", title: "System only"),
                ], symbol: "arrow.left.arrow.right.circle",
                description: "Watch: listen to the mouse, so Mac Mouse Fix and the system keep Back / Forward; Take: "
                    + "they are FrameScrub's alone while it is in front; System only: no HID++, the buttons come "
                    + "through macOS as usual. Default Watch."),
            ]),
            SettingsSection("Gestures", rows: [gestureTable]),
        ])
    }

    /// The gesture table's model, made on the first `show` over the context's bindings.
    static var gestureModel: GestureTableModel?

    /// The wheel, trackpad and pinch pairs: one row per device, axis and modifiers.
    static var gestureTable: SettingsRow {
        .custom("Gestures", searchTexts: { context.map { GestureTableModel.searchTexts($0.inputPreferences.bindings) } ?? [] }) {
            if let gestureModel { GestureTableView(model: gestureModel) }
        }
    }
}

private struct SideButtonSummary: View {
    @ObservedObject var source: InputBindingSource

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
            GridRow {
                Text("Back").foregroundStyle(.secondary)
                Text(source.sideButtonActions.back)
            }
            .accessibilityElement(children: .combine)
            GridRow {
                Text("Forward").foregroundStyle(.secondary)
                Text(source.sideButtonActions.forward)
            }
            .accessibilityElement(children: .combine)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 36)
        .padding(.trailing, 12)
        .padding(.vertical, 8)
    }
}
