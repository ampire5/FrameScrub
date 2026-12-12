import Foundation

/// Shared admission for timeline and Highlights. Reserve the player's ReadCache before a
/// decoder wraps it in its own cancellable PreviewByteSource. A mounted read can
/// finish late, so even a cancelled job owns its slot until its closure returns.
package final class PreviewWorkQueue: @unchecked Sendable {
    package enum Priority: Int, Sendable {
        case prewarm, analysis, visible, filmstrip, hover
    }

    // Same physical-core share and single network reader as the measured poster
    // worker pool (docs/bench/2026-10-26-posters.md). Each job decodes serially.
    package static let shared = PreviewWorkQueue(limit: RecentThumbnailer.localWorkers)

    private struct Job: Sendable {
        let owner: UUID
        let cache: ObjectIdentifier?
        let network: Bool
        let priority: Priority
        let run: @Sendable (CancellationFlag) -> Void
        let interrupted = CancellationFlag()

        func conflicts(with other: Job) -> Bool {
            owner == other.owner || (cache != nil && cache == other.cache) || (network && other.network)
        }
    }

    private let limit: Int
    private let lock = NSLock()
    private var running: [Job] = []
    private var waiting: [Job] = []

    init(limit: Int) { self.limit = max(1, limit) }

    /// Keep one pending job per scheduler. The scheduler owns its generation's
    /// cancellation; the separate interruption flag asks lower-priority work to yield.
    package func submit(owner: UUID, cache: ReadCache?, policy: NetworkPolicy, priority: Priority,
                        run: @escaping @Sendable (CancellationFlag) -> Void) {
        let job = Job(owner: owner, cache: cache.map(ObjectIdentifier.init), network: policy.isNetwork,
                      priority: priority, run: run)
        let previous = lock.withLock {
            let previous = removePending(owner)
            let slot = waiting.firstIndex { $0.priority.rawValue < priority.rawValue } ?? waiting.endIndex
            waiting.insert(job, at: slot)
            schedule()
            return previous
        }
        // Do not release client captures under the queue lock.
        withExtendedLifetime(previous) {}
    }

    /// True only when a waiting job was removed and thus cannot send a completion.
    @discardableResult package func cancel(owner: UUID) -> Bool {
        let removed = lock.withLock { removePending(owner) }
        return removed != nil
    }

    private func removePending(_ owner: UUID) -> Job? {
        guard let index = waiting.firstIndex(where: { $0.owner == owner }) else { return nil }
        return waiting.remove(at: index)
    }

    private func schedule() {
        var index = 0
        while index < waiting.count {
            let job = waiting[index]
            if let blocker = running.first(where: { $0.conflicts(with: job) }) {
                if job.priority.rawValue > blocker.priority.rawValue {
                    blocker.interrupted.cancel()
                }
                index += 1
                continue
            }
            if running.count >= limit {
                // At the global cap, only interrupt an unrelated analysis pass.
                // A different window's finite preview can finish its current job
                // without losing progress to repeated pointer movement.
                if job.priority.rawValue > Priority.analysis.rawValue {
                    running.first { $0.priority == .analysis }?.interrupted.cancel()
                }
                break
            }
            waiting.remove(at: index)
            running.append(job)
            DispatchQueue.global(qos: job.priority == .hover ? .userInitiated : .utility).async { [self] in
                autoreleasepool { job.run(job.interrupted) }
                lock.withLock {
                    running.removeAll { $0.owner == job.owner }
                    schedule()
                }
            }
        }
    }
}
