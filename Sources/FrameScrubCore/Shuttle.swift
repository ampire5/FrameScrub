/// Paused or playing, which way, how fast (`speed` is the magnitude; `direction` stays the last one while paused).
public struct PlayState: Equatable, Sendable {
    public var paused: Bool
    public var direction: Int
    public var speed: Double

    public init(paused: Bool, direction: Int, speed: Double) {
        self.paused = paused
        self.direction = direction
        self.speed = speed
    }
}

public enum ShuttleKey: Sendable { case back, stop, forward }

/// The J/K/L shuttle of editing apps (reverse playback spec §2): a direction key starts that way at 1× from a pause
/// or from the other direction, and steps up 1 → 2 → 4 → 8× while already going that way; stop pauses.
public enum Shuttle {
    public static let steps: [Double] = [1, 2, 4, 8]

    public static func press(_ key: ShuttleKey, in state: PlayState) -> PlayState {
        var next = state
        switch key {
        case .stop:
            next.paused = true
        case .back, .forward:
            let direction = key == .forward ? 1 : -1
            if state.paused || state.direction != direction {
                return PlayState(paused: false, direction: direction, speed: 1)
            }
            next.speed = steps.first { $0 > state.speed + 1e-9 } ?? steps.last!
        }
        return next
    }
}

/// A relative ring has no physical centre. Each detent changes one signed step.
/// Releasing the modifier resets the centre for the next press.
public struct RingShuttle {
    public enum Step: String, CaseIterable, Sendable {
        case precise = "0.02", fine = "0.05", normal = "0.1", coarse = "0.25"

        fileprivate var stepsToNormal: Int {
            switch self { case .precise: 49; case .fine: 20; case .normal: 10; case .coarse: 4 }
        }

        fileprivate func speed(at detent: Int) -> Double {
            // AudioOutput starts at 1/32×. Skip 0.02× so every position works with audio.
            if self == .precise, detent > 0 { return Double(detent + 1) / 50 }
            return Double(detent) / Double(stepsToNormal)
        }
    }

    private static let aboveNormal = [1.25, 1.5, 2.0, 3, 4, 6, 8]
    private let step: Step
    private var steps: Int { step.stepsToNormal }
    private var position = 0
    public private(set) var engaged = false
    public private(set) var keepPlaying: Bool

    public init(step: Step = .fine, keepPlaying: Bool = false) {
        self.step = step
        self.keepPlaying = keepPlaying
    }

    public var rate: Double {
        let magnitude = abs(position)
        let speed = magnitude <= steps ? step.speed(at: magnitude) : Self.aboveNormal[magnitude - steps - 1]
        return position < 0 ? -speed : speed
    }

    public mutating func turn(forward: Bool) -> Double {
        engaged = true
        let limit = steps + Self.aboveNormal.count
        position = min(limit, max(-limit, position + (forward ? 1 : -1)))
        return rate
    }

    public mutating func toggleRelease() {
        guard engaged, position != 0 else { return }
        keepPlaying.toggle()
    }
}
