import MouseContract
import Testing
@testable import FrameScrubCore

@Test func mouseMotionScrubUsesOptInAutoActivationAndIndependentSensitivity() {
    let defaults = Config()
    #expect(defaults.text(forKey: "mouse-scrub-auto") == "no")
    #expect(defaults.text(forKey: "mouse-scrub-sensitivity") == "0.25")

    let (config, warnings) = Config.parse("mouse-scrub-auto=yes\nmouse-scrub-sensitivity=2.5")
    #expect(warnings.isEmpty)
    #expect(config.text(forKey: "mouse-scrub-auto") == "yes")
    #expect(config.text(forKey: "mouse-scrub-sensitivity") == "2.5")
    #expect(config.scrub == defaults.scrub)
}

@Test(arguments: [KeyLayout.classic, .leftHand])
func mouseMotionScrubShortcutsAreDistinctAndDoNotRepeat(layout: KeyLayout) throws {
    let map = InputMap(layout: layout)
    let toggleKey = try #require(KeyChord.parse("Ctrl+Alt+s"))
    let rememberKey = try #require(KeyChord.parse("Ctrl+Alt+Shift+s"))
    let toggle = try #require(map.command(for: toggleKey))
    let remember = try #require(map.command(for: rememberKey))
    #expect(toggle.configText == "toggle-mouse-scrub")
    #expect(remember.configText == "toggle-mouse-scrub remember")
    #expect(!toggle.repeatsWhenHeld)
    #expect(!remember.repeatsWhenHeld)
}

@Test(arguments: [24, 30, 60, 120])
func pointingScrubCoversEqualTimeAtEachRate(fps: Int) {
    var axes = MotionScrubAxes()
    func move(_ x: Double) -> Int {
        axes.frames(x: x, fps: Double(fps), sensitivity: 0.2)
    }
    #expect(move(1200) == fps)
    #expect(move(-1200) == -fps)
    #expect(move(0) == 0)
    axes.held = true
    #expect(move(1200) == 0)
    axes.held = false
    #expect((0..<12).reduce(0) { total, _ in total + move(100) } == fps)
}

@Test @MainActor func pointingCommandsUsePlayerVolumeAndSpeed() {
    #expect(PointingCommand.volumeUp.playback(speed: 1) == .addVolume(2))
    #expect(PointingCommand.volumeDown.playback(speed: 1) == .addVolume(-2))
    #expect(PointingCommand.slower.playback(speed: 1) == .setSpeed(19 * 0.05))
    #expect(PointingCommand.faster.playback(speed: 1) == .setSpeed(1.05))
    #expect(PointingCommand.seekForward.playback(speed: 1) == .seek(1, .exact))
    #expect(PointingCommand.seekBackward.playback(speed: 1) == .seek(-1, .exact))
    #expect(PointingCommand.toggleScrub.playback(speed: 1) == nil)
    #expect(PointingCommand(rawValue: "unknown") == nil)
}

@Test func fineMouseScrubKeepsSubframeTravelAndRejectsJitter() {
    var axes = MotionScrubAxes()
    func move(_ dx: Double) -> Int { axes.frames(x: dx, fps: 30, sensitivity: 0.02) }
    #expect(move(398) == 0)
    #expect(move(-1) == 0)
    #expect(move(3) == 1)
    #expect(move(-400) == -1)
    #expect(move(2400) == 6)
    #expect(move(399) == 0)
    axes.held = true
    #expect(move(800) == 0)
    axes.held = false
    #expect(move(1) == 0)
    #expect(axes.frames(x: 159, fps: 30, sensitivity: 0.05) == 0)
    #expect(axes.frames(x: 1, fps: 30, sensitivity: 0.05) == 1)
}

@Test func mouseScrubFineRangeRoundTrips() {
    for value in ["0.001", "0.005", "0.02", "0.05"] {
        let (config, warnings) = Config.parse("mouse-scrub-sensitivity=" + value)
        #expect(warnings.isEmpty)
        #expect(config.text(forKey: "mouse-scrub-sensitivity") == value)
    }
    #expect(!Config.parse("mouse-scrub-sensitivity=0.0001").1.isEmpty)
}

@Test func trackballSlowAndFastInput() {
    var ball = PointingRate()
    var slow = 0.0
    for i in 0..<100 { slow += ball.travel(2, at: Double(i)/1000) }
    #expect(slow == 200)
    var fast = 0.0
    for i in 100..<300 { fast += ball.travel(25, at: Double(i)/1000) }
    #expect(fast > 6000 && fast <= 12500)
    let reverse = ball.travel(-1, at: 0.301)
    #expect(reverse == -1)
    let (c,w) = Config.parse("tb900-ball-acceleration=no\ntb900-ring-acceleration=no")
    #expect(w.isEmpty && !c.legacyMotionCalibration.accelerates && !c.legacyTimedWheelAcceleration)
}

@Test func trackballRingTiming() {
    for fps in [24.0, 30, 60] {
        var r = PointingRate()
        let slow = (0..<52).map { r.ring(forward: true, at: Double($0)*0.11, fps: fps) }
        #expect(slow.allSatisfy { $0 == 1 })
        let fast = (0..<52).map { r.ring(forward: true, at: 7+Double($0)/43, fps: fps) }
        #expect(fast.first == 1)
        let seconds = Double(fast.reduce(0,+))/fps
        #expect(seconds > 7 && seconds <= 8)
        let reversed = r.ring(forward: false, at: 8.21, fps: fps)
        #expect(reversed == -1)
    }
}

@Test func timedTrackballTravelIsStableAcrossVideoRates() {
    for interval in [0.085, 0.05, 0.023] {
        let seconds = [23.976, 24, 30, 60, 120].map { fps -> Double in
            var ring = PointingRate()
            var total = 0
            for i in 0..<52 { total += ring.ring(forward: true, at: Double(i)*interval, fps: fps) }
            return Double(total)/fps
        }
        #expect(seconds.max()! - seconds.min()! < 0.065)
    }
    let times = [23.976, 24, 30, 60, 120].map { fps -> Double in
        var ball = PointingRate()
        var axes = MotionScrubAxes()
        var total = 0
        for i in 0..<500 {
            let x = ball.travel(Double(1 + i/20), at: Double(i)/1000)
            total += axes.frames(x: x, fps: fps, sensitivity: 0.015)
        }
        return Double(total)/fps
    }
    #expect(times.max()! - times.min()! < 0.043)
}

@Test func ballControlsRoundTripAndRejectInvalidValues() {
    let (cfg, warnings) = Config.parse("tb900-ball-threshold=16500\ntb900-ball-max-gain=1.8")
    #expect(warnings.isEmpty && !cfg.legacyMotionCalibration.accelerates)
    #expect(cfg.text(forKey: "tb900-ball-threshold") == "16500")
    #expect(cfg.text(forKey: "tb900-ball-max-gain") == "1.8")
    for invalid in ["tb900-ball-threshold=0", "tb900-ball-max-gain=2.6", "tb900-ball-max-gain=0.95"] {
        #expect(!Config.parse(invalid).1.isEmpty)
    }
}

@Test func softerThrowsBrakeAndReverseWithoutCoasting() {
    var b = PointingRate()
    var speeds = [Double]()
    for i in 0..<250 {
        speeds.append(b.travel(35, at: Double(i)/1000, threshold: 10000, maximum: 2.1))
    }
    #expect(speeds.first == 35 && speeds.last == 73.5)
    #expect(speeds.allSatisfy { $0 >= 35 && $0 <= 73.5 })
    var braking = 0.0
    for i in 250..<270 { braking = b.travel(1, at: Double(i)/1000, threshold: 10000) }
    #expect(braking == 1)
    let rest = b.travel(0, at: 0.28)
    #expect(rest == 0)
    let flip = b.travel(-4, at: 0.29)
    #expect(flip == -4)
}

@Test func calibratedStrokeTimeIsIndependentOfFPS() throws {
    let (c, warnings) = Config.parse("tb900-ball-stroke-units=4500.5\ntb900-ball-seconds=1")
    #expect(warnings.isEmpty)
    #expect(Config().legacyMotionCalibration.sensitivity == nil)
    let sensitivity = try #require(c.legacyMotionCalibration.sensitivity)
    for fps in [23.976, 24, 30, 60, 120] {
        var axes = MotionScrubAxes()
        var total = 0
        for _ in 0..<10 { total += axes.frames(x: 450.05, fps: fps, sensitivity: sensitivity) }
        #expect(abs(Double(total)/fps - 1) <= 1/fps + 1e-8)
    }
    var edited = c
    _ = edited.set("tb900-ball-seconds", "2")
    #expect(edited.legacyMotionCalibration.sensitivity == 2*sensitivity)
    _ = edited.set("tb900-ball-seconds", "0")
    #expect(edited.legacyMotionCalibration.sensitivity == nil)
}

@Test func ringRemoteHasNeutralAndSymmetricDetents() {
    var wheel = RingShuttle(step: .coarse)
    #expect(!wheel.engaged)
    #expect((0..<4).map { _ in wheel.turn(forward: true) } == [0.25, 0.5, 0.75, 1])
    #expect((0..<5).map { _ in wheel.turn(forward: false) } == [0.75, 0.5, 0.25, 0, -0.25])
    #expect(wheel.engaged)
    for _ in 0..<50 { _ = wheel.turn(forward: false) }
    #expect(wheel.turn(forward: false) == -8)
    #expect(wheel.turn(forward: true) == -6)
}

@Test @MainActor func ringRemoteCameraShortcut() {
    for layout in [KeyLayout.classic, .leftHand] {
        let map = InputMap(layout: layout)
        #expect(map.command(for: KeyChord.parse("y")!) == .switchCamera)
        #expect(map.command(for: KeyChord.parse("Ctrl+Shift+c")!) == .switchCamera)
    }
    #expect(PointingCommand.switchCamera.playback(speed: 1) == .switchCamera)
}

@Test @MainActor func mouseScrubProfileSteps() {
    #expect(PointingCommand.volumeUp.playback(speed: 1, percent: 1) == .addVolume(1))
    #expect(PointingCommand.volumeDown.playback(speed: 1, percent: 7) == .addVolume(-7))
    #expect(PointingCommand.correctionUp.playback(speed: 1, percent: 5) == .addAutoColorStrength(0.05))
    #expect(PointingCommand.correctionDown.playback(speed: 1, percent: 2) == .addAutoColorStrength(-0.02))
}

@Test func ringShuttlePreciseDetents() {
    let (config, warnings) = Config.parse("ring-shuttle-step=0.02")
    #expect(warnings.isEmpty && config.ringShuttleStep == .precise)
    var wheel = RingShuttle(step: config.ringShuttleStep)
    for forward in [true, false] {
        let sign = forward ? 1.0 : -1.0
        for n in 2...50 { #expect(wheel.turn(forward: forward) == sign * Double(n) / 50) }
        #expect(wheel.turn(forward: forward) == sign * 1.25)
        for n in (2...50).reversed() { #expect(wheel.turn(forward: !forward) == sign * Double(n) / 50) }
        #expect(wheel.turn(forward: !forward) == 0)
    }
}

@Test func ringShuttleFineStepsAndOneShotRelease() {
    #expect(Config().ringShuttleStep == .fine)
    #expect(!Config().ringShuttleKeepPlaying)
    for (step, count) in [(RingShuttle.Step.fine, 20), (.normal, 10), (.coarse, 4)] {
        var wheel = RingShuttle(step: step)
        for n in 1...count { #expect(wheel.turn(forward: true) == Double(n) / Double(count)) }
        #expect(wheel.turn(forward: true) == 1.25)
        wheel.toggleRelease()
        #expect(wheel.keepPlaying)
        for _ in 0...count { _ = wheel.turn(forward: false) }
        #expect(wheel.rate == 0)
        for n in 1...count { #expect(wheel.turn(forward: false) == -Double(n) / Double(count)) }
        #expect(wheel.turn(forward: false) == -1.25)
        wheel.toggleRelease()
        #expect(!wheel.keepPlaying)
    }
    let (config, warnings) = Config.parse("ring-shuttle-step=0.05\nring-shuttle-keep-playing=yes")
    #expect(warnings.isEmpty && config.ringShuttleStep == .fine && config.ringShuttleKeepPlaying)
    #expect(!Config.parse("ring-shuttle-step=0").1.isEmpty)
}
