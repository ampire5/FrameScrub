import CoreGraphics
import Foundation

/// Shared only by preview consumers of one open file/rotation. Stores actual decoded PTS, never estimated
/// sample times. A larger picture can serve a smaller request; a small source is recorded at its requested box
/// size so asking for a larger-than-native thumbnail does not decode it repeatedly.
public final class PreviewImagePool: @unchecked Sendable {
    enum Use { case warmup, timeline, review }
    private struct Entry {
        var use: Use
        let image: CGImage
        let widthPixels: Int
        var bytes: Int { image.bytesPerRow * image.height }
    }
    private let url: URL
    private let rotation: Int
    private let capacity: Int
    private let fullBudget: Int
    private var budget: Int
    private var preferred: Use = .timeline
    private let lock = NSLock()
    private var entries: [Int64: Entry] = [:]
    private var order: [Int64] = []
    private var bytes = 0

    // Formerly each provider kept 200 entries. Share that entry limit and cap pixel residency too:
    // 32 MiB bounds larger hover pictures too; see docs/bench/2026-10-31-filmstrip-readiness.md.
    public init(url: URL, rotationClockwise: Int, capacity: Int = 200, budgetBytes: Int = 32 * 1024 * 1024) {
        self.url = url
        rotation = rotationClockwise
        self.capacity = max(1, capacity)
        fullBudget = max(0, budgetBytes)
        budget = fullBudget
    }

    func matches(url: URL, rotationClockwise: Int) -> Bool { self.url == url && rotation == rotationClockwise }
    var count: Int { lock.withLock { entries.count } }

    var usedBytes: Int { lock.withLock { bytes } }
    var budgetBytes: Int { lock.withLock { budget } }

    /// The timeline and review tools borrow the entire image budget from one
    /// another. Never flush just because the user switched between them.
    func adapt(reviewing: Bool, visible: Bool, pressure: Double) {
        lock.withLock {
            preferred = reviewing ? .review : .timeline
            budget = !visible && pressure < 1 ? 0 : Int(Double(fullBudget) * pressure)
            trim()
        }
    }

    func contains(pts: Int64, widthPixels: Int) -> Bool {
        lock.withLock { entries[pts].map { $0.widthPixels >= widthPixels } ?? false }
    }

    func image(pts: Int64, widthPixels: Int, use: Use = .timeline) -> CGImage? {
        lock.withLock {
            guard let entry = entries[pts], entry.widthPixels >= widthPixels else { return nil }
            touch(pts, use: use)
            return entry.image
        }
    }

    /// Closest ready picture on the target side of an exact backward jump.
    /// Searches only the bounded in-memory entries and uses actual decoded PTS.
    public func seekPreview(url: URL, rotationClockwise: Int, index: FrameIndex,
                            frames: ClosedRange<Int>) -> (image: CGImage, frame: Int)? {
        guard matches(url: url, rotationClockwise: rotationClockwise), index.isExact,
              frames.lowerBound >= 0, frames.upperBound < index.frameCount else { return nil }
        let bounds = index.pts(forFrame: frames.lowerBound)...index.pts(forFrame: frames.upperBound)
        return lock.withLock {
            let eligible = entries.keys.lazy.filter { pts in
                bounds.contains(pts) && index.pts(forFrame: index.frameNumber(forPTS: pts)) == pts
            }
            guard let pts = eligible.min(),
                  let entry = entries[pts] else { return nil }
            let frame = index.frameNumber(forPTS: pts)
            touch(pts, use: preferred)
            return (entry.image, frame)
        }
    }

    func set(_ image: CGImage, pts: Int64, widthPixels: Int, use: Use = .timeline) {
        let cost = image.bytesPerRow * image.height
        lock.withLock {
            guard cost <= budget else { return }
            if let old = entries[pts] {
                guard old.widthPixels < widthPixels else { touch(pts, use: use); return }
                // A speculative upgrade must not displace an already useful image.
                if use == .warmup && old.use != .warmup { return }
                bytes -= old.bytes
            }
            let owner = entries[pts]?.use == preferred ? preferred : use
            entries[pts] = Entry(use: owner, image: image, widthPixels: widthPixels)
            bytes += cost
            touch(pts, use: use)
            trim()
        }
    }

    /// Least recently used within each class. At most 200 entries in the player.
    private func trim() {
        guard order.count > capacity || bytes > budget else { return }
        for kind in [Use.warmup, preferred == .review ? .timeline : .review, preferred] {
            for key in order {
                if entries.count <= capacity && bytes <= budget { break }
                guard let item = entries[key], item.use == kind else { continue }
                bytes -= item.bytes
                entries.removeValue(forKey: key)
            }
            order.removeAll { entries[$0] == nil }
            if order.count <= capacity && bytes <= budget { break }
        }
    }

    private func touch(_ pts: Int64, use: Use) {
        if use == .warmup && entries[pts]?.use != .warmup { return }
        if entries[pts]?.use != preferred { entries[pts]?.use = use }
        order.removeAll { $0 == pts }
        order.append(pts)
    }
}
