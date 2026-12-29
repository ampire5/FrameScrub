import AppKit
import FrameScrubCore

/// One pending open per window. Local files, virtual fragments and a web
/// resolver share the same supersession boundary, even for an identical URL.
/// A successful handoff releases the token without closing the adopted reader.
@MainActor final class FileOpenCoordinator {
    private struct Request {
        let url: URL
        let token = OpenCancellation()
        var progress: DispatchWorkItem?
        var message: String?
    }

    private var request: Request?
    private(set) var generation = 0
    var url: URL? { request?.url }
    var cancellation: OpenCancellation? { request?.token }

    private let showProgress: (String) -> Void
    private let didEnd: (String?) -> Void

#if DEBUG
    var bench: WindowLifecycleBench?
#endif
    private lazy var preparation: FileOpenPreparation = {
#if DEBUG
        if let bench { return FileOpenPreparation(limit: bench.openLimit) }
#endif
        return FileOpenPreparation()
    }()

    init(showProgress: @escaping (String) -> Void, didEnd: @escaping (String?) -> Void) {
        self.showProgress = showProgress
        self.didEnd = didEnd
    }

    func begin(_ url: URL) -> OpenCancellation {
        if request != nil { supersede() }
        let next = Request(url: url)
        request = next
        return next.token
    }

    /// Also advance the generation on close when a folder/session lookup
    /// might still be waiting without an active media reader.
    func supersede() {
        generation += 1
        guard let request else { return }
        request.token.cancel()
        preparation.cancel()
        _ = finish(request.token)
    }

    func finish(_ token: OpenCancellation) -> Bool {
        guard let current = request, current.token === token else { return false }
        request = nil
        current.progress?.cancel()
        didEnd(current.message)
        return true
    }

    /// Warming Recent and title-bar metadata shares the same bounded worker
    /// and token as the initial media probe. Virtual fragments need neither.
    func prepare(_ token: OpenCancellation, player: PlayerCore, expectedVersion: String?,
                 fragment: Bool, warmed: PreparedOpen?, resolved: ResolvedVideo?,
                 complete: @escaping (FileOpenPreparation.Answer?) -> Void) {
        guard let url, cancellation === token else {
            warmed?.discard()
            complete(nil)
            return
        }
        let message = fragment ? "Opening fragment…" :
            "Opening \(ByteSources.isRemote(url) ? "the stream" : url.lastPathComponent)…"
        let item = DispatchWorkItem { [weak self] in
            guard let self, cancellation === token else { return }
            request?.message = message
            showProgress(message)
        }
        request?.progress = item
        // Preserve the window's 300 ms threshold, so fast opens never flash an OSD.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: item)

        let prepare = player.preparation(for: url, cancellation: token,
                                         expectedVersion: expectedVersion, resolved: resolved)
#if DEBUG
        let bench = self.bench
        let willReadMetadata: (@Sendable () -> Void)? = bench.map { bench in
            { @Sendable in bench.readMetadata(cancelled: token.isCancelled) }
        }
#else
        let willReadMetadata: (@Sendable () -> Void)? = nil
#endif
        preparation.submit({
#if DEBUG
            bench?.startOpen(url)
            defer { bench?.finishOpen() }
#endif
            let result = Result { try warmed ?? prepare() }
            guard !fragment else { return (result, nil) }
            return (result, Self.warmedFileURL(url, opened: (try? result.get()) != nil, cancellation: token,
                                             willRead: willReadMetadata))
        }, discardPending: { warmed?.discard() }) { [weak self] answer in
            guard let self, let answer, finish(token) else {
                if let answer { try? answer.result.get().discard() }
                complete(nil)
                return
            }
            complete(answer)
        }
    }

    /// `url` as one NSURL whose resource values (Recent's type, the title bar's icon and name) were read here, on the
    /// preparation's thread: AppKit asks that object, so the main thread finds them in its cache. Each is a round trip
    /// to a share (`getattrlist`: 0.1–0.3 s per open on SMB, sampled 2026-10-26); a stream has none. A file that did
    /// not open (`opened` false) gets one only if it exists: that too is asked here, not on the main thread.
    nonisolated private static func warmedFileURL(_ url: URL, opened: Bool, cancellation: OpenCancellation,
                                                 willRead: (@Sendable () -> Void)?) -> URL? {
        guard !cancellation.isCancelled else { return nil }
        guard url.isFileURL else { return opened ? url : nil }
        if !opened {
            willRead?()
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        }
        guard !cancellation.isCancelled else { return nil }
        let warmed = NSURL(fileURLWithPath: url.path)
        willRead?()
        _ = try? warmed.resourceValues(forKeys: [.typeIdentifierKey, .contentTypeKey, .localizedNameKey, .effectiveIconKey])
        return warmed as URL
    }
}
