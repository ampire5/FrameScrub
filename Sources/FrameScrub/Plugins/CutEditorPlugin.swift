#if !FRAMESCRUB_NO_CUT_EDITOR
import Foundation
import FrameScrubCore

/// One instance per editing window, created on demand. A saved cut plays
/// independently of this plugin, including when it is absent from the build.
@MainActor final class CutEditorPlugin: CutEditing {
    private unowned let host: any CutEditorHost
    private(set) var original: CutEditContext?
    private var reload: Task<Void, Never>?

    init(host: any CutEditorHost) { self.host = host }

    isolated deinit { reload?.cancel() }

    func cancelReload() {
        reload?.cancel()
        reload = nil
    }

    func forgetOriginal() {
        cancelReload()
        original = nil
    }

    func select(span: Int) {
        guard let session = host.virtualCut, let catalog = host.editingCatalog,
              let anchor = session.playback.timeline.editAnchor(span: span, currentTime: session.playback.position) else { return }
        host.editFragment(anchor.rangeID, in: catalog)
    }

    func handle(_ request: PluginRequest, from origin: PluginOrigin) {
        guard let session = host.virtualCut ?? original?.session,
              let location = host.editingCatalog ?? original?.catalog,
              let catalog = host.owningCatalog(location.source, request: request, origin: origin) else {
            host.answerEditor(request, failure: "No cut from this editor is available.")
            return
        }
        switch request.message {
        case .openOriginalFragment, .returnToVirtualCut:
            if let reason = host.catalogCutRefusal(session.cut, catalog: catalog) {
                host.answerEditor(request, failure: reason)
                return
            }
        default: break
        }
        switch request.message {
        case let .openOriginalFragment(rangeID):
            let timeline = session.playback.timeline
            let time = original?.time ?? session.playback.position
            let anchor = rangeID.map { timeline.editAnchor(rangeID: $0, currentTime: time) } ?? timeline.anchor(at: time)
            guard session.playback.pending == nil, let anchor,
                  let range = session.cut.ranges.first(where: { $0.id == anchor.rangeID }) else {
                host.answerEditor(request, failure: "This fragment is unavailable.")
                return
            }
            forgetOriginal()
            let context = CutEditContext(session: session, catalog: location, anchor: anchor,
                                         source: range.source, time: timeline.resume(at: anchor))
            original = context
            host.openOriginal(context) { [weak self, weak host] error in
                guard let self, original?.token == context.token else {
                    host?.answerEditor(request, failure: "Opening the original was superseded.")
                    return
                }
                original?.originalReady = error == nil
                host?.answerEditor(request, failure: error)
            }
        case let .returnToVirtualCut(revision):
            guard host.virtualCut == nil, let original else {
                host.answerEditor(request, failure: "There is no original context to return from.")
                return
            }
            restore(original, revision: revision, catalog: catalog, request: request, origin: origin)
        case let .cutEditRange(edges):
            guard let context = original, context.originalReady, let duration = host.editableDuration else {
                host.answerEditor(request, failure: "Fragment handles require the owning editor's original context.")
                return
            }
            if let edges {
                guard edges.start < duration, session.cut.ranges.contains(where: {
                    $0.id == edges.rangeID && $0.source == context.source
                }) else {
                    host.answerEditor(request, failure: "The fragment is not in this original source.")
                    return
                }
            }
            host.showEditEdges(edges)
            host.answerEditor(request, failure: nil)
        default:
            host.answerEditor(request, failure: "Unsupported editor command.")
        }
    }

    private func restore(_ context: CutEditContext, revision: String?, catalog: PluginCatalogSource,
                         request: PluginRequest, origin: PluginOrigin) {
        reload?.cancel()
        guard let revision, revision != context.session.cut.revision else {
            host.restoreVirtualCut(context.session, context: context)
            host.answerEditor(request, failure: nil)
            return
        }
        reload = Task { [weak self, weak host] in
            do {
                let (cut, timeline) = try await catalog.cut(context.catalog.card)
                try Task.checkCancellation()
                guard let self, let host, original?.token == context.token,
                      host.owningCatalog(context.catalog.source, request: request, origin: origin) === catalog else {
                    host?.answerEditor(request, failure: "Returning to the cut was superseded.")
                    return
                }
                guard cut.revision == revision else {
                    host.answerEditor(request, failure: "The cut changed again. Reload the editor and try returning.")
                    return
                }
                if let reason = host.catalogCutRefusal(cut, catalog: catalog) {
                    host.answerEditor(request, failure: reason)
                    return
                }
                let session = VirtualCutSession(key: context.session.key, cut: cut, timeline: timeline)
                session.playback.loops = context.session.playback.loops
                host.restoreVirtualCut(session, context: context)
                host.answerEditor(request, failure: nil)
            } catch {
                host?.answerEditor(request, failure: Task.isCancelled ? "Returning to the cut was superseded." : error.localizedDescription)
            }
        }
    }
}
#endif
