/// A conservative, opt-in decision at a prepared review boundary.
public struct CameraDecisionPolicy: Sendable {
    public enum Mode: Equatable, Sendable {
        case off
        case automatic
        case pinned(Int)
    }

    public struct Quality: Equatable, Sendable {
        public let detail: Double
        public let change: Double
        public let clipped: Double
        public let instability: Double

        public init(detail: Double, change: Double, clipped: Double, instability: Double) {
            self.detail = detail
            self.change = change
            self.clipped = clipped
            self.instability = instability
        }

        fileprivate var valid: Bool {
            [detail, change, clipped, instability].allSatisfy((0...1).contains)
        }

        fileprivate var score: Double { 0.6 * detail + 0.4 * min(change, 0.4) - 0.5 * clipped - 0.5 * instability }
    }

    public struct Request: Equatable, Sendable {
        fileprivate let generation: UInt64
        public let camera: Int
        public let sourceTime: Double
        public let automatic: Bool
    }

    public private(set) var mode: Mode = .off
    private var generation: UInt64 = 0
    private var lastSwitch = -Double.infinity

    public init() {}

    public mutating func setMode(_ mode: Mode) {
        guard self.mode != mode else { return }
        self.mode = mode
        cancel()
    }

    public mutating func cancel() { generation &+= 1 }

    public mutating func begin(camera: Int, at sourceTime: Double, automatic: Bool) -> Request? {
        guard camera >= 0, sourceTime.isFinite, sourceTime >= 0,
              mode == (automatic ? .automatic : .pinned(camera)) else { return nil }
        cancel()
        return Request(generation: generation, camera: camera, sourceTime: sourceTime, automatic: automatic)
    }

    public func accepts(_ request: Request) -> Bool { request.generation == generation }

    public mutating func complete(_ request: Request, now: Double) -> Bool {
        guard accepts(request), now.isFinite,
              !request.automatic || now >= lastSwitch + 2 else { return false }
        lastSwitch = now
        cancel()
        return true
    }

    public static func prefers(_ candidate: [Quality], over current: [Quality]) -> Bool {
        guard candidate.count >= 2, candidate.count == current.count else { return false }
        // Experimental thresholds. Both intervals must win, after discounting exposure and instability.
        return zip(candidate, current).allSatisfy { replacement, previous in
            replacement.valid && previous.valid && replacement.clipped < 0.65 && replacement.instability < 0.55
                && replacement.score >= previous.score + 0.12
        }
    }
}
