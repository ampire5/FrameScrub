import Foundation
import FrameScrubCore

/// Playback, catalog requests and resume positions remain available without an editor.
@MainActor final class VirtualCutLifecycle {
    typealias Catalog = (source: String, card: String)

    private(set) var session: VirtualCutSession?
    private(set) var catalog: Catalog?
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
}
