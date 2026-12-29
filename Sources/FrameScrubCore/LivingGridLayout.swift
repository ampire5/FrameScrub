import Foundation

/// The grid owns a source-time viewport or a page of authored plan spans.
public struct LivingGridLayout: Sendable {
    public struct Span: Equatable, Sendable {
        public let id: Int
        public let range: Range<Double>

        public init(id: Int, range: Range<Double>) {
            self.id = id
            self.range = range
        }
    }

    public struct Cell: Equatable, Sendable {
        public let range: Range<Double>
        public let target: Double
        public let spanID: Int?
        public let canZoom: Bool

        public init(range: Range<Double>, target: Double, spanID: Int?, canZoom: Bool) {
            self.range = range
            self.target = target
            self.spanID = spanID
            self.canZoom = canZoom
        }
    }

    public let duration: Double
    public private(set) var range: Range<Double>
    public private(set) var focus: Double
    private let spans: [Span]?
    private var programAnchor: Int
    private var levels: [(range: Range<Double>, focus: Double)] = []

    public init?(duration: Double, focus: Double, spans: [Span]? = nil) {
        guard duration.isFinite, duration > 0 else { return nil }
        if let spans {
            guard !spans.isEmpty, spans.allSatisfy({
                $0.range.lowerBound >= 0 && $0.range.upperBound <= duration && !$0.range.isEmpty
            }), zip(spans, spans.dropFirst()).allSatisfy({ $0.range.upperBound <= $1.range.lowerBound }) else { return nil }
        }
        self.duration = duration
        self.spans = spans
        range = 0..<duration
        let center = focus.isFinite ? min(max(focus, 0), duration.nextDown) : 0
        self.focus = center
        programAnchor = spans?.firstIndex(where: { $0.range.upperBound > center }) ?? max(0, (spans?.count ?? 1) - 1)
    }

    public var canGoBack: Bool { !levels.isEmpty }
    public var isProgram: Bool { spans != nil }

    public mutating func select(_ seconds: Double) {
        guard seconds.isFinite else { return }
        focus = min(max(seconds, 0), duration.nextDown)
    }

    /// A ruler jump keeps the current time scale, including at the file edges.
    public mutating func center(on seconds: Double) {
        guard !isProgram, seconds.isFinite else { return }
        select(seconds)
        let width = range.upperBound - range.lowerBound
        let start = min(max(0, focus - width / 2), duration - width)
        range = start..<min(duration, start + width)
    }

    public func selected(in cells: [Cell]) -> Int? {
        cells.firstIndex { $0.range.contains(focus) } ?? cells.indices.min {
            abs(cells[$0].target - focus) < abs(cells[$1].target - focus)
        }
    }

    public func pageInfo(capacity: Int) -> (page: Int, count: Int)? {
        guard let spans, capacity > 0 else { return nil }
        let capacity = min(capacity, 60)
        return (programAnchor / capacity + 1, (spans.count - 1) / capacity + 1)
    }

    public func cells(capacity: Int, index: FrameIndex?) -> [Cell] {
        guard capacity > 0 else { return [] }
        let capacity = min(capacity, 60)
        if let spans {
            let start = (programAnchor / capacity) * capacity
            return spans[start..<min(start + capacity, spans.count)].map {
                Cell(range: $0.range, target: $0.range.lowerBound, spanID: $0.id, canZoom: false)
            }
        }
        if let index, index.isExact {
            let lower = firstFrame(atOrAfter: range.lowerBound, in: index)
            let upper = firstFrame(atOrAfter: range.upperBound, in: index)
            if upper - lower <= capacity {
                return (lower..<upper).map { frame in
                    let start = frame == lower ? range.lowerBound : index.seconds(forFrame: frame)
                    let end = frame + 1 == upper ? range.upperBound : index.seconds(forFrame: frame + 1)
                    return Cell(range: start..<end, target: index.seconds(forFrame: frame), spanID: nil, canZoom: false)
                }
            }
        }
        let count = min(capacity, max(1, index?.frameCount ?? capacity))
        let step = (range.upperBound - range.lowerBound) / Double(count)
        return (0..<count).compactMap { offset in
            let start = range.lowerBound + Double(offset) * step
            let end = offset == count - 1 ? range.upperBound : range.lowerBound + Double(offset + 1) * step
            guard end > start else { return nil }
            let bounds = start..<end
            let desired = bounds.contains(focus) ? focus : start + (end - start) / 2
            guard let index, index.isExact else {
                return Cell(range: bounds, target: desired, spanID: nil, canZoom: count > 1)
            }
            let lower = firstFrame(atOrAfter: start, in: index)
            let upper = firstFrame(atOrAfter: end, in: index)
            guard lower < upper else { return nil }
            let candidate = firstFrame(atOrAfter: desired.nextUp, in: index) - 1
            let frame = min(max(candidate, lower), upper - 1)
            return Cell(range: bounds, target: index.seconds(forFrame: frame), spanID: nil, canZoom: upper - lower > 1)
        }
    }

    @discardableResult
    public mutating func zoom(to cell: Cell) -> Bool {
        guard !isProgram, cell.canZoom, cell.range != range,
              cell.range.lowerBound >= range.lowerBound, cell.range.upperBound <= range.upperBound else { return false }
        // Keep the pointed time at the same fraction of the viewport. A step is
        // independent of density (formerly one step could jump straight to 60×).
        let anchor = cell.range.contains(focus) ? focus : cell.target
        let start = anchor - (anchor - range.lowerBound) / 1.5
        let end = anchor + (range.upperBound - anchor) / 1.5
        guard start < end, end - start < range.upperBound - range.lowerBound,
              start <= anchor, anchor < end else { return false }
        levels.append((range, focus))
        range = start..<end
        focus = anchor
        return true
    }

    @discardableResult
    public mutating func back() -> Bool {
        guard let prior = levels.popLast() else { return false }
        range = prior.range
        focus = prior.focus
        return true
    }

    @discardableResult
    public mutating func pan(rows: Int, columns: Int, capacity: Int) -> Bool {
        guard rows != 0, columns > 0, capacity > 0 else { return false }
        let capacity = min(capacity, 60)
        if let spans, let info = pageInfo(capacity: capacity) {
            let shift = min(max(rows, -info.count), info.count)
            let page = min(max(1, info.page + shift), info.count)
            guard page != info.page else { return false }
            programAnchor = (page - 1) * capacity
            focus = spans[programAnchor].range.lowerBound
            return true
        }
        let width = range.upperBound - range.lowerBound
        let shift = width * Double(min(columns, capacity)) / Double(capacity) * Double(rows)
        let proposed = range.lowerBound + shift
        let last = max(0, duration - width)
        let tolerance = 4 * duration.ulp
        let start = proposed <= tolerance ? 0 : proposed >= last - tolerance ? last : proposed
        guard start != range.lowerBound else { return false }
        focus = min(max(0, focus + start - range.lowerBound), duration.nextDown)
        range = start..<min(duration, start + width)
        return true
    }

    private func firstFrame(atOrAfter seconds: Double, in index: FrameIndex) -> Int {
        var lower = 0
        var upper = index.frameCount
        while lower < upper {
            let mid = lower + (upper - lower) / 2
            if index.seconds(forFrame: mid) < seconds { lower = mid + 1 }
            else { upper = mid }
        }
        return lower
    }
}
