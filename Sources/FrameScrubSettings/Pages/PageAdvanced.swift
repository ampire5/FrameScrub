import AppKit
import FrameScrubCore
import SettingsKit

extension SettingsPanel {
    /// The plugin pages' permission to open local videos, and the files behind this window.
    static var advanced: SettingsPage {
        let tools: [SettingsRow] = [
            .toggle("cut-editor", "Enable the virtual cut editor", symbol: "scissors",
                    description: "Existing cuts still play when editing is off. Default on."),
            .toggle("export-tools", "Clip and frame range export", symbol: "square.and.arrow.up",
                    description: "Save clips and export a range of frames. Single-frame capture stays available. Default on."),
            .toggle("mark-editing", "Clip mark editing", symbol: "pencil",
                    description: "Edit clip boundaries. Existing marks and A–B playback stay available. Default on."),
            .toggle("subject-focus", "Subject Focus", symbol: "person.crop.rectangle",
                    description: "Load segmentation tools when you use the effect. Default on."),
            .toggle("external-catalogs", "Virtual cut catalogs", symbol: "rectangle.stack",
                    description: "Show catalogs supplied by web plugins. Other plugin actions stay available. Default on."),
            .toggle("stash-library", "Stash library browser", symbol: "books.vertical",
                    description: "Show the configured library in File View. Direct scene links stay available. Default on."),
        ].filter { !FrameScrubSettingsStore.omittedFeatures.contains($0.key ?? "") }
        let sections = tools.isEmpty ? [] : [SettingsSection("Built-in tools", rows: tools)]
        return SettingsPage("advanced", "Advanced", symbol: "wrench.and.screwdriver", sections: sections + [
            SettingsSection("Plugins", rows: [
                .choice("plugin-startup", "Load plugin pages", [
                    ("background", "In the background"), ("on-demand", "On demand"), ("disabled", "Disabled"),
                ], description: "Background (default) makes shortcuts and catalogs available at launch. On demand waits for the "
                    + "first reveal and keeps opened pages running. Disabled closes plugin pages and keeps your tabs."),
                .text("plugin-open-allowed", "Pages that may open local videos", placeholder: "http://localhost:8080",
                      symbol: "puzzlepiece.extension",
                      description: "Origins (http://host:port, comma-separated) whose plugin pages may open videos on "
                        + "this Mac. Default empty: none."),
            ]),
            SettingsSection("Files", rows: [
                .button("Settings file", "Show in Finder", symbol: "doc.text",
                        description: "framescrub.conf: every setting of this window, with your comments.") {
                    reveal(Config.fileURL)
                },
                .button("Key bindings file", "Show in Finder", symbol: "keyboard",
                        description: "input.conf and the profiles' input-viewing.conf and input-editing.conf.") {
                    reveal(Config.directory.appendingPathComponent("input.conf"))
                },
            ]),
        ])
    }

    /// Selects `url` in Finder, or opens its folder when the file is not there yet.
    private static func reveal(_ url: URL) {
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.open(url.deletingLastPathComponent())
        }
    }
}
