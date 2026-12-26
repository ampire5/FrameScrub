import Foundation

/// Discrete controller commands. Raw motion stays in the player.
public enum PointingCommand: String, Sendable {
    case speedHoldDown, speedHoldUp, correctionUp, correctionDown
    case switchCamera, shuttleEarlier, shuttleLater
    case toggleScrub, volumeUp, volumeDown, faster, slower, frameNext, framePrevious
    case seekForward, seekBackward, pause, stats, filters, normalSpeed, modifierDown, modifierUp
    @MainActor public func playback(speed: Double, percent: Int? = nil) -> Command? {
        switch self {
        case .speedHoldDown, .speedHoldUp, .toggleScrub, .modifierDown, .modifierUp, .shuttleEarlier, .shuttleLater: nil
        case .switchCamera: .switchCamera
        case .seekForward: .seek(1, .exact)
        case .seekBackward: .seek(-1, .exact)
        case .pause: .cyclePause
        case .stats: .stats
        case .filters: .toggleArtifactFilters
        case .normalSpeed: .setSpeed(1)
        case .volumeUp: .addVolume(Double(percent ?? 2))
        case .volumeDown: .addVolume(-Double(percent ?? 2))
        case .correctionUp: .addAutoColorStrength(Double(percent ?? 5) / 100)
        case .correctionDown: .addAutoColorStrength(-Double(percent ?? 5) / 100)
        case .faster: .setSpeed(PlayerCore.stepped(speed, by: 1, step: 0.05).speed)
        case .slower: .setSpeed(PlayerCore.stepped(speed, by: -1, step: 0.05).speed)
        case .frameNext: .frameStep
        case .framePrevious: .frameBackStep
        }
    }
}

/// One scale for direct, keyboard and automatic mouse capture. The reference is
/// eight input units per frame at 30 fps and 1×. Accumulate displacement in input
/// units, so one opposite sensor sample only subtracts its own distance.
public struct MotionScrubAxes {
    public var held = false {
        didSet { if held { remainder = 0 } }
    }
    private var remainder = 0.0
    private var previousStep = 0.0
    public init() {}

    public mutating func frames(x: Double, fps: Double, sensitivity: Double) -> Int {
        guard !held, x.isFinite, x != 0, Config.mouseScrubSensitivityRange.contains(sensitivity) else { return 0 }
        let rate = fps.isFinite && fps > 0 ? fps : 30
        let step = 240 / (rate * sensitivity)
        if previousStep != step { remainder = 0; previousStep = step }
        let distance = remainder + x
        guard abs(distance) >= step else { remainder = distance; return 0 }
        guard let frames = Int(exactly: (distance / step).rounded(.towardZero)) else { return 0 }
        remainder = distance - Double(frames) * step
        return frames
    }
}
