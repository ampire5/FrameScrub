import Foundation
import Testing
@testable import FrameScrubCore

@Suite struct PreviewWorkQueueTests {
    @Test func hoverAndVisibleFilmPrecedeReviewAndSpeculativeWork() throws {
        let queue = PreviewWorkQueue(limit: 2)
        let cache = try ReadCache(url: Fixtures.url(Fixtures.h264), budgetBytes: 0)
        let release = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        let order = Locked<[PreviewWorkQueue.Priority]>([])
        let yielded = Locked(false)
        queue.submit(owner: UUID(), cache: cache, policy: .local, priority: .visible) { flag in
            _ = release.wait(timeout: .now() + 5)
            yielded.mutate { $0 = flag.isCancelled }
        }
        let priorities: [PreviewWorkQueue.Priority] = [.prewarm, .analysis, .visible, .filmstrip, .hover]
        for priority in priorities {
            queue.submit(owner: UUID(), cache: cache, policy: .local, priority: priority) { _ in
                order.mutate { $0.append(priority) }
                if priority == .prewarm { finished.signal() }
            }
        }
        release.signal()
        #expect(finished.wait(timeout: .now() + 5) == .success)
        #expect(yielded.value)
        #expect(order.value == [.hover, .filmstrip, .visible, .analysis, .prewarm])
    }

    @Test func priorityCoalescingAndCancellationAtCapacity() throws {
        let queue = PreviewWorkQueue(limit: 1)
        let first = try ReadCache(url: Fixtures.url(Fixtures.h264), budgetBytes: 0)
        let second = try ReadCache(url: Fixtures.url(Fixtures.vfr), budgetBytes: 0)
        let release = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        let order = Locked<[String]>([])
        queue.submit(owner: UUID(), cache: first, policy: .local, priority: .analysis) { flag in
            _ = release.wait(timeout: .now() + 5)
            order.mutate { $0.append(flag.isCancelled ? "yielded" : "completed") }
        }
        queue.submit(owner: UUID(), cache: second, policy: .local, priority: .analysis) { _ in
            order.mutate { $0.append("analysis") }
            finished.signal()
        }
        let grid = UUID()
        let closed = UUID()
        for owner in [grid, closed] {
            queue.submit(owner: owner, cache: second, policy: .local, priority: .visible) { _ in
                order.mutate { $0.append("obsolete") }
            }
        }
        #expect(queue.cancel(owner: closed))
        #expect(!queue.cancel(owner: closed))
        queue.submit(owner: grid, cache: second, policy: .local, priority: .visible) { _ in
            order.mutate { $0.append("latest") }
        }
        release.signal()
        #expect(finished.wait(timeout: .now() + 5) == .success)
        #expect(order.value == ["yielded", "latest", "analysis"])
    }

    @Test(arguments: [false, true])
    func conflictsSerializeWhileAnUnrelatedLocalJobCanRun(network: Bool) throws {
        let queue = PreviewWorkQueue(limit: 2)
        let first = try ReadCache(url: Fixtures.url(Fixtures.h264), budgetBytes: 0)
        let conflict = network ? try ReadCache(url: Fixtures.url(Fixtures.vfr), budgetBytes: 0) : first
        let policy: NetworkPolicy = network ? .network : .local
        let local = try ReadCache(url: Fixtures.url(Fixtures.h264), budgetBytes: 0)
        let release = DispatchSemaphore(value: 0)
        let independent = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        let order = Locked<[String]>([])
        queue.submit(owner: UUID(), cache: first, policy: policy, priority: .analysis) { flag in
            _ = release.wait(timeout: .now() + 5)
            order.mutate { $0.append(flag.isCancelled ? "yielded" : "completed") }
        }
        queue.submit(owner: UUID(), cache: conflict, policy: policy, priority: .visible) { _ in
            order.mutate { $0.append("preview") }
            finished.signal()
        }
        queue.submit(owner: UUID(), cache: local, policy: .local, priority: .visible) { _ in
            order.mutate { $0.append("independent") }
            independent.signal()
        }
        let concurrent = independent.wait(timeout: .now() + 5)
        release.signal()
        #expect(concurrent == .success)
        #expect(finished.wait(timeout: .now() + 5) == .success)
        #expect(order.value == ["independent", "yielded", "preview"])
    }
}
