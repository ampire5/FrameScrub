import Foundation

public enum FlowPlanner {
    private struct Bucket {
        let baseline: HighlightSpan
        let range: Range<Double>
        var peak: ActivityPeak?
        var length: Double
        let mayLend: Bool
    }

    /// Redistribute a Pulse plan within its original coverage areas using a fixed activity snapshot.
    /// Bounds match the region used for the Pulse baseline, such as a selected part of the source.
    public static func plan(baseline: HighlightPlan, activity: ActivityMap,
                            within region: Range<Double>? = nil) -> HighlightPlan {
        let sourceRange = region ?? 0..<baseline.sourceDuration
        guard activity.duration == baseline.sourceDuration, !activity.peaks.isEmpty,
              sourceRange.lowerBound >= 0, sourceRange.upperBound <= baseline.sourceDuration,
              let first = baseline.spans.first, let last = baseline.spans.last,
              sourceRange.lowerBound <= first.start, sourceRange.upperBound >= last.end else { return baseline }
        // A continuous review already includes every event in the requested region.
        if first.range == sourceRange { return baseline }

        var buckets: [Bucket] = []
        var lower = sourceRange.lowerBound
        var peakIndex = 0
        for (index, span) in baseline.spans.enumerated() {
            let upper: Double
            if baseline.spans.indices.contains(index + 1) {
                let nextStart = baseline.spans[index + 1].start
                upper = span.end + (nextStart - span.end) / 2
            } else {
                upper = sourceRange.upperBound
            }
            let range = lower..<upper
            let candidate = bestPeak(in: range, activity: activity, index: &peakIndex)
            let possibleDonor = candidate == nil && activity.coverage(in: range) >= 0.8
            buckets.append(Bucket(baseline: span, range: range, peak: candidate, length: span.end - span.start,
                                  mayLend: possibleDonor))
            lower = upper
        }
        var scored: [(index: Int, strength: Double)] = []
        for (index, bucket) in buckets.enumerated() {
            if let peak = bucket.peak { scored.append((index, score(peak))) }
        }
        scored.sort { first, second in
            if first.strength == second.strength { return first.index < second.index }
            return first.strength > second.strength
        }
        guard !scored.isEmpty else { return baseline }
        // Lend some time only from adjacent, well-measured calm areas. Their short checks stay in place.
        for (index, _) in scored {
            let bucket = buckets[index]
            let desired = min(4, bucket.range.upperBound - bucket.range.lowerBound)
            for neighbor in [index - 1, index + 1] {
                guard buckets.indices.contains(neighbor), buckets[neighbor].mayLend else { continue }
                let donor = buckets[neighbor]
                let reserve = (donor.baseline.end - donor.baseline.start) / 2
                let amount = min(max(0, desired - buckets[index].length), max(0, donor.length - reserve))
                buckets[index].length += amount
                buckets[neighbor].length -= amount
            }
        }
        let spans = buckets.map { bucket in
            let span = bucket.baseline
            if bucket.peak == nil, bucket.length == span.end - span.start { return span }
            let target = bucket.peak?.time ?? span.start + (span.end - span.start) / 2
            let context = bucket.peak == nil ? bucket.length / 2 : min(1.75, bucket.length * 0.7)
            let start = max(bucket.range.lowerBound, min(bucket.range.upperBound - bucket.length, target - context))
            let end = min(bucket.range.upperBound, start + bucket.length)
            return HighlightSpan(id: span.id, start: start, end: end, eventTime: bucket.peak?.time) ?? span
        }
        return HighlightPlan(source: baseline.source, duration: baseline.sourceDuration, spans: spans) ?? baseline
    }

    private static func bestPeak(in range: Range<Double>, activity: ActivityMap, index: inout Int) -> ActivityPeak? {
        var best: ActivityPeak?
        var bestScore = 0.25
        while activity.peaks.indices.contains(index), activity.peaks[index].time < range.upperBound {
            let candidate = activity.peaks[index]
            index += 1
            guard range.contains(candidate.time) else { continue }
            let strength = score(candidate)
            if strength > bestScore {
                best = candidate
                bestScore = strength
            }
        }
        return best
    }

    private static func score(_ peak: ActivityPeak) -> Double {
        let weight: Double
        switch peak.reason {
        case .pictureChange: weight = 1
        case .sceneCut: weight = 0.6
        case .lightingChange: weight = 0.2
        }
        let neighborhood = peak.range.upperBound - peak.range.lowerBound
        return peak.score * weight / max(1, neighborhood / 2)
    }
}
