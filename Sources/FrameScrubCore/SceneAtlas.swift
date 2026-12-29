import Foundation

/// A sparse sample of the recording, not an inventory of every shot. Keep the same
/// 60-poster ceiling and 12-picture initial batch as the dense and living sheets.
public struct SceneAtlas: Sendable {
    public static let batchSize = 12

    /// Take one cell from each temporal band, then progressively fill the largest gaps.
    /// The common partition makes expansions disjoint, including short and VFR clips.
    public static func targets(duration: Double, time: Double, index: FrameIndex) -> [LivingGridLayout.Cell] {
        guard let layout = LivingGridLayout(duration: duration, focus: time), index.isExact,
              index.frameCount > 0 else { return [] }
        let cells = layout.cells(capacity: 60, index: index)
        guard cells.count > batchSize else { return cells }
        var bands = (0..<batchSize).map { band -> [Int] in
            let start = band * cells.count / batchSize
            let end = (band + 1) * cells.count / batchSize
            var slots = Array(start..<end)
            let first = slots.first(where: { cells[$0].range.contains(time) }) ?? slots[slots.count / 2]
            var order = [first]
            slots.removeAll { $0 == first }
            while !slots.isEmpty {
                func distance(_ slot: Int) -> Int { order.map { abs($0 - slot) }.min() ?? 0 }
                let best = slots.max { distance($0) < distance($1) }!
                order.append(best)
                slots.removeAll { $0 == best }
            }
            return order
        }
        var result: [LivingGridLayout.Cell] = []
        while result.count < cells.count {
            for i in bands.indices where !bands[i].isEmpty { result.append(cells[bands[i].removeFirst()]) }
        }
        return result
    }

    /// The first example stays the representative. New members match that example
    /// directly, so a sequence of small changes cannot chain unrelated scenes together.
    private var representatives: [SceneSignature] = []
    private var seen: Set<Int64> = []
    public init() {}

    /// Call on the preview worker. Stable group numbers let the UI append without reordering.
    public mutating func insert(pts: Int64, signature: SceneSignature) -> Int? {
        guard seen.insert(pts).inserted else { return nil }
        var nearest: Int?
        var best = SceneCutDetector.defaultThreshold
        for (i, candidate) in representatives.enumerated() {
            let distance = candidate.difference(signature)
            if distance < best {
                if distance == 0 { return i }
                nearest = i
                best = distance
            }
        }
        if let nearest { return nearest }
        representatives.append(signature)
        return representatives.count - 1
    }
}
