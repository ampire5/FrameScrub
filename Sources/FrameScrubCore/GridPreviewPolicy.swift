import Foundation

/// A request owns its cancellation signal independently of the player's shared byte cache.
public final class GridPreviewCancellation: @unchecked Sendable {
    private let condition = NSCondition()
    private var cancelled = false

    public init() {}

    public var isCancelled: Bool { condition.withLock { cancelled } }

    public func cancel() {
        condition.withLock {
            cancelled = true
            condition.broadcast()
        }
    }

    public func wait(for delay: Double) -> Bool {
        condition.withLock {
            guard !cancelled else { return false }
            guard delay > 0 else { return true }
            let end = Date(timeIntervalSinceNow: delay)
            while !cancelled, condition.wait(until: end) {}
            return !cancelled
        }
    }
}

/// The view can clear a generation immediately while a request still owns the worker slot.
public struct GridPreviewGeneration: Sendable {
    public struct Ticket: Sendable {
        fileprivate let id: UInt64
        public let cancellation: GridPreviewCancellation
    }

    private var generation: UInt64 = 0
    private var active: Ticket?

    public init() {}

    public mutating func begin() -> Ticket {
        cancel()
        let ticket = Ticket(id: generation, cancellation: GridPreviewCancellation())
        active = ticket
        return ticket
    }

    public mutating func cancel() {
        active?.cancellation.cancel()
        active = nil
        generation &+= 1
    }

    public func accepts(_ response: Ticket) -> Bool {
        active?.id == response.id && !response.cancellation.isCancelled
    }
}
