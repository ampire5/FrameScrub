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

    @concurrent func run() async {
        guard !Task.isCancelled else { return }
        let transformed: CGImage
        if var view {
            if let orientationReader { view.cameraOrientation = orientationReader(seconds) }
            let result = frame.map { VRPreviewPicture.render($0, view: view) }
                ?? VRPreviewPicture.render(CIImage(cgImage: image), view: view)
            guard let result else { return }
            transformed = result
        } else if geometry == .identity {
            transformed = image
        } else {
            transformed = geometry.thumbnail(of: image, context: Self.context) ?? image
        }
        guard !Task.isCancelled else { return }
        await deliver(transformed)
    }
}

/// One serial consumer per active hover. A newer pointer replaces the waiting transform.
/// PreviewProvider owns the separate, playback-aware decoder queue.
@MainActor final class HoverPictureStream {
    private var input: AsyncStream<HoverPictureRender>.Continuation?
    private var task: Task<Void, Never>?

    func submit(_ picture: HoverPictureRender) {
        if input == nil {
            let (stream, continuation) = AsyncStream<HoverPictureRender>.makeStream(bufferingPolicy: .bufferingNewest(1))
            input = continuation
            task = Task(priority: .userInitiated) { @concurrent in
                for await job in stream {
                    guard !Task.isCancelled else { return }
                    await job.run()
                }
            }
        }
        input?.yield(picture)
    }

    func cancel() {
        input?.finish()
        input = nil
        task?.cancel()
        task = nil
    }

    isolated deinit { cancel() }
}
