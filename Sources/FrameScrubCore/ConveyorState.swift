/// The conveyor tracks the confirmed source picture and at most one replaceable travel target.
public struct ConveyorState: Sendable {
    public struct Position: Equatable, Sendable {
        public let spanIndex: Int
        public let spanID: Int
        public let sourceSeconds: Double
        public let localTime: Double
    }

    public struct Target: Equatable, Sendable {
        public let position: Position
        fileprivate let generation: UInt64
    }

    public let plan: HighlightPlan
    public private(set) var current: Position
    public private(set) var pending: Target?
    private var generation: UInt64 = 0

    public init?(plan: HighlightPlan, spanIndex: Int, sourceSeconds: Double) {
        guard let position = Self.position(in: plan, spanIndex: spanIndex, sourceSeconds: sourceSeconds) else { return nil }
        self.plan = plan
        current = position
    }

    public var previous: HighlightSpan? { span(at: current.spanIndex - 1) }
    public var next: HighlightSpan? { span(at: current.spanIndex + 1) }

    /// Relative wheel or arrow input advances from the most recent request, even before it presents.
    public mutating func request(step: Int) -> Target? {
        guard step == -1 || step == 1 else { return nil }
        return request(spanIndex: (pending?.position.spanIndex ?? current.spanIndex) + step)
    }

    public mutating func request(spanIndex: Int, sourceSeconds: Double? = nil) -> Target? {
        guard let span = span(at: spanIndex),
              let position = Self.position(in: plan, spanIndex: spanIndex, sourceSeconds: sourceSeconds ?? span.start) else { return nil }
        generation &+= 1
        let target = Target(position: position, generation: generation)
        pending = target
        return target
    }

    @discardableResult
    public mutating func confirm(_ target: Target, shownSeconds: Double? = nil) -> Bool {
        guard pending == target,
              let position = Self.position(in: plan, spanIndex: target.position.spanIndex,
                                           sourceSeconds: shownSeconds ?? target.position.sourceSeconds) else { return false }
        current = position
        pending = nil
        return true
    }

    /// Records a picture from ordinary program playback when no manual seek owns the confirmation.
    @discardableResult
    public mutating func show(spanIndex: Int, sourceSeconds: Double) -> Bool {
        guard pending == nil, let position = Self.position(in: plan, spanIndex: spanIndex, sourceSeconds: sourceSeconds) else { return false }
        current = position
        return true
    }

    public mutating func cancel() {
        generation &+= 1
        pending = nil
    }

    private func span(at index: Int) -> HighlightSpan? {
        plan.spans.indices.contains(index) ? plan.spans[index] : nil
    }

    private static func position(in plan: HighlightPlan, spanIndex: Int, sourceSeconds: Double) -> Position? {
        guard plan.spans.indices.contains(spanIndex) else { return nil }
        let span = plan.spans[spanIndex]
        guard span.range.contains(sourceSeconds) else { return nil }
        return Position(spanIndex: spanIndex, spanID: span.id, sourceSeconds: sourceSeconds,
                        localTime: sourceSeconds - span.start)
    }
}
