import FrameScrubCore

/// Registration is scoped to the live configured page. Playback only needs
/// the validated cut and timeline it receives at open time.
@MainActor protocol ExternalCatalogs: AnyObject {
    var sources: [Int: PluginCatalogSource] { get }
    func register(_ descriptor: PluginCutCatalog, from origin: PluginOrigin, page: Int) -> String?
    func remove(page: Int)
    func removeUnconfigured(_ configured: Set<PluginOrigin>)
    func setEnabled(_ enabled: Bool, retaining isLive: (Int, PluginOrigin) -> Bool)
    func choose(_ catalog: PluginCatalogSource, id: String, edit: Bool)
    func cancelOpen()
    func shutdown()
}

@MainActor protocol ExternalCatalogHost: AnyObject {
    func externalCatalogSourcesChanged(_ sources: [String: PluginCatalogSource])
    func externalCatalogRetired(_ catalog: PluginCatalogSource)
    func isBrowsingExternalCatalog(_ catalog: PluginCatalogSource) -> Bool
    func playExternalCatalogCut(_ cut: VirtualCut, timeline: VirtualCutTimeline,
                                id: String, catalog: PluginCatalogSource)
    func editExternalCatalogCut(_ catalog: PluginCatalogSource, id: String)
    func showMessage(_ text: String, duration: Double)
}

@MainActor enum ExternalCatalogRegistration {
#if FRAMESCRUB_NO_EXTERNAL_CATALOGS
    static let make: ((any ExternalCatalogHost, Bool) -> any ExternalCatalogs)? = nil
#else
    static let make: ((any ExternalCatalogHost, Bool) -> any ExternalCatalogs)? = {
        ExternalCatalogPlugin(host: $0, enabled: $1)
    }
#endif
}
