import CoreImage
import FrameScrubCore

/// Transforms the displayed hover picture. Flat playback can still share its raw thumbnail with the filmstrip.
struct HoverPictureRender: Sendable {
    private static let context = CIContext(options: [.cacheIntermediates: false])
    let image: CGImage
    let geometry: DisplayGeometry
    var view: VRViewSnapshot?
    var frame: DecodedFrame?
    var orientationReader: (@Sendable (Double) -> SIMD4<Float>?)?
    var seconds: Double = 0
    let deliver: @MainActor @Sendable (CGImage) -> Void

    func run() {
        let transformed: CGImage
        if var view {
            if let orientationReader { view.cameraOrientation = orientationReader(seconds) }
            let result = frame.map { VRPreviewPicture.render($0, view: view) }
                ?? VRPreviewPicture.render(CIImage(cgImage: image), view: view)
            guard let result else { return }
            transformed = result
        } else {
            transformed = geometry.thumbnail(of: image, context: Self.context) ?? image
        }
        DispatchQueue.main.async { deliver(transformed) }
    }
}
