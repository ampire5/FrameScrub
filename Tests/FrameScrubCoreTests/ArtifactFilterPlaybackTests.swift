import Foundation
import Testing
@testable import FrameScrubCore

@MainActor struct ArtifactFilterPlaybackTests {
    @Test func oppositeVideoOverridesAndSharedParametersSurviveRestart() async throws {
        let directory = makeTemporaryDirectory()
        let preferencesURL = directory.appendingPathComponent("framescrub.conf")
        try "resume-playback=no\n".write(to: preferencesURL, atomically: true, encoding: .utf8)
        let preferences = PreferencesStore(config: Config.load(from: preferencesURL).0, url: preferencesURL)
        let store = ResumeStore(url: directory.appendingPathComponent("positions.json"))
        await store.flush()
        let core = PlayerCore(config: preferences.config, enableAudio: false, resumeStore: store)
        preferences.addObserver { [weak core] in core?.apply($0) }
        defer { core.close() }
        let first = Fixtures.url(Fixtures.withAudio)
        let second = Fixtures.url(Fixtures.rotated)
        let unmodified = Fixtures.url(Fixtures.scenes)

        #expect(core.artifactFilterSwitch == nil)
        try core.open(first)
        #expect(core.artifactFilterSwitch == .inherited(true))
        #expect(core.toggleArtifactFilters() == false)
        try preferences.update(["artifact-enabled"]) { $0.artifactFilters.enabled = false }
        #expect(core.artifactFilterSwitch == .videoOverride(false))

        try core.open(second)
        #expect(core.artifactFilterSwitch == .inherited(false))
        #expect(core.toggleArtifactFilters() == true)
        try preferences.update(["artifact-enabled", "artifact-strength", "artifact-compare"]) {
            $0.artifactFilters.enabled = true
            $0.artifactFilters.strength = 0.3
            $0.artifactFilters.comparison = .split
        }
        #expect(core.artifactFilterSwitch == .videoOverride(true))

        core.close()
        await store.flush()
        let reopenedURL = directory.appendingPathComponent("reopened-positions.json")
        try FileManager.default.copyItem(at: store.url, to: reopenedURL)
        let reopenedStore = ResumeStore(url: reopenedURL)
        await reopenedStore.flush()
        let reopenedPreferences = PreferencesStore(config: Config.load(from: preferencesURL).0, url: preferencesURL)
        let reopenedCore = PlayerCore(config: reopenedPreferences.config, enableAudio: false, resumeStore: reopenedStore)
        reopenedPreferences.addObserver { [weak reopenedCore] in reopenedCore?.apply($0) }
        defer { reopenedCore.close() }

        try reopenedCore.open(first)
        #expect(reopenedCore.artifactFilterSwitch == .videoOverride(false))
        #expect(reopenedCore.config.artifactFilters.enabled == false)
        try reopenedCore.open(second)
        #expect(reopenedCore.artifactFilterSwitch == .videoOverride(true))
        #expect(reopenedCore.config.artifactFilters.enabled)
        try reopenedCore.open(unmodified)
        #expect(reopenedCore.artifactFilterSwitch == .inherited(true))
        try reopenedPreferences.update(["artifact-enabled"]) { $0.artifactFilters.enabled = false }
        #expect(reopenedCore.artifactFilterSwitch == .inherited(false))
        #expect(reopenedCore.config.artifactFilters.strength == 0.3)
        #expect(reopenedCore.config.artifactFilters.comparison == .split)
        try reopenedCore.open(second)
        #expect(reopenedCore.artifactFilterSwitch == .videoOverride(true))
    }

    @Test func savingTheCurrentStateAsDefaultLetsTheFileFollowLaterDefaults() async throws {
        let directory = makeTemporaryDirectory()
        let store = ResumeStore(url: directory.appendingPathComponent("positions.json"))
        await store.flush()
        let preferencesURL = directory.appendingPathComponent("framescrub.conf")
        try "artifact-strength=0.4\nartifact-compare=changes\n".write(to: preferencesURL, atomically: true, encoding: .utf8)
        let preferences = PreferencesStore(config: Config.load(from: preferencesURL).0, url: preferencesURL)
        let core = PlayerCore(config: preferences.config, enableAudio: false, resumeStore: store)
        preferences.addObserver { [weak core] in core?.apply($0) }
        defer { core.close() }
        let first = Fixtures.url(Fixtures.h264)
        let second = Fixtures.url(Fixtures.withAudio)

        try core.open(first)
        #expect(core.toggleArtifactFilters() == false)
        try core.open(second)
        #expect(try await core.saveArtifactFiltersAsDefault(in: preferences) == true)
        try core.open(first)
        #expect(core.artifactFilterSwitch == .videoOverride(false))
        #expect(try await core.saveArtifactFiltersAsDefault(in: preferences) == false)
        #expect(core.artifactFilterSwitch == .inherited(false))
        let saved = Config.load(from: preferencesURL).0.artifactFilters
        #expect(saved.enabled == false)
        #expect(saved.strength == 0.4)
        #expect(saved.comparison == .changes)
        try core.open(second)
        #expect(core.artifactFilterSwitch == .inherited(false))

        var defaults = preferences.config
        defaults.artifactFilters.enabled = true
        core.apply(defaults)
        try core.open(first)
        #expect(core.artifactFilterSwitch == .inherited(true))
    }

    @Test func failedDefaultWriteKeepsTheVideoOverride() async throws {
        let directory = makeTemporaryDirectory()
        let store = ResumeStore(url: directory.appendingPathComponent("positions.json"))
        await store.flush()
        let blocker = directory.appendingPathComponent("blocker")
        try "a regular file".write(to: blocker, atomically: true, encoding: .utf8)
        let preferences = PreferencesStore(config: Config(), url: blocker.appendingPathComponent("framescrub.conf"))
        let core = PlayerCore(config: preferences.config, enableAudio: false, resumeStore: store)
        preferences.addObserver { [weak core] in core?.apply($0) }
        defer { core.close() }
        let video = Fixtures.url(Fixtures.withAudio)

        try core.open(video)
        #expect(core.toggleArtifactFilters() == false)
        await #expect(throws: (any Error).self) { try await core.saveArtifactFiltersAsDefault(in: preferences) }
        #expect(core.artifactFilterSwitch == .videoOverride(false))
        #expect(store.entry(for: video)?.artifactFiltersEnabled == false)

        try core.open(Fixtures.url(Fixtures.scenes))
        #expect(core.artifactFilterSwitch == .inherited(false))
        #expect(preferences.reload().isEmpty)
        #expect(core.artifactFilterSwitch == .inherited(true))
        try core.open(video)
        #expect(core.artifactFilterSwitch == .videoOverride(false))
    }

    @Test func openingAnotherVideoBeforePromotionFinishesKeepsTheOriginalOverride() async throws {
        let directory = makeTemporaryDirectory()
        let store = ResumeStore(url: directory.appendingPathComponent("positions.json"))
        await store.flush()
        let preferencesURL = directory.appendingPathComponent("framescrub.conf")
        let preferences = PreferencesStore(config: Config(), url: preferencesURL)
        let core = PlayerCore(config: preferences.config, enableAudio: false, resumeStore: store)
        defer { core.close() }
        let first = Fixtures.url(Fixtures.withAudio)
        let second = Fixtures.url(Fixtures.rotated)

        try core.open(first)
        #expect(core.toggleArtifactFilters() == false)
        // The observer runs before the utility writer completes, so the file switch has no timing dependency.
        preferences.addObserver { [weak core] config in
            guard let core else { return }
            core.apply(config)
            do { try core.open(second) }
            catch { Issue.record("Opening the second fixture failed: \(error)") }
        }
        #expect(try await core.saveArtifactFiltersAsDefault(in: preferences) == false)
        #expect(core.url == second)
        #expect(core.artifactFilterSwitch == .inherited(false))
        #expect(Config.load(from: preferencesURL).0.artifactFilters.enabled == false)

        try core.open(first)
        #expect(core.artifactFilterSwitch == .videoOverride(false))
    }

    @Test func aSettingsEditCanSupersedeTheDefaultPromotion() async throws {
        let directory = makeTemporaryDirectory()
        let store = ResumeStore(url: directory.appendingPathComponent("positions.json"))
        await store.flush()
        let preferencesURL = directory.appendingPathComponent("framescrub.conf")
        try "artifact-enabled=yes\n".write(to: preferencesURL, atomically: true, encoding: .utf8)
        let preferences = PreferencesStore(config: Config.load(from: preferencesURL).0, url: preferencesURL)
        let core = PlayerCore(config: preferences.config, enableAudio: false, resumeStore: store)
        defer { core.close() }

        try core.open(Fixtures.url(Fixtures.withAudio))
        #expect(core.toggleArtifactFilters() == false)
        // A Settings edit following the memory notification wins before promotion completes.
        preferences.addObserver { [weak core, weak preferences] config in
            core?.apply(config)
            guard !config.artifactFilters.enabled, let preferences else { return }
            do { try preferences.update(["artifact-enabled"]) { $0.artifactFilters.enabled = true } }
            catch { Issue.record("Saving the newer default failed: \(error)") }
        }
        #expect(try await core.saveArtifactFiltersAsDefault(in: preferences) == nil)
        #expect(core.artifactFilterSwitch == .videoOverride(false))
        #expect(Config.load(from: preferencesURL).0.artifactFilters.enabled)
    }
}
