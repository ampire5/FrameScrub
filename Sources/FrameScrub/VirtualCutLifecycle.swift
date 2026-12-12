import Foundation
import FrameScrubCore

/// One window's choice of cut or original. An editor may keep the immutable
/// snapshot alive while the active media and its outstanding work are replaced.
@MainActor final class VirtualCutLifecycle {
    typealias Catalog = (source: String, card: String)

    struct EditContext {
        let token = UUID()
        let session: VirtualCutSession
        let catalog: Catalog
        let anchor: VirtualCutTimeline.Anchor
        let source: VirtualCutSource
        let time: Double
        var originalReady = false
    }

    private(set) var session: VirtualCutSession?
    private(set) var catalog: Catalog?
    private(set) var original: EditContext?
    private var catalogOpen: Task<Void, Never>?
    private lazy var anchors: [String: VirtualCutTimeline.Anchor] = {
        guard let data = UserDefaults.standard.data(forKey: "virtual-cut.resume") else { return [:] }
        return (try? JSONDecoder().decode([String: VirtualCutTimeline.Anchor].self, from: data)) ?? [:]
    }()

    isolated deinit { shutdown() }

    /// The window can close before the termination flush. Cancel work now,
    /// keeping the last position available until the window saves it.
    func shutdown() {
        cancelCatalogOpen()
        original = nil
        session?.stop()
    }

    func cancelCatalogOpen() {
        catalogOpen?.cancel()
        catalogOpen = nil
    }

    func loadCatalog(_ load: @escaping @MainActor () async -> Void) {
        cancelCatalogOpen()
        catalogOpen = Task { await load() }
    }

    func activate(_ session: VirtualCutSession, catalog: Catalog) {
        original = nil
        self.session = session
        self.catalog = catalog
    }

    func resumeTime(for session: VirtualCutSession) -> Double {
        anchors[session.key].map { session.playback.timeline.resume(at: $0) } ?? 0
    }

    func remember() {
        guard let session, let anchor = session.playback.timeline.anchor(at: session.playback.position),
              anchors[session.key] != anchor else { return }
        if anchors[session.key] == nil, anchors.count >= 128, let victim = anchors.keys.first {
            anchors.removeValue(forKey: victim)
        }
        anchors[session.key] = anchor
        if let data = try? JSONEncoder().encode(anchors) {
            UserDefaults.standard.set(data, forKey: "virtual-cut.resume")
        }
    }

    func leave() {
        session?.stop()
        session = nil
        catalog = nil
    }

    func forgetOriginal() { original = nil }

    func editContext(rangeID: String?) -> EditContext? {
        guard let session = session ?? original?.session, let catalog = catalog ?? original?.catalog,
              session.playback.pending == nil else { return nil }
        let timeline = session.playback.timeline
        let time = original?.time ?? session.playback.position
        let anchor = rangeID.map { timeline.editAnchor(rangeID: $0, currentTime: time) } ?? timeline.anchor(at: time)
        guard let anchor, let range = session.cut.ranges.first(where: { $0.id == anchor.rangeID }) else { return nil }
        return EditContext(session: session, catalog: catalog, anchor: anchor,
                           source: range.source, time: timeline.resume(at: anchor))
    }

    func beginOriginal(_ context: EditContext) {
        cancelCatalogOpen()
        original = context
    }

    func markOriginalReady(_ context: EditContext) {
        guard original?.token == context.token else { return }
        original?.originalReady = true
    }
}
