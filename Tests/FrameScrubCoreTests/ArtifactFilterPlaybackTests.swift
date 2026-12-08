import Foundation
import Testing
@testable import FrameScrubCore

@MainActor struct ArtifactFilterPlaybackTests {
    @Test func theFileOverrideSurvivesOpeningAnotherVideoAndChangingStrength() async throws {
        var defaults = Config()
        defaults.resumePlayback = false
        let store = ResumeStore(url: makeTemporaryDirectory().appendingPathComponent("positions.json"))
        await store.flush()
        let core = PlayerCore(config: defaults, enableAudio: false, resumeStore: store)
        defer { core.close() }
        let first = Fixtures.url(Fixtures.h264)
        let second = Fixtures.url(Fixtures.withAudio)

        try core.open(first)
        #expect(core.toggleArtifactFilters() == false)
        defaults.artifactFilters.strength = 0.3
        core.applyArtifactFilters(defaults.artifactFilters)
        #expect(core.config.artifactFilters.enabled == false)
        #expect(core.config.artifactFilters.strength == 0.3)

        try core.open(second)
        #expect(core.config.artifactFilters.enabled)
        try core.open(first)
        #expect(core.config.artifactFilters.enabled == false)
    }

    @Test func savingTheCurrentStateAsDefaultLetsTheFileFollowLaterDefaults() async throws {
        let directory = makeTemporaryDirectory()
        let store = ResumeStore(url: directory.appendingPathComponent("positions.json"))
        await store.flush()
        let preferencesURL = directory.appendingPathComponent("framescrub.conf")
        let preferences = PreferencesStore(config: Config(), url: preferencesURL)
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
        #expect(core.config.artifactFilters.enabled == false)
        #expect(try await core.saveArtifactFiltersAsDefault(in: preferences) == false)
        #expect(core.config.artifactFilters.enabled == false)
        #expect(Config.load(from: preferencesURL).0.artifactFilters.enabled == false)
        try core.open(second)
        #expect(core.config.artifactFilters.enabled == false)

        var defaults = preferences.config
        defaults.artifactFilters.enabled = true
        core.apply(defaults)
        try core.open(first)
        #expect(core.config.artifactFilters.enabled)
    }
}
