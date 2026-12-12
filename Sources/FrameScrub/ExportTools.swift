import AppKit
import FrameScrubCore

@MainActor protocol ExportTools: AnyObject {
    var promptFrame: NSRect? { get }
    func exportRange()
    func saveClip()
    func dismiss()
    func deactivate()
    func closeSheet()
    func closeClipSheet()
    func showRangePrompt()
    func dismissRangePrompt()
    func refreshExportSheet(indexChanged: Bool)
    func indexChanged()
    func rangeChanged()
    func layoutPrompt(heightAboveTimeline: CGFloat) -> Bool
    func handleRangeKey(_ event: NSEvent) -> Bool
}

extension ExportTools {
    func refreshExportSheet() { refreshExportSheet(indexChanged: false) }
}

@MainActor protocol ExportToolsHost: AnyObject {
    var core: PlayerCore { get }
    var window: NSWindow? { get }
    var videoView: VideoView { get }
    var seekBar: SeekBarView { get }
    var visibleArea: NSLayoutGuide { get }
    var lastFrame: DecodedFrame? { get }
    var uprightVideoSize: CGSize? { get }
    var exportPromptAnchor: NSView? { get }
    func captureVRView(seconds: Double) -> VRViewSnapshot?
    func exportCameraOrientation() -> (@Sendable (Double) -> SIMD4<Float>?)?
    func exportPromptVisibilityChanged(_ visible: Bool)
    func setExportPoint()
    func focusVideo()
    func showMessage(_ text: String, duration: Double)
}

@MainActor enum ExportToolsRegistration {
#if FRAMESCRUB_NO_EXPORT_TOOLS
    static let make: ((any ExportToolsHost, PreferencesStore) -> any ExportTools)? = nil
#else
    static let make: ((any ExportToolsHost, PreferencesStore) -> any ExportTools)? = {
        ExportToolsPlugin(player: $0, preferences: $1)
    }
#endif
}
