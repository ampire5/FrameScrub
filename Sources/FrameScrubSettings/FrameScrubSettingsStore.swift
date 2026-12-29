import MouseContract
import Foundation
import FrameScrubCore
import SettingsKit

/// The settings window's store: a view of `PreferencesStore`, which stays the only writer of framescrub.conf (in place,
/// only the changed keys). Values are the file's text (`Config.text(forKey:)`); a write goes through
/// `PreferencesStore.update`. Every change the preferences hear — the window's own writes, a menu, the export sheet, an
/// edit of the file read back by `reload()` — is announced with `.settingsStoreDidChange` for the keys it changed only.
@MainActor
public final class FrameScrubSettingsStore: SettingsStore {
    /// `Config.keys` the window does not show: Home's open tab is state, the slots are set by View › Slots.
    /// The mini filmstrip dimensions are set in the Filmstrip popover.
    // The editing controller is an opt-in event-input trial configured in framescrub.conf pending real-device calibration.
    nonisolated static let omittedFeatures: Set<String> = {
        var keys: Set<String> = []
#if FRAMESCRUB_NO_CUT_EDITOR
        keys.insert("cut-editor")
#endif
#if FRAMESCRUB_NO_EXPORT_TOOLS
        keys.insert("export-tools")
#endif
#if FRAMESCRUB_NO_MARK_EDITING
        keys.insert("mark-editing")
#endif
#if FRAMESCRUB_NO_SUBJECT_FOCUS
        keys.insert("subject-focus")
#endif
#if FRAMESCRUB_NO_EXTERNAL_CATALOGS
        keys.insert("external-catalogs")
#endif
#if FRAMESCRUB_NO_STASH_LIBRARY
        keys.insert("stash-library")
#endif
        return keys
    }()
    public nonisolated static let excludedKeys: Set<String> = omittedFeatures.union(["home-tab", "slot-left", "slot-right", "slot-bottom", "artifact-strength",
                                                             LegacyPointingPreferences.editingEnabled, LegacyPointingPreferences.editingFramesPerPulse, LegacyPointingPreferences.editingAcceleration,
                                                             LegacyPointingPreferences.editingAccelerationStart, LegacyPointingPreferences.editingScrollPoints, LegacyPointingPreferences.editingScrollInvert,
                                                             LegacyPointingPreferences.editingModifiersSwap,
                                                             LegacyPointingPreferences.viewingEnabled, LegacyPointingPreferences.viewingMuteDetents, LegacyPointingPreferences.viewingEdgeOffset,
                                                             "navigation-filmstrip-width", "navigation-filmstrip-height"])
    /// The player's wheel mode (free spin or ratchet), a key of the window only: it lives in `UserDefaults`.
    public nonisolated static let wheelFreeSpinKey = "wheel-free-spin"
    /// Its `UserDefaults` key; missing means free spin.
    public nonisolated static let wheelFreeSpinDefaultsKey = "wheelFreeSpin"
    /// The window wrote the wheel mode: the player sets the wheel to it.
    public var onWheelFreeSpinWrite: (() -> Void)?

    public nonisolated static let playbackControlsDefaultsKey = "timeline-controls-always"
    public var onPlaybackControlsWrite: ((Bool) -> Void)?

    public nonisolated static let thumbnailKeys: Set<String> = ["thumbnail-format", "thumbnail-quality", "thumbnail-cache-mib", "thumbnail-poster-size", "thumbnail-recent-size"]
    public nonisolated static let windowKeys = thumbnailKeys.union([wheelFreeSpinKey, playbackControlsDefaultsKey])

    private let preferences: PreferencesStore
    private let defaults: UserDefaults
    private let colorLayers: () -> ColorLayerSnapshot?
    private let clearColor: (String, ColorLayerHit.Level) -> Void
    /// The config as last announced, to tell which keys a change touched.
    private var announced: Config
    private var announcedPlaybackControls: Bool

    /// `colorLayers` is the open video's file and folder values (nil: no video); `clearColor` drops one key of one
    /// level (the player redraws).
    public init(preferences: PreferencesStore, defaults: UserDefaults = .standard,
                colorLayers: @escaping () -> ColorLayerSnapshot? = { nil },
                clearColor: @escaping (String, ColorLayerHit.Level) -> Void = { _, _ in }) {
        self.preferences = preferences
        self.defaults = defaults
        self.colorLayers = colorLayers
        self.clearColor = clearColor
        announced = preferences.config
        announcedPlaybackControls = defaults.bool(forKey: Self.playbackControlsDefaultsKey)
        preferences.addObserver { [weak self] config in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.preferencesDidChange(config) }
            } else {
                DispatchQueue.main.async { self?.preferencesDidChange(config) }
            }
        }
    }

    /// The `Config.keys` whose file text differs between the two configs.
    public static func changedKeys(from old: Config, to new: Config) -> [String] {
        Config.keys.filter { old.text(forKey: $0) != new.text(forKey: $0) }
    }

    private func preferencesDidChange(_ config: Config) {
        let keys = Self.changedKeys(from: announced, to: config)
        announced = config
        announce(keys)
    }

    /// The player switched the wheel mode (SmartShift, the menu): the row follows.
    public func wheelFreeSpinDidChange() {
        announce([Self.wheelFreeSpinKey])
    }

    func playbackControlsDidChange() {
        let shown = defaults.bool(forKey: Self.playbackControlsDefaultsKey)
        guard shown != announcedPlaybackControls else { return }
        announcedPlaybackControls = shown
        announce([Self.playbackControlsDefaultsKey])
    }

    private func announce(_ keys: [String]) {
        guard !keys.isEmpty else { return }
        NotificationCenter.default.post(name: .settingsStoreDidChange, object: self, userInfo: ["keys": keys])
    }

    private var wheelFreeSpin: Bool {
        defaults.object(forKey: Self.wheelFreeSpinDefaultsKey) as? Bool ?? true
    }

    public func value(forKey key: String) -> String? {
        if key == "thumbnail-poster-size" || key == "thumbnail-recent-size" {
            return String(Int(ThumbnailStore.configuredSide(poster: key == "thumbnail-poster-size", defaults: defaults)))
        }
        if key == "thumbnail-format" { return ThumbnailEncoding.configured(defaults).format.rawValue }
        if key == "thumbnail-quality" { return String(Int((ThumbnailEncoding.configured(defaults).quality * 100).rounded())) }
        if key == "thumbnail-cache-mib" { return String(MediaCatalog.configuredImageLimitMiB(defaults)) }
        if key == Self.wheelFreeSpinKey { return wheelFreeSpin ? "yes" : "no" }
        if key == Self.playbackControlsDefaultsKey { return defaults.bool(forKey: key) ? "yes" : "no" }
        return preferences.config.text(forKey: key).map { Self.shown($0, forKey: key) }
    }

    public func defaultValue(forKey key: String) -> String {
        if key == "thumbnail-poster-size" { return "480" }
        if key == "thumbnail-recent-size" { return "1280" }
        if key == "thumbnail-format" { return "jpeg" }
        if key == "thumbnail-quality" { return "80" }
        if key == "thumbnail-cache-mib" { return "256" }
        if key == Self.wheelFreeSpinKey { return "yes" }
        if key == Self.playbackControlsDefaultsKey { return "no" }
        return Config().text(forKey: key).map { Self.shown($0, forKey: key) } ?? ""
    }

    /// `auto-color-filters=none` is the flags row's empty list.
    private static func shown(_ text: String, forKey key: String) -> String {
        key == "auto-color-filters" && text == "none" ? "" : text
    }

    /// The window's empty list of filters as the file writes it.
    private static func written(_ value: String, forKey key: String) -> String {
        key == "auto-color-filters" && value.isEmpty ? "none" : value
    }

    /// A line break would write a second line; anything else is what `Config.set` takes.
    public func validate(_ value: String, forKey key: String) -> String? {
        if key == "thumbnail-poster-size" || key == "thumbnail-recent-size" {
            return Int(value).map { (128...1920).contains($0) } == true ? nil : "128–1920 px"
        }
        if key == "thumbnail-format" { return ThumbnailEncoding.Format(rawValue: value) == nil ? "JPEG, HEIC or AVIF" : nil }
        if key == "thumbnail-quality" { return Int(value).map { (10...100).contains($0) } == true ? nil : "10–100" }
        if key == "thumbnail-cache-mib" { return Int(value).map { (16...65536).contains($0) } == true ? nil : "16–65536 MiB" }
        if key == Self.wheelFreeSpinKey || key == Self.playbackControlsDefaultsKey {
            return ["yes", "no"].contains(value) ? nil : "yes or no"
        }
        var config = preferences.config
        guard value.rangeOfCharacter(from: .newlines) == nil, config.set(key, Self.written(value, forKey: key)) else {
            return "Not a valid value"
        }
        return nil
    }

    /// Throws the write error after the value is applied: the app keeps working with it until it quits.
    public func setValue(_ value: String, forKey key: String) throws {
        if Self.thumbnailKeys.contains(key) {
            guard validate(value, forKey: key) == nil else { return }
            if key == "thumbnail-format" { defaults.set(value, forKey: key) }
            else { defaults.set(Int(value)!, forKey: key) }
            announce([key])
            return
        }
        if key == Self.wheelFreeSpinKey {
            defaults.set(value == "yes", forKey: Self.wheelFreeSpinDefaultsKey)
            announce([key])
            onWheelFreeSpinWrite?()
            return
        }
        if key == Self.playbackControlsDefaultsKey {
            guard validate(value, forKey: key) == nil else { return }
            let shown = value == "yes"
            defaults.set(shown, forKey: key)
            onPlaybackControlsWrite?(shown)
            playbackControlsDidChange()
            return
        }
        try preferences.update([key]) { _ = $0.set(key, Self.written(value, forKey: key)) }
    }

    /// The level that draws the colour key for the open video: «This file», «This folder» or «Folder <name>».
    public func override(forKey key: String) -> SettingsOverride? {
        guard let hit = colorHit(key) else { return nil }
        switch hit.level {
        case .file:
            return SettingsOverride(value: hit.value, label: "This file", symbol: "doc",
                                    help: "The video on screen has its own value; the setting above applies elsewhere")
        case .folder where hit.isNearestFolder:
            return SettingsOverride(value: hit.value, label: "This folder", symbol: "folder",
                                    help: "The folder of the video on screen has its own value; the setting above applies elsewhere")
        case .folder(let url):
            return SettingsOverride(value: hit.value, label: "Folder \(url.lastPathComponent)", symbol: "folder",
                                    help: "A folder above the video on screen has its own value; the setting above applies elsewhere")
        }
    }

    /// «Use Default»: the level shown drops its value; framescrub.conf is not written.
    public func clearFolderOverride(forKey key: String) {
        guard let hit = colorHit(key) else { return }
        clearColor(key, hit.level)
        announce([key])
    }

    private func colorHit(_ key: String) -> ColorLayerHit? {
        guard ColorLayers.keys.contains(key), let snapshot = colorLayers() else { return nil }
        return ColorLayers.nearest(key, in: snapshot, global: preferences.config)
    }

    /// Reset to Default: one write for the whole page. A key already in the file keeps its line, with the default
    /// (FrameScrub's defaults do not depend on the Mac).
    public func removeValues(forKeys keys: [String]) throws {
        let defaults = Config()
        for key in keys where Self.windowKeys.contains(key) { try setValue(defaultValue(forKey: key), forKey: key) }
        let conf = keys.filter { !Self.windowKeys.contains($0) }
        guard !conf.isEmpty else { return }
        try preferences.update(conf) { config in
            for key in conf { if let text = defaults.text(forKey: key) { _ = config.set(key, text) } }
        }
    }
}
