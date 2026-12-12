import Foundation
import FrameScrubCore

/// One utility decoder for the visible page. Rapid changes replace the only waiting batch.
final class GridPreviewScheduler: @unchecked Sendable {
    enum Motion: Equatable {
        case posters, focus, group, all

        var title: String {
            switch self {
            case .posters: "Posters Only"
            case .focus: "One Moving Preview"
            case .group: "Moving Previews"
            case .all: "All Moving Previews"
            }
        }
    }

    struct Job: Sendable {
        let slot: Int
        let cell: LivingGridLayout.Cell
        let animated: Bool
        let detail: Bool
        let hasPoster: Bool
        var requiresExactTarget = false
    }

    enum Update: Sendable {
        case pictures(slot: Int, [GridPreviewSample], isDetail: Bool)
        case finished(deferred: Bool, failed: Bool, diagnostic: String?)
    }

    // Provisional limits for the real-window grid bench. Each normal tile can retain 12 pictures
    // of at most 176 pixels on a side; the default schedules only the focus and its two neighbors.
    static let posterBytes = 160 << 10
    static let sequenceBytes = 2 << 20
    static let detailBytes = 3 << 20
    static let maximumMotion = 3
    static let loopSeconds = 2.0

    private struct Batch: Sendable {
        let id: UUID
        let source: GridPreviewSource
        let jobs: [Job]
        let ticket: GridPreviewGeneration.Ticket
        let onPoster: (@Sendable (Int, GridPreviewSample) -> Void)?
        let deliver: @MainActor @Sendable (GridPreviewGeneration.Ticket, Update) -> Void
    }

    private let lock = NSLock()
    private var pending: Batch?
    private var active: GridPreviewGeneration.Ticket?
    private let owner = UUID()

    var status: String {
        lock.withLock { "active=\(active != nil) pending=\(pending?.jobs.count ?? 0)" }
    }

    deinit { cancel() }

    /// Atlas submits static jobs (animated: false, hasPoster: false, requiresExactTarget: true). Its optional
    /// onPoster runs once per successful job on the utility worker, before delivery.
    /// Keep signatures generation-local and publish via the ticket-checked update.
    func submit(source: GridPreviewSource, jobs: [Job], ticket: GridPreviewGeneration.Ticket,
                onPoster: (@Sendable (Int, GridPreviewSample) -> Void)? = nil,
                deliver: @escaping @MainActor @Sendable (GridPreviewGeneration.Ticket, Update) -> Void) {
        let id = UUID()
        lock.withLock {
            active?.cancellation.cancel()
            pending?.ticket.cancellation.cancel()
            pending = Batch(id: id, source: source, jobs: jobs, ticket: ticket, onPoster: onPoster, deliver: deliver)
            PreviewWorkQueue.shared.submit(owner: owner, cache: source.readCache, policy: source.policy,
                                           priority: .visible) { [weak self] interrupted in
                self?.run(id: id, interrupted: interrupted)
            }
        }
    }

    func cancel() {
        lock.withLock {
            active?.cancellation.cancel()
            pending?.ticket.cancellation.cancel()
            pending = nil
            PreviewWorkQueue.shared.cancel(owner: owner)
        }
    }

    private func run(id: UUID, interrupted: CancellationFlag) {
        let batch = lock.withLock { () -> Batch? in
            guard let batch = pending, batch.id == id else { return nil }
            pending = nil
            active = batch.ticket
            return batch
        }
        guard let batch else { return }
        defer { lock.withLock { active = nil } }
        let decoder = GridPreviewDecoder(source: batch.source.trackingInterruptions(interrupted),
                                         cancellation: batch.ticket.cancellation)
        var deferred = false
        var failed = false
        var diagnostic: String?

        func send(_ update: Update) {
            guard !batch.ticket.cancellation.isCancelled else { return }
            DispatchQueue.main.async {
                guard !batch.ticket.cancellation.isCancelled else { return }
                batch.deliver(batch.ticket, update)
            }
        }

        for job in batch.jobs {
            guard !batch.ticket.cancellation.isCancelled else { return }
            guard !job.hasPoster || job.animated else { continue }
            do {
                let images = try autoreleasepool {
                    try decoder.samples(for: job.cell, width: job.detail ? 208 : job.animated ? 176 : 160,
                                        duration: job.animated ? Self.loopSeconds : 0,
                                        frequency: job.detail ? 12 : 6,
                                        maximumBytes: job.detail ? Self.detailBytes : job.animated ? Self.sequenceBytes : Self.posterBytes,
                                        requiresExactTarget: job.requiresExactTarget,
                                        onPoster: { sample in
                                            if batch.onPoster == nil, !job.hasPoster { send(.pictures(slot: job.slot, [sample], isDetail: job.detail)) }
                                        })
                }
                if let poster = images.first {
                    guard !batch.ticket.cancellation.isCancelled else { return }
                    if let onPoster = batch.onPoster { onPoster(job.slot, poster) }
                    else { send(.pictures(slot: job.slot, images, isDetail: job.detail)) }
                } else if !job.hasPoster {
                    failed = true
                    if diagnostic == nil { diagnostic = "no picture for cell \(job.slot) at \(job.cell.target)" }
                }
            } catch {
                if decoder.shouldDefer {
                    deferred = true
                    break
                }
                guard !batch.ticket.cancellation.isCancelled else { return }
                failed = true
                if diagnostic == nil { diagnostic = "cell \(job.slot): \(error.localizedDescription)" }
                if batch.source.policy.isNetwork { break }
            }
        }
        send(.finished(deferred: deferred, failed: failed, diagnostic: diagnostic))
    }
}
