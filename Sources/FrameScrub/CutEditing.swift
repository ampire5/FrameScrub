import Foundation
import FrameScrubCore

/// Native extension point. The host retains media access, authorizes page origins
/// and applies transport changes. The editor can only request a verified original
/// or a return to the owning catalog.
@MainActor protocol CutEditing: AnyObject {
    var original: CutEditContext? { get }
    func select(span: Int)
    func handle(_ request: PluginRequest, from origin: PluginOrigin)
    func cancelReload()
    func forgetOriginal()
}

struct CutEditContext {
    let token = UUID()
    let session: VirtualCutSession
    let catalog: VirtualCutLifecycle.Catalog
    let anchor: VirtualCutTimeline.Anchor
    let source: VirtualCutSource
    let time: Double
    var originalReady = false
}

@MainActor protocol CutEditorHost: AnyObject {
    var virtualCut: VirtualCutSession? { get }
    var editingCatalog: VirtualCutLifecycle.Catalog? { get }
    var editableDuration: Double? { get }
    func owningCatalog(_ location: String, request: PluginRequest, origin: PluginOrigin) -> PluginCatalogSource?
    func editFragment(_ range: String, in catalog: VirtualCutLifecycle.Catalog)
    func openOriginal(_ context: CutEditContext, completion: @escaping (String?) -> Void)
    func restoreVirtualCut(_ session: VirtualCutSession, context: CutEditContext)
    func showEditEdges(_ edges: VirtualCutFragmentEdges?)
    func catalogCutRefusal(_ cut: VirtualCut, catalog: PluginCatalogSource) -> String?
    func answerEditor(_ request: PluginRequest, failure: String?)
}

@MainActor enum CutEditorRegistration {
#if FRAMESCRUB_NO_CUT_EDITOR
    static let make: ((any CutEditorHost) -> any CutEditing)? = nil
#else
    static let make: ((any CutEditorHost) -> any CutEditing)? = { CutEditorPlugin(host: $0) }
#endif
}
