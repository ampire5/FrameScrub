import Foundation

/// One source-time axis for both cameras. Keep the requested instant as a column even at
/// the first and last frame, shifting focus toward an edge before reducing the spacing.
public struct CameraMosaicLayout: Equatable, Sendable {
    public let times: [Double]
    public let focus: Int
    public let spacing: Double

    public init(center: Double, duration: Double, columns: Int, spacing requested: Double) {
        guard duration.isFinite, duration > 0, columns > 0, requested.isFinite, requested > 0 else {
            times = []
            focus = 0
            spacing = 0
            return
        }
        let count = min(columns, 12) // No more columns than the living sheet's 12 poster positions.
        let end = duration.nextDown
        let anchor = center.isFinite ? min(max(center, 0), end) : 0
        let middle = count / 2
        var selected = middle
        var step = 0.0
        for column in 0..<count {
            let right = count - 1 - column
            let candidate = min(requested, column == 0 ? requested : anchor / Double(column),
                                right == 0 ? requested : (end - anchor) / Double(right))
            if candidate > step || (candidate == step && abs(column - middle) < abs(selected - middle)) {
                selected = column
                step = candidate
            }
        }
        focus = selected
        spacing = step
        times = (0..<count).map { min(end, max(0, anchor + Double($0 - selected) * step)) }
    }

    /// The common clock is sampled once, not advanced from the last PTS of each camera.
    /// A step can therefore repeat a long-held VFR picture without drifting relative to its peer.
    static func picture(at time: Double, duration: Double, index: FrameIndex) -> Int? {
        guard time.isFinite, time >= 0, time < duration, index.isExact, index.frameCount > 0 else { return nil }
        // The same instant represented as start + k / 6 can round one ULP below PTS * timeBase.
        let inclusive = min(duration.nextDown, time.nextUp)
        let frame = index.frameNumber(before: inclusive.nextUp)
        return index.seconds(forFrame: frame) <= inclusive ? frame : nil
    }
}
