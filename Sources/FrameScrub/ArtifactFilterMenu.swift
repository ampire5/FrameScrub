import AppKit
import FrameScrubCore
import FrameScrubSettings

extension ArtifactFilterSwitch {
    var scopeDescription: String {
        switch self {
        case .inherited: "Uses the default"
        case .videoOverride: "Uses this video’s setting"
        case .currentOpen: "Applies while this video is open"
        }
    }

    var menuTitle: String { "Enable Filters for This Video (\(scopeDescription))" }
    var defaultActionTitle: String { isEnabled ? "Use On as Filter Default" : "Use Off as Filter Default" }
}

/// Menu target retained by the root item; no second settings store or polling.
final class ArtifactFilterMenu: NSObject, NSMenuItemValidation {
    private let preferences: () -> PreferencesStore?
    private let currentSwitch: () -> ArtifactFilterSwitch?
    private let toggleCurrent: () -> Void
    private let onError: (String) -> Void
    private init(preferences: @escaping () -> PreferencesStore?, currentSwitch: @escaping () -> ArtifactFilterSwitch?,
                 toggleCurrent: @escaping () -> Void, onError: @escaping (String) -> Void) {
        self.preferences = preferences
        self.currentSwitch = currentSwitch
        self.toggleCurrent = toggleCurrent
        self.onError = onError
    }
    static func make(preferences: @escaping () -> PreferencesStore?, currentSwitch: @escaping () -> ArtifactFilterSwitch?,
                     toggleCurrent: @escaping () -> Void, onError: @escaping (String) -> Void) -> NSMenuItem {
        let owner = ArtifactFilterMenu(preferences: preferences, currentSwitch: currentSwitch,
                                       toggleCurrent: toggleCurrent, onError: onError)
        let root = NSMenuItem(title: "Experimental Filters (SDR)", action: nil, keyEquivalent: "")
        root.representedObject = owner
        let menu = NSMenu(title: root.title)
        func add(_ title: String, _ action: Selector, _ tag: Int = 0, key: String = "") {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = owner; item.tag = tag
            if !key.isEmpty { item.keyEquivalentModifierMask = [.command, .option] }
            menu.addItem(item)
        }
        add("Enable Filters for This Video", #selector(toggleEnabled), key: "b")
        menu.addItem(.sectionHeader(title: "Parameters for All Videos"))
        for (index, mode) in ArtifactFilterSettings.Comparison.allCases.enumerated() {
            add("Compare · \(mode.title)", #selector(setComparison(_:)), index)
        }
        menu.addItem(.separator())
        for (index, mode) in ArtifactFilterSettings.Antiring.allCases.enumerated() {
            add("Edge cleanup · \(mode.title)", #selector(setAntiring(_:)), index)
        }
        menu.addItem(.separator())
        for (index, mode) in ArtifactFilterSettings.Deband.allCases.enumerated() {
            add("Deband · \(mode.title)", #selector(setDeband(_:)), index)
        }
        menu.addItem(.separator())
        for (index, mode) in ArtifactFilterSettings.Chroma.allCases.enumerated() {
            add("Colour filter · \(mode.title)", #selector(setChroma(_:)), index)
        }
        menu.addItem(.separator())
        for (index, mode) in ArtifactFilterSettings.Grain.allCases.enumerated() {
            add("Grain style · \(mode.title)", #selector(setGrain(_:)), index)
        }
        menu.addItem(.separator())
        for (i,title) in ["Preset: Smooth Gradients", "Preset: Combined Mild", "Preset: Adaptive Gradients", "Preset: Directional Cleanup", "Preset: Reference Deband", "Preset: Adaptive Window", "Preset: Fine Grain Only", "Preset: Cleanup + Fine Grain", "Reset All Experimental Filters", "Preset: Cleanup + AV1-style Grain", "Preset: Cleanup + Particle Grain"].enumerated() { add(title, #selector(preset(_:)), i) }
        root.submenu = menu; return root
    }
    private func update(_ keys: [String], _ edit: (inout ArtifactFilterSettings) -> Void) {
        guard let preferences = preferences() else { return }
        do { try preferences.update(keys) { edit(&$0.artifactFilters) } }
        catch { onError("Cannot save filter settings: \(error)") }
    }
    @objc private func toggleEnabled() { toggleCurrent() }
    @objc private func setComparison(_ sender: NSMenuItem) {
        update(["artifact-compare"]) { $0.comparison = ArtifactFilterSettings.Comparison.allCases[sender.tag] }
    }
    @objc private func setAntiring(_ sender: NSMenuItem) { update(["artifact-antiring"]) { $0.antiring = ArtifactFilterSettings.Antiring.allCases[sender.tag] } }
    @objc private func setDeband(_ sender: NSMenuItem) { update(["artifact-deband"]) { $0.deband = ArtifactFilterSettings.Deband.allCases[sender.tag] } }
    @objc private func setGrain(_ sender: NSMenuItem) { update(["artifact-grain"]) { $0.grain = ArtifactFilterSettings.Grain.allCases[sender.tag] } }
    @objc private func setChroma(_ sender: NSMenuItem) { update(["artifact-chroma"]) { $0.chroma = ArtifactFilterSettings.Chroma.allCases[sender.tag] } }
    @objc private func preset(_ sender: NSMenuItem) {
        update(["artifact-grain", "artifact-grain-amount", "artifact-grain-size", "artifact-grain-base", "artifact-grain-adaptation", "artifact-enabled", "artifact-antiring", "artifact-deband", "artifact-chroma", "artifact-strength", "artifact-antiring-strength", "artifact-deband-strength", "artifact-deband-threshold", "artifact-deband-radius", "artifact-deband-iterations", "artifact-texture-protection", "artifact-chroma-strength", "artifact-dither", "artifact-compare"]) {
            $0 = ArtifactFilterSettings()
            switch sender.tag {
            case 0: $0.deband = .single
            case 1: $0.deband = .single; $0.debandStrength = 0.3
            case 2: $0.deband = .adaptive
            case 3: $0.antiring = .directional
            case 4: $0 = .referencePreset
            case 5: $0.deband = .window
            case 6: $0.grain = .fine; $0.grainAmount = 1; $0.grainSize = 1.25; $0.grainBase = 0.4
            case 7:
                $0.deband = .window
                $0.grain = .fine; $0.grainAmount = 1; $0.grainSize = 1.25; $0.grainBase = 0.4
            case 9: $0 = .texturedCleanup(grain: .av1)
            case 10: $0 = .texturedCleanup(grain: .particles)
            default: break
            }
        }
    }
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let preferences = preferences() else { return false }
        let s = preferences.config.artifactFilters
        switch item.action {
        case #selector(toggleEnabled):
            let current = currentSwitch()
            item.title = current?.menuTitle ?? "Enable Filters for This Video"
            item.state = current?.isEnabled == true ? .on : .off
            return current != nil
        case #selector(setComparison(_:)): item.state = s.comparison == ArtifactFilterSettings.Comparison.allCases[item.tag] ? .on : .off
        case #selector(setAntiring(_:)): item.state = s.antiring == ArtifactFilterSettings.Antiring.allCases[item.tag] ? .on : .off
        case #selector(setDeband(_:)): item.state = s.deband == ArtifactFilterSettings.Deband.allCases[item.tag] ? .on : .off
        case #selector(setGrain(_:)): item.state = s.grain == ArtifactFilterSettings.Grain.allCases[item.tag] ? .on : .off
        case #selector(setChroma(_:)): item.state = s.chroma == ArtifactFilterSettings.Chroma.allCases[item.tag] ? .on : .off
        default: break
        }
        return true
    }
}
