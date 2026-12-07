import CoreImage
import Metal
import simd

/// Builds a lazy projection in the caller's Core Image graph. Pixel values stay in its working
/// color space until the display or file renderer applies its normal output transform.
public enum VRProjectionRenderer {
    private static let assets = ProjectionAssets()

    /// One owner per window. A source change replaces its pending upload and invalidates its old reply.
    @MainActor public final class Preparation {
        private struct Request: Sendable {
            let source: VRSource
            let cancellation: CancellationFlag
        }

        private let work: LatestVideoWork<Request, Void>
        private var source: VRSource?
        private var cancellation: CancellationFlag?

        public convenience init() {
            self.init { source, cancellation in
                await withCheckedContinuation { continuation in
                    assets.queue.async {
                        assets.prepare(source, cancellation: cancellation)
                        continuation.resume()
                    }
                }
            }
        }

        init(prepare: @escaping @Sendable (VRSource, CancellationFlag) async -> Void) {
            work = LatestVideoWork { request in
                guard !request.cancellation.isCancelled else { return }
                await prepare(request.source, request.cancellation)
            }
        }

        deinit { cancellation?.cancel() }

        /// Assigns the effective source and delivers one reply if it changed and is still current.
        public func replace(with source: VRSource?, completion: @escaping @MainActor () -> Void = {}) {
            guard self.source != source else { return }
            self.source = source
            cancellation?.cancel()
            work.onResult = nil
            guard let source else {
                cancellation = nil
                work.invalidate()
                return
            }
            let cancellation = CancellationFlag()
            self.cancellation = cancellation
            work.onResult = { _, _ in completion() }
            work.submit(Request(source: source, cancellation: cancellation))
        }
    }

    /// Estimate source sampling density at the center of the perspective. Draw at that density
    /// when practical, then let the display scaler resample the projected picture.
    public static func displayProjectionSize(sourceSize: CGSize, view: VRViewSnapshot, mode: ScaleMode = .auto) -> CGSize {
        let output = view.pixelSize
        guard mode != .bilinear, output.width > 0, output.height > 0 else { return output }
        let format = view.source.format
        let mesh = format.projection == .mesh
        let width = sourceSize.width / (format.stereoLayout == .sideBySide ? 2 : 1)
        let height = sourceSize.height / (format.stereoLayout == .topBottom ? 2 : 1)
        let bounds = view.source.bounds
        // Meshes have variable density. Use the nominal VR180 coverage as the estimate.
        let horizontal = mesh ? .pi : 2 * .pi * bounds.width
        let vertical = mesh ? .pi : .pi * bounds.height
        let density = max(width / horizontal, height / vertical)
        let aperture = tan(view.viewpoint.verticalFOV * .pi / 360)
        let fraction = 2 * aperture * density / output.height
        guard fraction.isFinite, fraction > 0, !ScalerChoice.neutralBand.contains(fraction) else { return output }
        // A few stable input sizes per doubling let the scaler reuse GPU textures as zoom changes.
        var level = exp2(ceil(log2(fraction) * 4) / 4)
        if fraction > 1 {
            // Cap extra samples per pixel and keep supersampled images within a UHD frame's area.
            let pixelBudget = 3840.0 * 2160.0
            level = min(level, 2, sqrt(pixelBudget / (output.width * output.height)))
            guard level > 1 / ScalerChoice.neutralBand.lowerBound else { return output }
            return CGSize(width: (output.width * level).rounded(.down), height: (output.height * level).rounded(.down))
        }
        return CGSize(width: max(1, (output.width * level).rounded()),
                      height: max(1, (output.height * level).rounded()))
    }

    public static func project(_ image: CIImage, view: VRViewSnapshot, size: CGSize) -> CIImage? {
        let extent = CGRect(origin: .zero, size: size)
        guard !extent.isInfinite, !extent.isEmpty, size.width.isFinite, size.height.isFinite,
              size.width >= 1, size.height >= 1, !image.extent.isInfinite, !image.extent.isEmpty else { return nil }
        let output = CGRect(x: 0, y: 0, width: size.width.rounded(), height: size.height.rounded())
        let source = view.source
        if !Thread.isMainThread && !assets.isPrepared(source) {
            assets.queue.sync { assets.prepare(source) }
        }
        let parameters = ViewParameters(view, size: output.size)
        let second = (view.eye == .right) != source.format.reversedEyes
        if source.format.projection == .mesh {
            guard let mesh = (second ? source.meshes.last : source.meshes.first),
                  let prepared = assets.mesh(mesh), !prepared.devices.isEmpty else { return nil }
            let draw = MeshDraw(mesh: prepared, parameters: parameters, source: image.extent, output: output)
            return try? VRMeshProcessor.apply(withExtent: output, inputs: [image], arguments: ["draw": draw])
        }
        guard let kernel = assets.panoramaKernel, source.bounds.width > 0, source.bounds.height > 0 else { return nil }
        var eye = image.extent
        switch source.format.stereoLayout {
        case .mono: break
        case .sideBySide:
            eye.size.width *= 0.5
            if second { eye.origin.x += eye.width }
        case .topBottom:
            eye.size.height *= 0.5
            if !second { eye.origin.y += eye.height }
        }
        guard eye.width >= 1, eye.height >= 1 else { return nil }
        let roi = eye.integral
        let rotation = parameters.viewToSource
        let up = parameters.worldUpInSource
        let height = parameters.viewerHeight
        func vector(_ v: SIMD3<Float>) -> CIVector { CIVector(x: CGFloat(v.x), y: CGFloat(v.y), z: CGFloat(v.z)) }
        func rectVector(_ r: CGRect) -> CIVector { CIVector(x: r.minX, y: r.minY, z: r.width, w: r.height) }
        return kernel.apply(extent: output, roiCallback: { _, _ in roi }, arguments: [
            image, rectVector(eye), rectVector(source.bounds),
            CIVector(x: output.width, y: output.height, z: CGFloat(parameters.tanX), w: CGFloat(parameters.tanY)),
            vector(rotation.columns.0), vector(rotation.columns.1), vector(rotation.columns.2),
            CIVector(x: CGFloat(up.x), y: CGFloat(up.y), z: CGFloat(up.z), w: CGFloat(-height / (1 + height)))
        ])
    }
}

private struct ViewParameters: Sendable {
    let viewToSource: simd_float3x3
    let tanX: Float
    let tanY: Float
    let worldUpInSource: SIMD3<Float>
    let viewerHeight: Float

    init(_ snapshot: VRViewSnapshot, size: CGSize) {
        let viewpoint = snapshot.viewpoint.constrained(to: snapshot.source)
        tanY = tan(Float(viewpoint.verticalFOV * .pi / 360))
        tanX = tanY * Float(size.width / size.height)
        let x = SIMD3<Float>(1, 0, 0), y = SIMD3<Float>(0, 1, 0), z = SIMD3<Float>(0, 0, 1)
        func turn(_ degrees: Double, about axis: SIMD3<Float>) -> simd_quatf {
            simd_quatf(angle: Float(degrees * .pi / 180), axis: axis)
        }
        // Viewer yaw looks right. The container's yaw rotates the source counterclockwise
        // about +Y; its clockwise roll about the forward axis is a rotation about +Z.
        let view = turn(-viewpoint.yaw, about: y) * turn(viewpoint.pitch, about: x) * turn(viewpoint.roll, about: z)
        let pose = snapshot.source.orientation
        let authored = turn(pose.yaw, about: y) * turn(pose.pitch, about: x) * turn(pose.roll, about: z)
        let cam = snapshot.cameraOrientation ?? SIMD4<Float>(0, 0, 0, 1)
        let length = simd_length_squared(cam)
        let camera = simd_quatf(vector: length.isFinite && length > 0 ? cam / sqrt(length) : SIMD4(0, 0, 0, 1))
        let worldToSource = authored.inverse * camera.inverse
        viewToSource = simd_float3x3(worldToSource * view)
        worldUpInSource = worldToSource.act(y)
        viewerHeight = Float(viewpoint.viewerHeight)
    }
}

private final class ProjectionAssets: @unchecked Sendable {
    let queue = DispatchQueue(label: "FrameScrub.VR.prepare", qos: .userInitiated)
    private let lock = NSLock()
    private var kernel: CIKernel?
    private var triedKernel = false
    private let meshes = NSMapTable<VRMesh, PreparedMesh>(keyOptions: [.weakMemory, .objectPointerPersonality],
                                                          valueOptions: .strongMemory)
    // Only the preparation queue compiles or uploads. Weak source keys release uploads on close.
    private lazy var pipelines = MTLCopyAllDevices().compactMap { device in
        (try? MeshPipeline(device)).map { (device, $0) }
    }

    var panoramaKernel: CIKernel? { lock.withLock { kernel } }
    func mesh(_ mesh: VRMesh) -> PreparedMesh? { lock.withLock { meshes.object(forKey: mesh) } }

    func isPrepared(_ source: VRSource) -> Bool {
        if source.format.projection == .mesh { return source.meshes.allSatisfy { mesh($0) != nil } }
        return lock.withLock { triedKernel }
    }

    func prepare(_ source: VRSource, cancellation: CancellationFlag? = nil) {
        guard cancellation?.isCancelled != true, !isPrepared(source) else { return }
        if source.format.projection == .mesh {
            for mesh in source.meshes where self.mesh(mesh) == nil {
                guard cancellation?.isCancelled != true else { return }
                let pipelines = self.pipelines
                guard cancellation?.isCancelled != true else { return }
                let prepared = PreparedMesh(mesh, pipelines: pipelines, cancellation: cancellation)
                guard cancellation?.isCancelled != true else { return }
                lock.withLock { meshes.setObject(prepared, forKey: mesh) }
            }
        } else {
            let compiled = VRProjectionShaders.panoramaKernel()
            lock.withLock {
                kernel = compiled
                triedKernel = true
            }
        }
    }
}

private struct MeshPipeline {
    let state: MTLRenderPipelineState

    init(_ device: MTLDevice) throws {
        let library = try device.makeLibrary(source: VRProjectionShaders.mesh, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "vrMeshVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "vrMeshFragment")
        descriptor.colorAttachments[0].pixelFormat = .rgba16Float
        state = try device.makeRenderPipelineState(descriptor: descriptor)
    }
}

private struct MeshBuffers {
    let pipeline: MeshPipeline
    let positions: MTLBuffer
    let coordinates: MTLBuffer
    let indices: MTLBuffer
}

// The published device buffers and pipeline stay read-only through draw completion.
private final class PreparedMesh: @unchecked Sendable {
    let devices: [UInt64: MeshBuffers]
    let indexCount: Int

    init(_ mesh: VRMesh, pipelines: [(MTLDevice, MeshPipeline)], cancellation: CancellationFlag?) {
        indexCount = mesh.indices.count
        var result: [UInt64: MeshBuffers] = [:]
        guard indexCount >= 3, indexCount.isMultiple(of: 3),
              !mesh.positions.isEmpty, mesh.positions.count == mesh.textureCoordinates.count,
              mesh.indices.allSatisfy({ $0 < mesh.positions.count }) else { devices = [:]; return }
        for (device, pipeline) in pipelines {
            guard cancellation?.isCancelled != true else { break }
            func upload<T>(_ values: [T]) -> MTLBuffer? {
                values.withUnsafeBytes { bytes in
                    guard let base = bytes.baseAddress else { return nil }
                    return device.makeBuffer(bytes: base, length: bytes.count, options: .storageModeShared)
                }
            }
            guard let positions = upload(mesh.positions), let coordinates = upload(mesh.textureCoordinates),
                  let indices = upload(mesh.indices) else { continue }
            result[device.registryID] = MeshBuffers(pipeline: pipeline, positions: positions,
                                                    coordinates: coordinates, indices: indices)
        }
        devices = result
    }
}

private final class MeshDraw: NSObject {
    let mesh: PreparedMesh
    let parameters: ViewParameters
    let source: CGRect
    let output: CGRect

    init(mesh: PreparedMesh, parameters: ViewParameters, source: CGRect, output: CGRect) {
        self.mesh = mesh
        self.parameters = parameters
        self.source = source
        self.output = output
    }
}

private final class VRMeshProcessor: CIImageProcessorKernel {
    override class var synchronizeInputs: Bool { false }
    override class var outputFormat: CIFormat { .RGBAh }
    override class func formatForInput(at inputIndex: Int32) -> CIFormat { .RGBAh }

    override class func roi(forInput inputIndex: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect {
        (arguments?["draw"] as? MeshDraw)?.source ?? .zero
    }

    override class func process(with inputs: [any CIImageProcessorInput]?, arguments: [String: Any]?,
                                output: any CIImageProcessorOutput) throws {
        guard let draw = arguments?["draw"] as? MeshDraw, let input = inputs?.first,
              let buffer = output.metalCommandBuffer, let buffers = draw.mesh.devices[buffer.device.registryID],
              let texture = input.metalTexture, let destination = output.metalTexture else { throw Failure.unavailable }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = destination
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { throw Failure.unavailable }
        let tile = output.region, full = draw.output, source = draw.source
        var camera = draw.parameters.viewToSource.transpose
        var frustum = SIMD2(draw.parameters.tanX, draw.parameters.tanY)
        let height = draw.parameters.viewerHeight
        var ground = SIMD4(camera * draw.parameters.worldUpInSource, height)
        // Convert full-image clip coordinates into this Core Image output tile.
        var tileTransform = SIMD4<Float>(Float(full.width / tile.width), Float(full.height / tile.height),
            Float((full.width - 2 * tile.minX) / tile.width - 1), Float((full.height - 2 * tile.minY) / tile.height - 1))
        // CI rectangles are bottom-up. Metal texture row 0 is the top row of the input region.
        var uvTransform = SIMD4<Float>(Float(source.width), -Float(source.height),
                                        Float(source.minX - input.region.minX), Float(input.region.maxY - source.minY))
        encoder.setRenderPipelineState(buffers.pipeline.state)
        encoder.setVertexBuffer(buffers.positions, offset: 0, index: 0)
        encoder.setVertexBuffer(buffers.coordinates, offset: 0, index: 1)
        encoder.setVertexBytes(&camera, length: MemoryLayout.size(ofValue: camera), index: 2)
        encoder.setVertexBytes(&frustum, length: MemoryLayout.size(ofValue: frustum), index: 3)
        encoder.setVertexBytes(&tileTransform, length: MemoryLayout.size(ofValue: tileTransform), index: 4)
        encoder.setVertexBytes(&ground, length: MemoryLayout.size(ofValue: ground), index: 5)
        encoder.setFragmentBytes(&uvTransform, length: MemoryLayout.size(ofValue: uvTransform), index: 0)
        encoder.setFragmentTexture(texture, index: 0)
        encoder.drawIndexedPrimitives(type: .triangle, indexCount: draw.mesh.indexCount, indexType: .uint32,
                                      indexBuffer: buffers.indices, indexBufferOffset: 0, instanceCount: height == 0 ? 1 : 2)
        encoder.endEncoding()
        buffer.addCompletedHandler { [mesh = draw.mesh] _ in withExtendedLifetime(mesh) {} }
    }

    private enum Failure: Error { case unavailable }
}
