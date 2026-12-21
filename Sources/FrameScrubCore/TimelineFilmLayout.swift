import Foundation

/// Sample times and on-screen geometry for the full filmstrip.
public struct TimelineFilmLayout: Sendable {
    public static let maximumCells = 65
    // Reserve the extra row even when collapsed so toggling it never displaces the base samples.
    public static let maximumExpansionCells = 11
    public static let maximumOutsideDensity = 8.0
    public struct Cell: Sendable {
        public let id: Int64
        public let offset: Double
        public let width: Double
        public let seconds: Double?
        public let cropped: Bool
        public let cropAmount: Double
        public var height: Double? = nil
        public var isDetail = false
        public var isHoverDetail = false
    }
    public let mode: TimelineFilmMode
    public let lens: TimelineProjection
    public let fullWidth: Double
    public let cells: [Cell]
    public var playheadOffset: Double { lens.focusOffset }
    public let usesFocusSamples: Bool
    public let hoverAnchorID: Int64?
    private let focusHeight: Double
    private let focusAspect: Double

    public init(width: Double, height: Double, aspect: Double, duration: Double, center: Double,
                secondsPerThumbnail: Double, focusFraction: Double, cropStrength: Double, mode: TimelineFilmMode = .lens,
                magnification: Double = 2.75, outsideDensity: Double = 2.75, usesFocusSamples: Bool = false) {
        let width = width.isFinite ? max(0, width) : 0
        let height = height.isFinite && height > 0 ? height : 48
        let aspect = aspect.isFinite && aspect > 0 ? aspect : 16.0 / 9
        let duration = duration.isFinite ? max(0, duration) : 0
        let center = center.isFinite ? min(duration, max(0, center)) : 0
        let crop = cropStrength.isFinite ? min(1, max(0, cropStrength)) : 0.7
        let seconds = secondsPerThumbnail.isFinite ? min(30, max(0.1, secondsPerThumbnail)) : 1
        let focus = focusFraction.isFinite ? min(0.75, max(0.08, focusFraction)) : 0.3
        let magnification = magnification.isFinite ? min(3.8, max(1, magnification)) : 2.75
        let density = outsideDensity.isFinite ? min(Self.maximumOutsideDensity, max(0.5, outsideDensity)) : 2.75
        self.mode = mode
        self.usesFocusSamples = usesFocusSamples && mode == .lens
        hoverAnchorID = nil
        focusHeight = height
        focusAspect = aspect
        fullWidth = min(width, max(1, height * aspect + 2))
        let wanted = max(1, fullWidth / density)
        let count = min(Self.maximumCells, max(3, Int(ceil(min(Double(Self.maximumCells), width / wanted)))))
        let base = mode == .segment ? max(width / Double(Self.maximumCells - 2), wanted) : width / Double(count)
        if self.usesFocusSamples, width > 0, duration > 0 {
            cells = Self.focusCells(width: width, height: height, aspect: aspect, duration: duration, center: center,
                                    interval: seconds, fraction: focus, magnification: magnification, density: density)
            lens = TimelineProjection(focusCells: cells, duration: duration, center: center, width: width,
                                      magnification: magnification)
            return
        }
        lens = TimelineProjection(mode: mode, duration: duration, center: center, width: width, baseWidth: base,
            interval: seconds, magnification: magnification, focusFraction: focus)
        guard width > 0, duration > 0 else { cells = []; return }
        let projection = lens, full = fullWidth
        func cell(_ id: Int64, left: Double, right: Double, time: Double?) -> Cell? {
            let l = projection.position(forBaseline: max(-width / 2, left))
            let r = projection.position(forBaseline: min(width / 2, right))
            guard r - l > 1e-9 else { return nil }
            return Cell(id: id, offset: (l + r) / 2, width: r - l, seconds: time,
                        cropped: crop > 0 && r - l < full - 0.5, cropAmount: crop)
        }
        var result: [Cell] = []
        if mode == .segment {
            let phase = center / seconds
            let first = Int64(min(Double(Int64.max / 4), max(0, floor(phase)))) - Int64(Self.maximumCells)
            // At most 63 baseline cells cross the viewport, plus its two partial edge cells.
            let start = max(first, Int64(min(Double(Int64.max / 4), max(Double(Int64.min / 4),
                floor(phase - width / 2 / max(1e-9, base) - 0.5)))))
            for step in 0..<(Self.maximumCells + 2) {
                let id = start + Int64(step)
                let x = (Double(id) - phase) * base
                if x - base / 2 >= width / 2 { break }
                guard x + base / 2 > -width / 2 else { continue }
                let time = Double(id) * seconds
                if let value = cell(id, left: x - base / 2, right: x + base / 2,
                    time: time >= 0 && time <= duration ? time : nil) { result.append(value) }
            }
        } else {
            for i in 0..<count {
                if let value = cell(Int64(i), left: -width / 2 + Double(i) * base,
                    right: -width / 2 + Double(i + 1) * base, time: Double(i) / Double(count - 1) * duration) {
                    result.append(value)
                }
            }
        }
        cells = result
    }
    public func cell(at offset: Double) -> Cell? {
        guard offset.isFinite else { return nil }
        if usesFocusSamples, !cells.isEmpty {
            let clamped = min(lens.halfWidth, max(-lens.halfWidth, offset))
            return cells.first { $0.width > 0 && clamped >= $0.offset - $0.width / 2 && clamped < $0.offset + $0.width / 2 }
                ?? cells.min { abs($0.offset - clamped) < abs($1.offset - clamped) }
        }
        return cells.first { offset >= $0.offset - $0.width / 2 && offset <= $0.offset + $0.width / 2 }
    }
    /// Mouse-wheel navigation follows the painted, loaded cells, not the video's keyframe index.
    public func stepSample(from time: Double, by steps: Int, available: Set<Double>, tolerance: Double = 0) -> Double? {
        guard time.isFinite, steps != 0 else { return nil }
        let times = cells.compactMap(\.seconds).filter { available.contains($0) }
        guard !times.isEmpty else { return nil }
        let epsilon = max(1, abs(time)) * 1e-10
        let tolerance = tolerance.isFinite ? max(0, tolerance) : 0
        let nearest = times.min { abs($0 - time) < abs($1 - time) }!
        let anchor = abs(nearest - time) <= tolerance + epsilon ? nearest : time
        if steps > 0 {
            guard let i = times.firstIndex(where: { $0 > anchor + epsilon }) else { return nil }
            return times[min(times.count - 1, i + min(times.count - 1, steps - 1))]
        }
        guard let i = times.lastIndex(where: { $0 < anchor - epsilon }) else { return nil }
        let distance = steps == Int.min ? times.count : min(times.count, -steps)
        return times[max(0, i - (distance - 1))]
    }
}

extension TimelineFilmLayout {
    private init(base: TimelineFilmLayout, cells: [Cell], anchor: Int64?) {
        mode = base.mode
        lens = TimelineProjection(focusCells: cells, duration: base.lens.duration, center: base.lens.center,
                                  width: base.lens.halfWidth * 2, magnification: base.lens.magnification)
        fullWidth = base.fullWidth
        self.cells = cells
        usesFocusSamples = base.usesFocusSamples
        hoverAnchorID = anchor
        focusHeight = base.focusHeight
        focusAspect = base.focusAspect
    }

    /// Playback can reuse the same tile geometry until the playhead crosses a sample boundary.
    public static func focusLayoutPhase(width: Double, duration: Double, center: Double, interval: Double) -> Double {
        guard duration > 0 else { return 0 }
        let count = width < 760 ? 3 : 5
        let interval = max(Double.leastNonzeroMagnitude, min(interval, duration / Double(count - 1)))
        if duration - center <= interval / 2 { return duration }
        return min(duration, max(0, (center / interval).rounded() * interval))
    }

    private static func focusCells(width: Double, height: Double, aspect: Double, duration: Double, center: Double,
                                   interval: Double, fraction: Double, magnification: Double, density: Double) -> [Cell] {
        let detailCount = width < 760 ? 3 : 5
        let interval = max(Double.leastNonzeroMagnitude, min(interval, duration / Double(detailCount - 1)))
        let nearest = (center / interval).rounded()
        let start = min(max(0, floor(duration / interval) - Double(detailCount - 1)),
                        max(0, nearest - Double(detailCount / 2)))
        var detail = (0..<detailCount).map { min(duration, (start + Double($0)) * interval) }
        if duration - center <= interval / 2 || duration - detail[detail.count - 1] < interval * 0.4 {
            detail[detail.count - 1] = duration
        }
        guard let peak = detail.indices.min(by: { abs(detail[$0] - center) < abs(detail[$1] - center) }) else { return [] }
        let profile = [1.0, 0.72, 0.48, 0.39, 0.34].map { 1 - (1 - $0) * (magnification - 1) / 1.75 }
        let weights = detail.indices.map { max(0.25, profile[abs($0 - peak)]) }
        let totalWeight = weights.reduce(0, +)
        let peakWidth = min(height * aspect + 2, width * min(0.75, fraction + 0.32) / totalWeight)
        let outsideWidth = width - peakWidth * totalWeight
        let outsideCount = max(3, Int(min(Double(maximumCells - maximumExpansionCells - detailCount - 2),
                                         (outsideWidth / max(24, 1.4 * (height * aspect + 2) / density)).rounded())))
        let anchors = (0..<outsideCount).map { Double($0) * (duration / Double(outsideCount - 1)) }
            .filter { $0 < detail[0] - interval * 0.4 || $0 > detail[detail.count - 1] + interval * 0.4 }
        let hasAnchors = !anchors.isEmpty
        let outsideCellWidth = outsideWidth / Double(max(1, anchors.count))
        let detailScale = hasAnchors ? peakWidth : width / totalWeight
        var edge = -width / 2
        let samples = (anchors.map { (time: $0, width: outsideCellWidth, detail: false) } +
            detail.indices.map { (time: detail[$0], width: weights[$0] * detailScale, detail: true) })
            .sorted { $0.time < $1.time }
        return samples.enumerated().map { index, sample in
            defer { edge += sample.width }
            let maximumHeight = sample.detail ? height : height * 0.58
            return Cell(id: Int64(index), offset: edge + sample.width / 2, width: sample.width, seconds: sample.time,
                        cropped: false, cropAmount: 0, height: min(maximumHeight, max(0, sample.width - 2) / aspect),
                        isDetail: sample.detail)
        }
    }

    /// The hover anchor retains its time and covers the pointer's original position. Each wing only
    /// spends the width on its side of the anchor. Neighbors are inserted once from the base samples.
    public func focusingHover(on id: Int64, at offset: Double) -> TimelineFilmLayout {
        guard usesFocusSamples, let slot = cells.firstIndex(where: { $0.id == id }), offset.isFinite,
              let seconds = cells[slot].seconds else { return self }
        let half = lens.halfWidth
        let width = half * 2
        let pointer = min(half, max(-half, offset))
        let peak = min(focusHeight * focusAspect + 2, width * 0.205)
        let anchor = cells[slot]
        var left = Array(cells[..<slot]), right = Array(cells[(slot + 1)...])
        func intermediary(with neighbor: Cell?, room: Double, count: Int, id: Int64) -> Cell? {
            guard let other = neighbor?.seconds, abs(other - seconds) > 0.04,
                  room > Double(count) * 24 + peak * 0.58 else { return nil }
            return Cell(id: id, offset: 0, width: peak * 0.55, seconds: other + (seconds - other) / 2,
                        cropped: false, cropAmount: 0, isDetail: true)
        }
        if let sample = intermediary(with: left.last, room: pointer + half, count: left.count, id: -1) {
            left.append(sample)
        }
        if let sample = intermediary(with: right.first, room: half - pointer, count: right.count, id: -2) {
            right.insert(sample, at: 0)
        }

        func budget(_ side: [Cell]) -> Double {
            side.reduce(0) { $0 + min($1.width, $1.isDetail ? peak * 0.8 : 36) }
        }
        let sidePadding = min(1, width * 0.001)
        let minLeft = min(-half + budget(left), pointer - sidePadding)
        let maxRight = max(half - budget(right), pointer + sidePadding)
        let low = left.isEmpty ? -half : max(-half, min(pointer - sidePadding,
                  max(minLeft, min(pointer - peak / 2, maxRight - peak))))
        let high = right.isEmpty ? half : min(half, max(pointer + sidePadding, min(maxRight, low + peak)))
        func resized(_ cell: Cell, edge: Double, width: Double, detail: Bool) -> Cell {
            let maximumHeight = detail || cell.isDetail ? focusHeight : focusHeight * 0.58
            return Cell(id: cell.id, offset: edge + width / 2, width: width, seconds: cell.seconds,
                        cropped: false, cropAmount: 0, height: min(maximumHeight, max(0, width - 2) / focusAspect),
                        isDetail: detail || cell.isDetail, isHoverDetail: detail)
        }
        func wing(_ side: [Cell], start: Double, end: Double, reversed: Bool) -> [Cell] {
            let weights = side.enumerated().map { i, cell in
                let distance = reversed ? side.count - i : i + 1
                if distance == 1 { return max(peak * 0.76, cell.width * 0.82) }
                if distance == 2 { return max(peak * 0.46, cell.width * 0.84) }
                return cell.width
            }
            let floors = weights.enumerated().map { i, weight in
                min(weight, side[i].isDetail ? peak * 0.86 : min(36, weight))
            }
            let floor = floors.reduce(0, +)
            let sum = weights.reduce(0, +)
            let room = end - start
            var edge = start
            return side.enumerated().map { i, cell in
                let w = room <= floor || sum == floor ? room * floors[i] / max(1e-9, floor)
                    : floors[i] + (weights[i] - floors[i]) * (room - floor) / (sum - floor)
                defer { edge += w }
                return resized(cell, edge: edge, width: w, detail: i == (reversed ? side.count - 1 : 0))
            }
        }
        let shaped = wing(left, start: -half, end: low, reversed: true) +
            [resized(anchor, edge: low, width: high - low, detail: true)] +
            wing(right, start: high, end: half, reversed: false)
        return Self(base: self, cells: shaped, anchor: id)
    }

    /// Draw and hit-test the same cells while the second lens opens. Newly inserted samples
    /// start at their previous neighbor's edge, while the anchor stays under the pointer.
    public func revealingHover(from original: TimelineFilmLayout, fraction: Double) -> TimelineFilmLayout {
        guard usesFocusSamples, fraction > 0 else { return original }
        guard fraction < 1 else { return self }
        let previous = Dictionary(uniqueKeysWithValues: original.cells.map { ($0.id, $0) })
        let half = lens.halfWidth
        let moving = cells.map { cell -> Cell in
            var startOffset = half, startWidth = 0.0, startHeight = 0.0
            if let from = previous[cell.id], from.seconds == cell.seconds {
                startOffset = from.offset
                startWidth = from.width
                startHeight = from.height ?? 0
            } else if let next = original.cells.first(where: { ($0.seconds ?? 0) > (cell.seconds ?? 0) }) {
                startOffset = next.offset - next.width / 2
            }
            func blend(_ start: Double, _ end: Double) -> Double { start + (end - start) * fraction }
            return Cell(id: cell.id, offset: blend(startOffset, cell.offset), width: blend(startWidth, cell.width),
                        seconds: cell.seconds, cropped: false, cropAmount: 0,
                        height: blend(startHeight, cell.height ?? 0), isDetail: cell.isDetail, isHoverDetail: cell.isHoverDetail)
        }
        return Self(base: self, cells: moving, anchor: hoverAnchorID)
    }

    /// Wheel refinement holds cell geometry and uses a bounded subdivision of the original neighbors.
    public func refiningHover(on id: Int64, by steps: Int) -> TimelineFilmLayout {
        guard usesFocusSamples, steps != 0, let slot = cells.firstIndex(where: { $0.id == id }),
              let initial = cells[slot].seconds else { return self }
        let steps = min(12, max(-12, steps))
        let low = slot > 0 ? cells[slot - 1].seconds ?? 0 : 0
        let high = slot + 1 < cells.count ? cells[slot + 1].seconds ?? lens.duration : lens.duration
        let room = steps < 0 ? initial - low : high - initial
        guard room > 0.000001 else { return self }
        var refined = cells
        let cell = refined[slot]
        refined[slot] = Cell(id: id, offset: cell.offset, width: cell.width,
                             seconds: initial + room * Double(steps) / 13, cropped: false, cropAmount: 0,
                             height: cell.height, isDetail: true, isHoverDetail: cell.isHoverDetail)
        return Self(base: self, cells: refined, anchor: hoverAnchorID)
    }
}
