import Foundation
import Testing
@testable import FrameScrubCore

@Suite struct DirectorPolicyTests {
    @Test func parsesOnlyOneDistinctCameraMarker() {
        let names: [(String, String, Int)] = [
            ("Episode 07_CAM1.mp4", "episode 07", 1),
            ("Episode-07.cam_03.mov", "episode 07", 3),
            ("CAM-10 Episode 07.mov", "episode 07", 10),
            ("Episode 07 first camera.mp4", "episode 07", 1),
            ("EPISODE_07_SECOND CAMERA.mkv", "episode 07", 2),
            ("Day 3 (CAM1).mp4", "day 3", 1),
            ("Day 3 [cam-02].mp4", "day 3", 2),
        ]
        for (filename, episode, camera) in names {
            let parsed = CameraGroup.parse(filename)
            #expect(parsed?.episode == episode)
            #expect(parsed?.number == camera)
        }
        for name in ["Episode SCAM1.mp4", "Episode CAM1x.mp4", "CAM1.mp4", "cam0 demo.mov",
                     "Demo cam1 cam2.mov", "Demo second cameraman.mov", "Demo CAM99999999999999999999999999999.mp4"] {
            #expect(CameraGroup.parse(name) == nil)
        }
    }

    @Test func requiresAnUnambiguousPairInOneFolderAndEpisode() throws {
        let a = URL(fileURLWithPath: "/fixtures/Episode 07 CAM1.mp4")
        let b = URL(fileURLWithPath: "/fixtures/Episode 07 CAM2.mp4")
        let duplicate = URL(fileURLWithPath: "/fixtures/Episode 07 second camera.mov")
        let third = URL(fileURLWithPath: "/fixtures/Episode 07 CAM3.mp4")
        let otherFolder = URL(fileURLWithPath: "/elsewhere/Episode 07 CAM2.mp4")
        let otherEpisode = URL(fileURLWithPath: "/fixtures/Episode 08 CAM2.mp4")
        let group = try #require(CameraGroup(current: b, candidates: [b, a, otherFolder, otherEpisode]))
        #expect(group.cameras.map(\.url) == [a, b])
        #expect(group.index(of: b) == 1)
        #expect(CameraGroup(current: a, candidates: [otherFolder, otherEpisode]) == nil)
        #expect(CameraGroup(current: a, candidates: [b, duplicate]) == nil)
        #expect(CameraGroup(current: a, candidates: [b, third]) == nil)
    }

    @Test func requiresConsistentQualityWithoutNoiseOrClipping() {
        let base = CameraDecisionPolicy.Quality(detail: 0.4, change: 0.2, clipped: 0.1, instability: 0.1)
        let better = CameraDecisionPolicy.Quality(detail: 0.8, change: 0.3, clipped: 0.1, instability: 0.1)
        let noisy = CameraDecisionPolicy.Quality(detail: 1, change: 1, clipped: 0.1, instability: 0.9)
        let blown = CameraDecisionPolicy.Quality(detail: 1, change: 1, clipped: 0.8, instability: 0)
        let missing = CameraDecisionPolicy.Quality(detail: .nan, change: 0, clipped: 0, instability: 0)
        #expect(CameraDecisionPolicy.prefers([better, better], over: [base, base]))
        #expect(!CameraDecisionPolicy.prefers([base, base], over: [base, base]))
        #expect(!CameraDecisionPolicy.prefers([better, base], over: [base, base]))
        #expect(!CameraDecisionPolicy.prefers([better], over: [base]))
        #expect(!CameraDecisionPolicy.prefers([], over: [base, base]))
        #expect(!CameraDecisionPolicy.prefers([noisy, noisy], over: [base, base]))
        #expect(!CameraDecisionPolicy.prefers([blown, blown], over: [base, base]))
        #expect(!CameraDecisionPolicy.prefers([missing, better], over: [base, base]))
    }

    @Test func manualPinInvalidatesAnAutomaticRequestUntilExplicitReactivation() throws {
        var state = CameraDecisionPolicy()
        let disabled = state.begin(camera: 1, at: 20, automatic: true)
        #expect(disabled == nil)
        state.setMode(.automatic)
        let issued = state.begin(camera: 1, at: 20, automatic: true)
        let automatic = try #require(issued)
        state.setMode(.pinned(0))
        #expect(!state.accepts(automatic))
        let stale = state.complete(automatic, now: 500)
        #expect(!stale)
        let pinned = state.begin(camera: 1, at: 20, automatic: true)
        #expect(pinned == nil)
        let chosen = state.begin(camera: 0, at: 20, automatic: false)
        let manual = try #require(chosen)
        let accepted = state.complete(manual, now: 500)
        #expect(accepted)
        state.setMode(.automatic)
        let reactivated = state.begin(camera: 1, at: 50, automatic: true)
        let resumed = try #require(reactivated)
        let tooSoon = state.complete(resumed, now: 501)
        let landed = state.complete(resumed, now: 502)
        let duplicate = state.complete(resumed, now: 503)
        #expect(!tooSoon)
        #expect(landed)
        #expect(!duplicate)
    }

    @Test func replacementAndCancellationInvalidateAnInFlightLanding() throws {
        var state = CameraDecisionPolicy()
        state.setMode(.automatic)
        let firstRequest = state.begin(camera: 1, at: 20, automatic: true)
        let replacement = state.begin(camera: 1, at: 30, automatic: true)
        let first = try #require(firstRequest)
        let latest = try #require(replacement)
        #expect(!state.accepts(first))
        #expect(state.accepts(latest))
        state.cancel()
        #expect(!state.accepts(latest))
        let invalid = state.begin(camera: 1, at: -.infinity, automatic: true)
        #expect(invalid == nil)
    }

    @Test func landingUsesTheOtherCamerasPTSAndKeepsTheExclusiveEnd() throws {
        let at25 = FrameIndex(pts: (0..<40).map { 500 + Int64($0) * 4 }, keyframePTS: [500], timeBase: 0.01)
        let at30 = FrameIndex(pts: (0..<40).map { 120 + Int64($0) }, keyframePTS: [120], timeBase: 1 / 30)
        let frameA = try #require(DirectorMedia.landingFrame(at: 0.93, bounds: nil, index: at25))
        let frameB = try #require(DirectorMedia.landingFrame(at: 0.93, bounds: nil, index: at30))
        #expect(frameA == 23)
        #expect(frameB == 28)
        #expect(abs(at25.seconds(forFrame: frameA) - at30.seconds(forFrame: frameB)) < 1 / 25)

        let vfr = FrameIndex(pts: [300, 330, 341, 385], keyframePTS: [300], timeBase: 0.01)
        let between = try #require(DirectorMedia.landingFrame(at: 0.4, bounds: 0.4..<0.8, index: vfr))
        #expect(between == 2)
        #expect(DirectorMedia.landingFrame(at: 0.4, bounds: 0.4..<0.41, index: vfr) == nil)
        #expect(DirectorMedia.landingFrame(at: 0.9, bounds: 0.9..<1.0, index: vfr) == nil)
    }
}
