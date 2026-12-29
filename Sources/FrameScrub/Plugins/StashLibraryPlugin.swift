import AppKit
import FrameScrubCore
import StashKitUI

/// The optional browser owns WebKit and its queue. Direct scene playback and
/// progress tracking belong to the session and can outlive this page.
@MainActor protocol StashBrowsing: AnyObject {
    var page: NSView { get }
    func step(_ direction: Int)
    func focusPage()
    func goBack()
    func goForward()
    func leaveDeletedScene()
    func detach()
}

#if !FRAMESCRUB_NO_STASH_LIBRARY
@MainActor final class StashLibraryPlugin: StashBrowsing {
    private var onOpen: ((StashScene) -> Void)?
    private var onMissing: (() -> Void)?
    private let url: URL
    private lazy var library: StashLibraryView = {
        let view = StashLibraryView(url: url, interceptors: [
            .scenePlayer(onOpen: { [weak self] in self?.onOpen?($0) },
                         onBridgeMissing: { [weak self] in self?.onMissing?() })
        ])
        view.onPageLoaded = { StartupTrace.markOnce("stash page loaded") }
        return view
    }()

    init(url: URL, onOpen: @escaping (StashScene) -> Void, onMissing: @escaping () -> Void) {
        self.url = url
        self.onOpen = onOpen
        self.onMissing = onMissing
    }

    var page: NSView { library }
    func step(_ direction: Int) { library.step(direction) }
    func focusPage() { library.focusPage() }
    func goBack() { library.goBack() }
    func goForward() { library.goForward() }
    func leaveDeletedScene() { library.leaveDeletedScene() }
    func detach() {
        onOpen = nil
        onMissing = nil
        library.onPageLoaded = nil
        library.removeFromSuperview()
    }
}
#endif
