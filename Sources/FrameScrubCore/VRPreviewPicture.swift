import CoreImage
import CFFmpeg

public enum VRPreviewPicture {
    private static let context = CIContext(options: [.cacheIntermediates: false])
    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    public static func size(width: Int) -> CGSize {
        let width = CGFloat(max(1, width))
        return CGSize(width: width, height: max(1, (width * 9 / 16).rounded()))
    }

    public static func render(_ source: CIImage, view: VRViewSnapshot) -> CGImage? {
        guard let image = VRProjectionRenderer.project(source, view: view, size: view.pixelSize) else { return nil }
        return context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: colorSpace)
    }

    public static func render(_ frame: DecodedFrame, view: VRViewSnapshot) -> CGImage? {
        render(FrameImageRenderer.image(for: frame, rotationClockwise: 0, toneMapToSDR: true), view: view)
    }
}

extension MediaSource {
    /// The demuxer's machine-readable names include aliases for MOV and MP4, including extensionless streams.
    public var supportsVRContainerProbe: Bool {
        guard videoTrackID > 0 else { return false }
        let names = String(cString: formatContext.pointee.iformat.pointee.name).split(separator: ",")
        return names.contains("mov") || names.contains("mp4")
    }
}

/// One prepared cut source. The provider's serial utility worker is the only caller of render.
final class CutVRPreview: @unchecked Sendable {
    weak var provider: PreviewProvider?
    private var source: VRSource?
    private var motion: VRCameraMotion?
    private var probe: (() -> VRContainerMetadata?)?
    private let eye: VREye
    private let stabilization: Bool
    private let rotation: Int
    private lazy var ordinary = FrameImageRenderer()

    init?(media: MediaSource, cache: ReadCache?, resume: VRResumeState?) {
        eye = resume?.eye ?? .left
        stabilization = resume?.stabilized ?? true
        rotation = media.rotationClockwise
        switch resume?.mode ?? .automatic {
        case .ordinary: return nil
        case let .manual(format): source = VRSource(format: format)
        case .automatic:
            let demuxedSource = media.vrSource
            source = demuxedSource ?? VRFormat.filenameHint(media.url.lastPathComponent).map { VRSource(format: $0) }
            if let cache, media.supportsVRContainerProbe {
                let id = media.videoTrackID
                let start = Double(media.startPTS) * media.timeBase
                probe = { [weak self] in
                    VRContainerMetadata.read(cache: cache, videoTrackID: id, videoStartSeconds: start, demuxedSource: demuxedSource,
                                             cancelled: { self?.provider?.isStopped != false })
                }
            }
        }
        if source == nil && probe == nil { return nil }
    }

    func render(_ frame: DecodedFrame, seconds: Double, width: Int) -> CGImage? {
        if let probe {
            self.probe = nil
            if let result = probe() {
                source = result.source
                motion = result.motion
            }
        }
        guard provider?.isStopped == false else { return nil }
        guard let source else { return ordinary.thumbnail(for: frame, rotationClockwise: rotation, width: width) }
        let orientation = stabilization ? motion?.orientation(at: seconds, cancelled: { self.provider?.isStopped != false }) : nil
        guard provider?.isStopped == false else { return nil }
        let view = VRViewSnapshot(source: source, eye: eye, pixelSize: VRPreviewPicture.size(width: width),
                                  cameraOrientation: orientation)
        return VRPreviewPicture.render(frame, view: view)
    }
}
