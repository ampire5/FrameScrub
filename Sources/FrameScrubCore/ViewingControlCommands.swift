import MouseContract

/// Translate semantic external-controller actions to the player's existing commands.
public extension ViewingCommand {
    var frameScrubCommand: Command {
        switch self {
        case .shuttleBack: .shuttleBack
        case .shuttleForward: .shuttleForward
        case .shuttleStop: .shuttleStop
        case .normalSpeed: .setSpeed(1)
        case .previousItem: .playlistPrev
        case .nextItem: .playlistNext
        case .toggleMute: .cycleMute
        case .speedStep(let step): .stepSpeed(step)
        case .seekKeyframes(let seconds): .seek(seconds, .keyframes)
        case .adjustVolume(let delta): .addVolume(delta)
        }
    }
}
