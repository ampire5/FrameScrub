import Foundation

/// Runs clip jobs one at a time on a background thread so they do not disturb the player (spec §3).
/// Cancelled jobs (`cancel(for:)`, `cancelAll()`) are not reported to `onFinished`.
public final class ClipQueue: @unchecked Sendable {
    public typealias Write = @Sendable (ClipJob, () -> Bool) throws -> ClipResult

    /// Called on the main thread when a job ends, unless it was cancelled. Set it before enqueueing.
    public var onFinished: ((ClipJob, Result<ClipResult, Error>) -> Void)?
    /// Called on the main thread when the last job ends, or when cancelling empties the queue.
    public var onIdle: (() -> Void)?

    private let write: Write
    private let lock = NSLock()
    private var waiting: [ClipJob] = []
    private var running: ClipJob?
    private var runningCancelled = false
    private var thread: Thread?

    public init(write: @escaping Write = { try ClipWriter.write($0, isCancelled: $1) }) {
        self.write = write
    }

    public func enqueue(_ job: ClipJob) {
        lock.lock()
        waiting.append(job)
        if thread == nil {
            let worker = Thread { [self] in run() }
            worker.name = "FrameScrub.ClipQueue"
            worker.qualityOfService = .utility
            thread = worker
            worker.start()
        }
        lock.unlock()
    }

    /// Jobs waiting, not counting the one being written.
    public var waitingCount: Int { lock.withLock { waiting.count } }

    /// Jobs being written or waiting.
    public var remainingCount: Int { lock.withLock { waiting.count + (running == nil ? 0 : 1) } }

    /// A job is being written or waiting.
    public var isBusy: Bool { lock.withLock { running != nil || !waiting.isEmpty } }

    package var pendingSources: [URL] {
        lock.withLock { (running.map { [$0.source] } ?? []) + waiting.map(\.source) }
    }

    public func pendingCount(for source: URL) -> Int {
        lock.withLock { waiting.filter { $0.source == source }.count + (running?.source == source ? 1 : 0) }
    }

    /// Drops the waiting jobs of `source` and cancels its running one.
    public func cancel(for source: URL) {
        let idle: Bool = lock.withLock {
            let before = waiting.count
            waiting.removeAll { $0.source == source }
            if running?.source == source { runningCancelled = true }
            return running == nil && waiting.isEmpty && before > 0
        }
        if idle { notifyIdle() }
    }

    public func cancelAll() {
        let idle: Bool = lock.withLock {
            let hadWaiting = !waiting.isEmpty
            waiting.removeAll()
            if running != nil { runningCancelled = true }
            return running == nil && hadWaiting
        }
        if idle { notifyIdle() }
    }

    private func notifyIdle() {
        DispatchQueue.main.async { [self] in onIdle?() }
    }

    private func run() {
        while true {
            lock.lock()
            guard !waiting.isEmpty else {
                thread = nil
                lock.unlock()
                return
            }
            let job = waiting.removeFirst()
            running = job
            runningCancelled = false
            lock.unlock()

            let result: Result<ClipResult, Error> = autoreleasepool {
                Result { try write(job) { lock.withLock { runningCancelled } } }
            }

            lock.lock()
            let cancelled = runningCancelled
            running = nil
            runningCancelled = false
            let idle = waiting.isEmpty
            lock.unlock()

            // A cancelled job is dropped whether it threw CancellationError or finished before noticing.
            if !cancelled {
                DispatchQueue.main.async { [self] in onFinished?(job, result) }
            }
            if idle { notifyIdle() }
        }
    }
}
