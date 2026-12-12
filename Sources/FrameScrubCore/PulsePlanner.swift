import Foundation

public enum PulsePlanner {
    public enum Failure: LocalizedError, Equatable, Sendable {
        case invalidParameters
        case spacingTooSmall(minimum: Double)
        case noPictures

        public var errorDescription: String? {
            switch self {
            case .invalidParameters: "Use positive, finite durations and a range inside the source."
            case let .spacingTooSmall(minimum):
                "Use a spacing of at least \(minimum.formatted(.number.precision(.significantDigits(1...5)).rounded(rule: .up))) s."
            case .noPictures: "No source pictures are available in this range."
            }
        }
    }

    /// Select a centered excerpt from each of a series of equally long source regions.
    public static func budget(source: VirtualCutSource, duration: Double, target: Double,
                              preferredLength: Double = 2, range: Range<Double>? = nil,
                              index: FrameIndex? = nil) throws -> HighlightPlan {
        let area = try region(duration: duration, range: range)
        guard target.isFinite, target > 0, preferredLength.isFinite, preferredLength > 0 else {
            throw Failure.invalidParameters
        }
        let extent = area.upperBound - area.lowerBound
        if target >= extent { return try plan(source, duration, [area], within: area, index: index) }

        var limit = VirtualCutTimeline.maximumRanges
        if let index, index.isExact {
            let afterLast = firstFrame(atOrAfter: area.upperBound, in: index)
            let first = firstFrame(atOrAfter: area.lowerBound, in: index)
            guard afterLast > first else { throw Failure.noPictures }
            limit = min(limit, afterLast - first)
        }
        let count = Int(min(max(1, (target / preferredLength).rounded()), Double(limit)))
        let length = target / Double(count)
        let positions = (0..<count).compactMap { step -> Range<Double>? in
            let bucketStart = area.lowerBound + extent * (Double(step) / Double(count))
            let bucketEnd = step + 1 == count ? area.upperBound
                : area.lowerBound + extent * (Double(step + 1) / Double(count))
            let center = area.lowerBound + extent * ((Double(step) + 0.5) / Double(count))
            let start = max(bucketStart, center - length / 2)
            let end = min(bucketEnd, center + length / 2)
            return start < end ? start..<end : nil
        }
        return try plan(source, duration, positions, within: area, index: index)
    }

    /// Select excerpts starting at the region's beginning, retaining a shorter final excerpt if needed.
    public static func interval(source: VirtualCutSource, duration: Double, spacing: Double,
                                length: Double, range: Range<Double>? = nil,
                                index: FrameIndex? = nil) throws -> HighlightPlan {
        let area = try region(duration: duration, range: range)
        guard spacing.isFinite, spacing > 0, length.isFinite, length > 0 else {
            throw Failure.invalidParameters
        }
        if length >= spacing { return try plan(source, duration, [area], within: area, index: index) }

        let extent = area.upperBound - area.lowerBound
        let limit = Double(VirtualCutTimeline.maximumRanges)
        guard area.lowerBound + spacing * limit >= area.upperBound else {
            throw Failure.spacingTooSmall(minimum: extent / limit)
        }
        let count = Int(min(limit, max(1, (extent / spacing).rounded(.up))))
        var positions: [Range<Double>] = []
        positions.reserveCapacity(count)
        for step in 0..<count {
            let start = area.lowerBound + Double(step) * spacing
            let next = area.lowerBound + Double(step + 1) * spacing
            let end = min(area.upperBound, next, start + length)
            if end > start { positions.append(start..<end) }
        }
        return try plan(source, duration, positions, within: area, index: index)
    }

    private static func region(duration: Double, range: Range<Double>?) throws -> Range<Double> {
        guard duration.isFinite, duration > 0, duration <= Double(Int32.max) else {
            throw Failure.invalidParameters
        }
        let area = range ?? 0..<duration
        guard area.lowerBound >= 0, area.upperBound <= duration, !area.isEmpty else {
            throw Failure.invalidParameters
        }
        return area
    }

    private static func firstFrame(atOrAfter time: Double, in index: FrameIndex) -> Int {
        guard index.frameCount > 0 else { return 0 }
        let frame = index.frameNumber(before: time)
        return index.seconds(forFrame: frame) >= time ? frame : frame + 1
    }

    private static func plan(_ source: VirtualCutSource, _ duration: Double, _ ranges: [Range<Double>],
                             within bounds: Range<Double>, index: FrameIndex?) throws -> HighlightPlan {
        guard !ranges.isEmpty else { throw Failure.noPictures }
        let spans = ranges.enumerated().compactMap {
            HighlightSpan(id: $0.offset, start: $0.element.lowerBound, end: $0.element.upperBound)
        }
        guard let plan = HighlightPlan(source: source, duration: duration, spans: spans) else {
            throw Failure.invalidParameters
        }
        if let index, index.isExact {
            guard let snapped = plan.snapped(to: index, within: bounds) else { throw Failure.noPictures }
            return snapped
        }
        return plan
    }
}
