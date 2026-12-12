#if !FRAMESCRUB_NO_EXTERNAL_CATALOGS
import Foundation
import FrameScrubCore

@MainActor final class ExternalCatalogPlugin: ExternalCatalogs {
    private struct Registration: Equatable {
        let descriptor: PluginCutCatalog
        let origin: PluginOrigin
    }

    private weak var host: (any ExternalCatalogHost)?
    private var enabled: Bool
    private var registrations: [Int: Registration] = [:]
    private(set) var sources: [Int: PluginCatalogSource] = [:]
    private var opening: (catalog: PluginCatalogSource, task: Task<Void, Never>)?

    init(host: any ExternalCatalogHost, enabled: Bool) {
        self.host = host
        self.enabled = enabled
    }

    isolated deinit { shutdown() }

    func register(_ descriptor: PluginCutCatalog, from origin: PluginOrigin, page: Int) -> String? {
        let registration = Registration(descriptor: descriptor, origin: origin)
        guard registrations[page] != registration else { return nil }
        guard registrations.count < 16 || registrations[page] != nil,
              !registrations.contains(where: {
                  $0.key != page && $0.value.origin == origin && $0.value.descriptor.id == descriptor.id
              }) else { return "catalog already registered or too many catalogs" }
        registrations[page] = registration
        refreshSources()
        return nil
    }

    func remove(page: Int) {
        guard registrations.removeValue(forKey: page) != nil else { return }
        refreshSources()
    }

    func removeUnconfigured(_ configured: Set<PluginOrigin>) {
        removeRegistrations { _, origin in !configured.contains(origin) }
    }

    func setEnabled(_ enabled: Bool, retaining isLive: (Int, PluginOrigin) -> Bool) {
        guard enabled != self.enabled else { return }
        self.enabled = enabled
        if enabled {
            registrations = registrations.filter { isLive($0.key, $0.value.origin) }
        }
        refreshSources()
    }

    private func removeRegistrations(where shouldRemove: (Int, PluginOrigin) -> Bool) {
        let retired = registrations.compactMap { shouldRemove($0.key, $0.value.origin) ? $0.key : nil }
        guard !retired.isEmpty else { return }
        for page in retired { registrations.removeValue(forKey: page) }
        refreshSources()
    }

    private func refreshSources() {
        var next: [Int: PluginCatalogSource] = [:]
        if enabled {
            for (page, registration) in registrations {
                if let source = sources[page], source.origin == registration.origin,
                   source.descriptor == registration.descriptor {
                    next[page] = source
                } else {
                    next[page] = PluginCatalogSource(descriptor: registration.descriptor,
                                                     origin: registration.origin, page: page)
                }
            }
        }
        let retired = sources.values.filter { next[$0.page] !== $0 }
        guard !retired.isEmpty || next.count != sources.count else { return }
        sources = next
        for source in retired {
            if opening?.catalog === source { cancelOpen() }
            source.retire()
            host?.externalCatalogRetired(source)
        }
        host?.externalCatalogSourcesChanged(Dictionary(uniqueKeysWithValues: sources.values.map { ($0.locationID, $0) }))
    }

    func choose(_ catalog: PluginCatalogSource, id: String, edit: Bool) {
        guard sources[catalog.page] === catalog else { return }
        cancelOpen()
        if edit {
            host?.editExternalCatalogCut(catalog, id: id)
            return
        }
        let task = Task { [weak self, weak catalog] in
            defer {
                if !Task.isCancelled { self?.opening = nil }
            }
            guard let catalog else { return }
            do {
                let (cut, timeline) = try await catalog.cut(id)
                try Task.checkCancellation()
                guard let self, sources[catalog.page] === catalog,
                      let host, host.isBrowsingExternalCatalog(catalog) else { return }
                host.playExternalCatalogCut(cut, timeline: timeline, id: id, catalog: catalog)
            } catch {
                guard !Task.isCancelled, let host = self?.host, host.isBrowsingExternalCatalog(catalog) else { return }
                host.showMessage(error.localizedDescription, duration: 5)
            }
        }
        opening = (catalog, task)
    }

    func cancelOpen() {
        opening?.task.cancel()
        opening = nil
    }

    func shutdown() {
        cancelOpen()
        for source in sources.values { source.retire() }
        sources.removeAll()
        registrations.removeAll()
    }
}
#endif
