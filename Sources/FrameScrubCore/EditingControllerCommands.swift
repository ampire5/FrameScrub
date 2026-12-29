import MouseContract

public extension EditingControllerCommand {
    var frameScrubCommand: Command {
        switch self {
        case .cycleMute: .cycleMute
        case .toggleAutoColor: .toggleAutoColor
        case .toggleVibrance: .toggleVibrance
        case .cyclePause: .cyclePause
        case .screenshot: .screenshot
        case .playlistPrev: .playlistPrev
        case .playlistNext: .playlistNext
        case .markIn: .markIn
        case .markOut: .markOut
        case .cycleMouseProfile: .cycleMouseProfile
        case .setSpeed(let value): .setSpeed(value)
        case .seek(let seconds, _): .seek(seconds, .byConfig)
        case .stepSpeed(let step): .stepSpeed(step)
        case .addVolume(let delta): .addVolume(delta)
        }
    }
}

public extension ControllerRangeEdge {
    var frameScrubEdge: MarkEdge { self == .start ? .start : .end }
}

public extension ControllerColorChannel {
    var frameScrubColorSet: ColorSet { self == .autoColor ? .autoColor : .vibrance }
}
