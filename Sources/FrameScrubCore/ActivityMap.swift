import Foundation

/// A signature's actual frame time, in seconds from the source's start.
public struct ActivityFrame: Sendable {
    public let time: Double
    public let signature: SceneSignature

    public init(time: Double, signature: SceneSignature) {
        self.time = time
        self.signature = signature
    }
}

public enum ActivityReason: Sendable, Equatable {
    case pictureChange
    case sceneCut
    case lightingChange
}

/// The comparison measures a half-open source interval. The event, when significant,
/// is pinned to the PTS of the second picture.
public struct ActivitySample: Sendable, Equatable {
    public let range: Range<Double>
    public let score: Double
    public let reason: ActivityReason
    public var time: Double { range.upperBound }

    public init?(start: Double, end: Double, score: Double, reason: ActivityReason) {
        guard start.isFinite, end.isFinite, start >= 0, end > start,
              score.isFinite, (0...1).contains(score) else { return nil }
        self.range = start..<end
        self.score = score
        self.reason = reason
    }

    public static func compare(_ earlier: ActivityFrame, _ later: ActivityFrame,
                               maximumGap: Double) -> ActivitySample? {
        let elapsed = later.time - earlier.time
        guard elapsed > 0, elapsed <= maximumGap else { return nil }
        let difference = earlier.signature.difference(later.signature)
        // The scene signature's existing tests use 16 levels to tolerate faint changes.
        let changedShare = earlier.signature.changedShare(later.signature, noise: 16)
        let cutDifference = SceneCutDetector.defaultThreshold
        let isLighting = changedShare >= 0.65 && uniformLightingChange(earlier.signature, later.signature)
        let reason: ActivityReason
        let score: Double
        if isLighting {
            reason = .lightingChange
            score = min(0.18, difference / 255)
        } else {
            let isCut = difference >= cutDifference && changedShare >= 0.65
            reason = isCut ? .sceneCut : .pictureChange
            // Discount a long comparison so the same displacement over more time differs
            // from a brief change. Do not amplify tiny VFR time steps or attenuate a cut.
            let rate = isCut ? 1 : min(1.4, max(0.6, sqrt(0.5 / elapsed)))
            let strength = min(1, difference / (cutDifference * 2))
            score = min(1, sqrt(changedShare) * (0.45 + 0.55 * strength) * rate)
        }
        return ActivitySample(start: earlier.time, end: later.time, score: score, reason: reason)
    }

    private static func uniformLightingChange(_ first: SceneSignature, _ second: SceneSignature) -> Bool {
        let differences = zip(first.rgb, second.rgb)
        let offset = Double(differences.reduce(0) { $0 + Int($1.1) - Int($1.0) }) / Double(first.rgb.count)
        guard abs(offset) >= 16 else { return false }
        // Compare against a shift clipped to the display range so clipped highlights and
        // shadows from the same exposure change do not look like localized movement.
        let matching = differences.reduce(into: 0) { count, bytes in
            let shifted = min(255, max(0, Double(bytes.0) + offset))
            if abs(Double(bytes.1) - shifted) <= max(12, abs(offset) * 0.3) { count += 1 }
        }
        return Double(matching) >= 0.8 * Double(first.rgb.count)
    }
}

public struct ActivityPeak: Sendable, Equatable {
    /// Covered neighbourhood of the grouped comparison, in source seconds.
    public let range: Range<Double>
    public let time: Double
    public let score: Double
    public let reason: ActivityReason
}

/// An immutable snapshot of the measured intervals. An omitted interval is unknown.
public struct ActivityMap: Sendable, Equatable {
    public let duration: Double
    public let samples: [ActivitySample]
    public let peaks: [ActivityPeak]
    let measured: [Range<Double>]

    public init(duration: Double, samples: [ActivitySample]) {
        let duration = duration.isFinite ? max(0, duration) : 0
        self.duration = duration
        let samples = samples
            .filter { $0.range.upperBound <= duration }
            .sorted { ($0.range.lowerBound, $0.range.upperBound) < ($1.range.lowerBound, $1.range.upperBound) }
        self.samples = samples
        var merged: [Range<Double>] = []
        for sample in samples {
            let range = sample.range
            if let last = merged.last, range.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(range.upperBound, last.upperBound)
            } else {
                merged.append(range)
            }
        }
        measured = merged
        peaks = Self.groupPeaks(samples, measured: merged)
    }

    public var coverage: Double { coverage(in: 0..<duration) }

    public func coverage(in range: Range<Double>) -> Double {
        let start = max(0, range.lowerBound)
        let end = min(duration, range.upperBound)
        guard end > start else { return 0 }
        var first = 0
        var limit = measured.count
        while first < limit {
            let middle = (first + limit) / 2
            if measured[middle].upperBound <= start { first = middle + 1 }
            else { limit = middle }
        }
        var seconds = 0.0
        for interval in measured[first...] {
            guard interval.lowerBound < end else { break }
            seconds += min(interval.upperBound, end) - max(interval.lowerBound, start)
        }
        return min(1, seconds / (end - start))
    }

    public func previousPeak(before time: Double) -> ActivityPeak? {
        peaks.last { $0.time < time }
    }

    public func nextPeak(after time: Double) -> ActivityPeak? {
        peaks.first { $0.time > time }
    }

    private static func groupPeaks(_ samples: [ActivitySample], measured: [Range<Double>]) -> [ActivityPeak] {
        var result: [ActivityPeak] = []
        var group: ActivityPeak?
        var interval = 0
        var lastEvent = -Double.infinity
        let candidates = samples.filter { $0.score >= 0.25 }.sorted { $0.time < $1.time }
        for sample in candidates {
            let oldInterval = interval
            while measured[interval].upperBound < sample.time { interval += 1 }
            if let previous = group, oldInterval == interval, sample.time <= lastEvent + 0.75 {
                let better = sample.score > previous.score
                let start = min(previous.range.lowerBound, sample.range.lowerBound)
                group = ActivityPeak(range: start..<sample.time,
                                     time: better ? sample.time : previous.time,
                                     score: better ? sample.score : previous.score,
                                     reason: better ? sample.reason : previous.reason)
            } else {
                if let previous = group { result.append(previous) }
                group = ActivityPeak(range: sample.range, time: sample.time, score: sample.score, reason: sample.reason)
            }
            lastEvent = sample.time
        }
        if let group { result.append(group) }
        return result
    }
}
