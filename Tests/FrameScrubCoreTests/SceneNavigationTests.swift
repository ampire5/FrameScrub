import Testing
@testable import FrameScrubCore

@MainActor @Suite struct SceneNavigationTests {
    @Test func burstsCancelOnReversalAndCloseButReuseTheDecoderAcrossSeeks() async throws {
        var config = Config()
        config.resumePlayback = false
        config.sceneLookahead = 0
        config.sceneCheckTime = 60
        config.sceneSearchTime = 120
        let player = PlayerCore(config: config, enableAudio: false)
        try player.open(Fixtures.url(Fixtures.scenes))
        var results: [SceneSearch.Result] = []
        let navigation = SceneNavigation(player: player) { event in
            if case let .finished(_, result) = event { results.append(result) }
        }
        defer { navigation.close(); player.close() }
        #expect(navigation.statusText == nil)

        // All presses land before any completion can reach the main actor.
        navigation.step(-1)
        navigation.step(1)
        navigation.step(1)
        #expect(await eventually { results.count >= 2 })
        #expect(results == [.cancelled, .found(125)])

        navigation.step(1)
        navigation.cancel()
        #expect(navigation.statusText != nil)
        navigation.step(1)
        navigation.close()
        #expect(navigation.statusText == nil)
        #expect(results == [.cancelled, .found(125), .cancelled, .cancelled])

        // Simulate playback advancing past the first cut while the find runs.
        // Neither the old decoder nor the outdated frame 75 can win.
        results.removeAll()
        navigation.step(1)
        player.jumpToScene(frame: 80)
        #expect(await eventually { !results.isEmpty })
        #expect(results == [.found(125)])
    }
}
