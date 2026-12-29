import Foundation

public struct ActivityProjection: Sendable, Equatable {
    public struct Column: Sendable, Equatable {
        public fileprivate(set) var coverage: Double = 0
        public fileprivate(set) var intensity: Double = 0
        public fileprivate(set) var peak: ActivityPeak?
    }

    public let range: Range<Double>
    public let columns: [Column]
}

extension ActivityMap {
    public func projection(in range: Range<Double>, columns count: Int) -> ActivityProjection {
        let start = max(0, min(duration, range.lowerBound))
        let end = max(start, min(duration, range.upperBound))
        let visible = start..<end
        guard start < end, count > 0 else { return ActivityProjection(range: visible, columns: []) }
        let width = (end - start) / Double(count)
        guard width > 0 else { return ActivityProjection(range: visible, columns: []) }

        func column(at time: Double) -> Int {
            if time <= start { return 0 }
            if time >= end { return count - 1 }
            return min(count - 1, Int((time - start) / width))
        }

        var columns = Array(repeating: ActivityProjection.Column(), count: count)
        for interval in measured where interval.overlaps(visible) {
            let lower = max(start, interval.lowerBound)
            let upper = min(end, interval.upperBound)
            for index in column(at: lower)...column(at: upper) {
                let columnStart = start + Double(index) * width
                let overlap = max(0, min(upper, columnStart + width) - max(lower, columnStart))
                columns[index].coverage = min(1, columns[index].coverage + overlap / width)
            }
        }
        for sample in samples where sample.range.overlaps(visible) {
            let lower = max(start, sample.range.lowerBound)
            let upper = min(end, sample.range.upperBound)
            for index in column(at: lower)...column(at: max(lower, upper.nextDown)) {
                columns[index].intensity = max(columns[index].intensity, sample.score)
            }
        }
        for peak in peaks where peak.time >= start && peak.time <= end {
            let index = column(at: peak.time)
            if columns[index].peak.map({ $0.score < peak.score }) ?? true {
                columns[index].peak = peak
            }
        }
        return ActivityProjection(range: visible, columns: columns)
    }
}
