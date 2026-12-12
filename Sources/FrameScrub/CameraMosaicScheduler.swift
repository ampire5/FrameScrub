import Foundation
import FrameScrubCore

struct CameraMosaicSource: Sendable {
    let group: CameraGroup
    let current: Int
    let duration: Double
    let identity: MediaFileIdentity
    let primary: GridPreviewSource
    let expectedVersion: String?
    let open: @MainActor @Sendable (OpenCancellation) -> (@Sendable () throws -> PreparedOpen)
}

/// A replaced viewport cancels its own secondary open and both preview cursors.
/// The primary player's underlying cache is never closed by this worker.
@MainActor final class CameraMosaicScheduler {
    enum Update: Sendable {
        case alternateVersion(String)
        case column(Int, [CameraMosaicFrame])
        case deferred
        case finished(String?)
    }

    private struct Batch: Sendable {
        let source: CameraMosaicSource
        let times: [Double]
        let focus: Int
        let animate: Bool
        let readyColumns: Set<Int>
        let expectedVersion: String?
        let cancelPreview: GridPreviewCancellation
        let open: @Sendable () throws -> PreparedOpen
        let deliver: @MainActor @Sendable (Update) -> Void

        func send(_ update: Update) {
            guard !cancelPreview.isCancelled else { return }
            DispatchQueue.main.async {
                if !cancelPreview.isCancelled { deliver(update) }
            }
        }

        func run() {
            guard !cancelPreview.isCancelled else { return }
            do {
                let prepared = try open()
                defer { prepared.discard() }
                let media = try CameraMosaicMedia(primary: source.primary, identity: source.identity,
                    duration: source.duration, current: source.current, alternate: prepared,
                    expectedVersion: expectedVersion, cancellation: cancelPreview)
                send(.alternateVersion(media.version))
                let columns = times.indices.sorted { abs($0 - focus) < abs($1 - focus) }
                for column in columns {
                    guard !cancelPreview.isCancelled else { return }
                    let moving = animate && column == focus
                    guard moving || !readyColumns.contains(column) else { continue }
                    let frames = try autoreleasepool {
                        try media.column(at: times[column], animated: moving, onPoster: {
                            send(.column(column, [$0]))
                        })
                    }
                    send(.column(column, frames))
                }
                send(.finished(nil))
            } catch is CancellationError {
                send(.deferred)
            } catch {
                send(.finished(error.localizedDescription))
            }
        }
    }

    private let worker = LatestOnlyWorker<Batch>(label: "framescrub.mosaic", qos: .utility) { $0.run() }
    private var active: (OpenCancellation, GridPreviewCancellation)?

    isolated deinit { cancel() }

    func submit(source: CameraMosaicSource, times: [Double], focus: Int, animate: Bool,
                expectedVersion: String? = nil, readyColumns: Set<Int> = [],
                deliver: @escaping @MainActor @Sendable (Update) -> Void) {
        cancel()
        guard times.indices.contains(focus), times.count <= 12, source.group.cameras.indices.contains(source.current) else {
            deliver(.finished("No camera previews are available."))
            return
        }
        guard animate || !times.indices.allSatisfy(readyColumns.contains) else {
            deliver(.finished(nil))
            return
        }
        let opening = OpenCancellation()
        let preview = GridPreviewCancellation()
        active = (opening, preview)
        worker.submit(Batch(source: source, times: times, focus: focus, animate: animate,
                            readyColumns: readyColumns, expectedVersion: expectedVersion ?? source.expectedVersion,
                            cancelPreview: preview,
                            open: source.open(opening), deliver: deliver))
    }

    func cancel() {
        active?.1.cancel()
        active?.0.cancel()
        active = nil
    }
}
