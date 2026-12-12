/// A selection on an original source, with an exclusive end.
public struct HighlightSpan: Equatable, Sendable {
    public let id: Int
    public let start: Double
    public let end: Double
    public let eventTime: Double?

    public init?(id: Int, start: Double, end: Double, eventTime: Double? = nil) {
        guard id >= 0, start.isFinite, end.isFinite, start >= 0, end > start else { return nil }
        if let eventTime, !(start <= eventTime && eventTime < end) { return nil }
        self.id = id
        self.start = start
        self.end = end
        self.eventTime = eventTime
    }

    public var range: Range<Double> { start..<end }
}

/// A chronologically ordered review of one version of an original source.
public struct HighlightPlan: Equatable, Sendable {
    public let source: VirtualCutSource
    public let sourceDuration: Double
    public let spans: [HighlightSpan]
    public let timeline: VirtualCutTimeline

    public init?(source: VirtualCutSource, duration: Double, spans: [HighlightSpan]) {
        guard duration.isFinite, duration > 0, duration <= Double(Int32.max),
              !spans.isEmpty, spans.count <= VirtualCutTimeline.maximumRanges else { return nil }
        var previousEnd = 0.0
        for span in spans {
            guard span.start >= previousEnd, span.end <= duration else { return nil }
            previousEnd = span.end
        }
        guard let timeline = VirtualCutTimeline(ranges: spans.map({
            VirtualCutRange(id: String($0.id), source: source, start: $0.start, end: $0.end)
        })) else { return nil }
        self.source = source
        self.sourceDuration = duration
        self.spans = spans
        self.timeline = timeline
    }

    public var duration: Double { timeline.duration }

    public func location(at time: Double) -> VirtualCutTimeline.Location? { timeline.location(at: time) }

    public func programTime(spanIndex: Int, sourceTime: Double) -> Double? {
        guard timeline.spans.indices.contains(spanIndex), sourceTime.isFinite else { return nil }
        let span = timeline.spans[spanIndex]
        return min(span.cutEnd.nextDown, max(span.cutStart, span.cutStart + (sourceTime - span.sourceStart)))
    }

    public func spanIndex(atSourceTime time: Double) -> Int? {
        guard time.isFinite else { return nil }
        var lo = 0, hi = spans.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if time < spans[mid].end { hi = mid } else { lo = mid + 1 }
        }
        return lo < spans.count && spans[lo].start <= time ? lo : nil
    }

    /// Align a review to an exact source index. A selection without a PTS uses the picture already
    /// visible at its start if that picture is available inside the permitted region.
    public func snapped(to index: FrameIndex, within bounds: Range<Double>? = nil) -> HighlightPlan? {
        guard index.isExact, index.frameCount > 0 else { return nil }
        let lower = max(0, bounds?.lowerBound ?? 0)
        let upper = min(sourceDuration, bounds?.upperBound ?? sourceDuration)
        guard lower.isFinite, upper.isFinite, lower < upper else { return nil }
        var result: [HighlightSpan] = []
        result.reserveCapacity(spans.count)
        for span in spans {
            let start = max(span.start, lower)
            let end = min(span.end, upper)
            guard start < end else { continue }
            let floor = index.frameNumber(before: start.nextUp)
            let floorTime = index.seconds(forFrame: floor)
            // `frameNumber(before:)` clamps when the boundary is before the first picture.
            let ceiling = floorTime < start ? floor + 1 : floor
            let hasPicture = ceiling < index.frameCount && index.seconds(forFrame: ceiling) < end
            let first = hasPicture ? ceiling : floor
            let firstTime = index.seconds(forFrame: first)
            guard firstTime >= max(lower, result.last?.end ?? lower), firstTime < end else { continue }

            let last = index.frameNumber(before: end)
            let nextTime = last + 1 < index.frameCount ? index.seconds(forFrame: last + 1) : sourceDuration
            let finalEnd = min(upper, nextTime)
            let eventTime = span.eventTime.flatMap { firstTime <= $0 && $0 < finalEnd ? $0 : nil }
            if let bound = HighlightSpan(id: span.id, start: firstTime, end: finalEnd, eventTime: eventTime) {
                result.append(bound)
            }
        }
        return HighlightPlan(source: source, duration: sourceDuration, spans: result)
    }
}
