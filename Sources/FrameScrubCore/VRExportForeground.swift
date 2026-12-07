import Foundation

/// A window's urgent source-picture request and its submitted foreground GPU work.
/// Only utility export workers wait. Playback and Metal callbacks publish state and wake them.
public final class VRExportForeground: @unchecked Sendable {
    private let condition = NSCondition()
    private var waitingForPicture = false
    private var projections = 0
    private var waiters = 0

    public init() {}

    func setWaitingForPicture(_ waiting: Bool) {
        condition.withLock {
            guard waitingForPicture != waiting else { return }
            waitingForPicture = waiting
            if !waiting, projections == 0 { condition.broadcast() }
        }
    }

    public func beginProjection() { condition.withLock { projections += 1 } }

    public func endProjection() {
        condition.withLock {
            projections -= 1
            if projections == 0, !waitingForPicture { condition.broadcast() }
        }
    }

    /// Waiters also wake when their own export is cancelled, even if the player remains busy.
    func wakeWaiters() { condition.withLock { condition.broadcast() } }

    var waiterCount: Int { condition.withLock { waiters } }

    func waitForTurn(untilCancelled flag: CancellationFlag) -> Bool {
        condition.withLock {
            if (waitingForPicture || projections > 0), !flag.isCancelled {
                waiters += 1
                defer { waiters -= 1 }
                while (waitingForPicture || projections > 0), !flag.isCancelled { condition.wait() }
            }
            return !flag.isCancelled
        }
    }
}
