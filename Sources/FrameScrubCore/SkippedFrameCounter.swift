/// The view's contribution to "Skipped frames": deliveries replaced before draw submission.
/// Redrawing a frame for a fade or setting change does not add a skip.
public struct SkippedFrameCounter: Sendable {
    public private(set) var skipped = 0
    private var undrawn = false

    public init() {}

    public mutating func frameArrived() {
        if undrawn { skipped += 1 }
        undrawn = true
    }

    public mutating func frameDrawn() { undrawn = false }

    public mutating func reset() { self = SkippedFrameCounter() }
}
