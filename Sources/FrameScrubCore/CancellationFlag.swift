import Foundation

public final class CancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private let wake: (@Sendable () -> Void)?

    public init() { wake = nil }
    init(wake: @escaping @Sendable () -> Void) { self.wake = wake }

    public func cancel() {
        let changed = lock.withLock {
            guard !cancelled else { return false }
            cancelled = true
            return true
        }
        if changed { wake?() }
    }

    public var isCancelled: Bool { lock.withLock { cancelled } }
}
