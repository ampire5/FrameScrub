import CoreImage
import Metal
import simd
import Synchronization
import Testing
@testable import FrameScrubCore

@Suite struct VRProjectionPreparationTests {
    @Test @MainActor func aWindowSkipsSupersededMeshPreparationAndDelivery() async throws {
        let format = VRFormat(projection: .mesh)
        func source() -> VRSource {
            .init(format: format, meshes: [.init(positions: [.zero], textureCoordinates: [.zero], indices: [0])])
        }
        let a = source(), b = source(), c = source(), independent = source()
        let uploads = Mutex<[VRSource]>([])
        let began = Mutex(false)
        let abandonedA = Mutex(false)
        let hold = AsyncStream<Void>.makeStream()
        let window = VRProjectionRenderer.Preparation { source, cancellation in
            uploads.withLock { $0.append(source) }
            if source == a {
                began.withLock { $0 = true }
                for await _ in hold.stream {}
                abandonedA.withLock { $0 = cancellation.isCancelled }
            }
        }
        let otherWindow = VRProjectionRenderer.Preparation { source, _ in uploads.withLock { $0.append(source) } }
        var delivered: [VRSource] = []
        defer { hold.continuation.finish() }
        window.replace(with: a) { delivered.append(a) }
        try #require(await eventually { began.withLock { $0 } })
        window.replace(with: b) { delivered.append(b) }
        window.replace(with: c) { delivered.append(c) }
        otherWindow.replace(with: independent) { delivered.append(independent) }
        try #require(await eventually { delivered.contains(independent) })
        hold.continuation.finish()
        try #require(await eventually { delivered.contains(c) })
        #expect(abandonedA.withLock { $0 })
        #expect(uploads.withLock { $0 } == [a, independent, c])
        #expect(delivered == [independent, c])
    }
}

@Suite(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "VR projection renders on Metal"))
struct VRProjectionTests {
    private let size = CGSize(width: 65, height: 65)
    private let context = CIContext(mtlDevice: MTLCreateSystemDefaultDevice()!,
                                   options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])

    private func patch(_ color: CIColor, _ x: Int, _ y: Int, _ w: Int, _ h: Int) -> CIImage {
        CIImage(color: color).cropped(to: CGRect(x: x, y: y, width: w, height: h))
    }

    private func project(_ image: CIImage, _ source: VRSource, eye: VREye = .left,
                         view: VRViewpoint = .init(), camera: SIMD4<Float>? = nil) throws -> CIImage {
        let snapshot = VRViewSnapshot(source: source, viewpoint: view, eye: eye, pixelSize: size, cameraOrientation: camera)
        let result = try #require(VRProjectionRenderer.project(image, view: snapshot, size: size))
        #expect(result.extent == CGRect(origin: .zero, size: size))
        return result
    }

    private func pixel(_ image: CIImage, _ x: Int = 32, _ y: Int = 32) -> SIMD4<Float> {
        var value = SIMD4<Float>.zero
        context.render(image, toBitmap: &value, rowBytes: 16, bounds: CGRect(x: x, y: y, width: 1, height: 1),
                       format: .RGBAf, colorSpace: nil)
        return value
    }

    @Test @MainActor func windowPreparationMakesTheLatestMeshAvailableToTheMainThread() async throws {
        let source = VRSource(format: .init(projection: .mesh), meshes: [
            .init(positions: [SIMD3(-1, -1, -1), SIMD3(1, -1, -1), SIMD3(-1, 1, -1), SIMD3(1, 1, -1)],
                  textureCoordinates: [SIMD2(0, 0), SIMD2(1, 0), SIMD2(0, 1), SIMD2(1, 1)],
                  indices: [0, 1, 2, 2, 1, 3])
        ])
        let image = patch(.green, 0, 0, 64, 32)
        let view = VRViewSnapshot(source: source, pixelSize: size)
        let preparation = VRProjectionRenderer.Preparation()
        #expect(VRProjectionRenderer.project(image, view: view, size: size) == nil)
        await withCheckedContinuation { continuation in
            preparation.replace(with: source) { continuation.resume() }
        }
        let prepared = try #require(VRProjectionRenderer.project(image, view: view, size: size))
        #expect(pixel(prepared) == SIMD4(0, 1, 0, 1))
    }

    @Test func packedEyesIncludeOrderCorrectionAndOffsetSourceOrigin() throws {
        for layout in [VRStereoLayout.sideBySide, .topBottom] {
            let full = patch(.blue, 3, 8, 128, 64)
            let left = layout == .sideBySide ? patch(.red, 3, 8, 64, 64) : patch(.red, 3, 40, 128, 32)
            let image = left.composited(over: full)
            for reversed in [false, true] {
                let source = VRSource(format: .init(projection: .equirectangular180, stereoLayout: layout, reversedEyes: reversed))
                let nominal = try project(image, source)
                let other = try project(image, source, eye: .right)
                #expect(pixel(nominal) == (reversed ? SIMD4(0, 0, 1, 1) : SIMD4(1, 0, 0, 1)))
                #expect(pixel(other) == (reversed ? SIMD4(1, 0, 0, 1) : SIMD4(0, 0, 1, 1)))
            }
        }
    }

    @Test func hemisphereAndAuthoredTileEndAtOpaqueBlack() throws {
        let image = patch(.green, 0, 0, 128, 64)
        let hemisphere = VRSource(format: .init(projection: .equirectangular180))
        let edge = try project(image, hemisphere, view: .init(yaw: 90))
        #expect(pixel(edge, 2) == SIMD4(0, 1, 0, 1))
        #expect(pixel(edge, 62) == SIMD4(0, 0, 0, 1))

        // This tile starts at the equator and covers only the lower hemisphere.
        let bottom = VRSource(format: .init(projection: .equirectangular360), bounds: CGRect(x: 0, y: 0.5, width: 1, height: 0.5))
        let tiled = try project(image, bottom)
        #expect(pixel(tiled, 32, 2) == SIMD4(0, 1, 0, 1))
        #expect(pixel(tiled, 32, 62) == SIMD4(0, 0, 0, 1))
    }

    @Test func seamBlendsBothEndsOfOnlyTheSelectedEye() throws {
        let full = patch(.green, 0, 0, 128, 32)
        let image = patch(.red, 0, 0, 32, 32).composited(over: patch(.blue, 32, 0, 32, 32).composited(over: full))
        let source = VRSource(format: .init(projection: .equirectangular360, stereoLayout: .sideBySide))
        let seam = try project(image, source, view: .init(yaw: 180))
        #expect(pixel(seam, 4) == SIMD4(0, 0, 1, 1))
        #expect(pixel(seam, 60) == SIMD4(1, 0, 0, 1))
        let mixed = pixel(seam)
        #expect(abs(mixed.x - 0.5) < 0.01 && mixed.y == 0 && abs(mixed.z - 0.5) < 0.01)
    }

    @Test func metadataPoseAndCameraRotateTheMappedSource() throws {
        // Front is green. A 90° rotation around +Y places the original right-hand marker in front.
        let image = patch(.red, 84, 0, 24, 64).composited(over: patch(.green, 0, 0, 128, 64))
        let format = VRFormat(projection: .equirectangular360)
        let original = VRSource(format: format)
        let posed = VRSource(format: format, orientation: .init(yaw: 90))
        let orientation = simd_quatf(angle: .pi / 2, axis: SIMD3(0, 1, 0))
        #expect(try pixel(project(image, original)) == SIMD4(0, 1, 0, 1))
        #expect(try pixel(project(image, posed)) == SIMD4(1, 0, 0, 1))
        #expect(try pixel(project(image, original, camera: orientation.vector)) == SIMD4(1, 0, 0, 1))
        #expect(try pixel(project(image, posed, camera: orientation.inverse.vector)) == SIMD4(0, 1, 0, 1))
        #expect(try pixel(project(image, original, camera: .zero)) == SIMD4(0, 1, 0, 1))
    }

    @Test func viewerRollTurnsTheHorizonAroundTheCenter() throws {
        let image = patch(.red, 0, 48, 128, 16).composited(over: patch(.green, 0, 0, 128, 64))
        let source = VRSource(format: .init(projection: .equirectangular180))
        let level = try project(image, source, view: .init(verticalFOV: 120))
        let tilted = try project(image, source, view: .init(verticalFOV: 120, roll: 90))
        #expect(pixel(level, 32, 62) == SIMD4(1, 0, 0, 1))
        #expect(pixel(tilted, 62, 32) == SIMD4(1, 0, 0, 1))
        #expect(pixel(tilted) == pixel(level))
    }

    @Test func loweringTheViewerBringsTheGroundCloserAndHoldsTheHorizon() throws {
        let mesh = VRSource(format: .init(projection: .mesh), meshes: [
            .init(positions: [SIMD3(-50, -50, -50), SIMD3(50, -50, -50), SIMD3(-50, 50, -50), SIMD3(50, 50, -50)],
                  textureCoordinates: [SIMD2(0, 0), SIMD2(1, 0), SIMD2(0, 1), SIMD2(1, 1)],
                  indices: [0, 1, 2, 2, 1, 3])
        ])
        let sources = [VRSource(format: .init(projection: .equirectangular180)),
                       VRSource(format: .init(projection: .equirectangular360)), mesh]
        for source in sources {
            // Sky, distant ground and near ground. The mesh is rectilinear, the panoramas angular.
            let boundary = source.format.projection == .mesh ? 14 : 22
            let image = patch(.blue, 0, 34, 128, 30)
                .composited(over: patch(.green, 0, boundary, 128, 64 - boundary))
                .composited(over: patch(.red, 0, 0, 128, 64))
            let nominal = try project(image, source, view: .init(verticalFOV: 90))
            let lowered = try project(image, source, view: .init(verticalFOV: 90, viewerHeight: -0.5))
            let raised = try project(image, source, view: .init(verticalFOV: 90, viewerHeight: 0.5))
            let rolled = try project(image, source, view: .init(verticalFOV: 90, roll: 90, viewerHeight: -0.5))
            #expect(pixel(nominal, 32, 20) == SIMD4(0, 1, 0, 1))
            #expect(pixel(lowered, 32, 20) == SIMD4(1, 0, 0, 1))
            #expect(pixel(rolled, 20, 32) == pixel(lowered, 32, 20))
            #expect(pixel(nominal, 32, 10) == SIMD4(1, 0, 0, 1))
            #expect(pixel(raised, 32, 10) == SIMD4(0, 1, 0, 1))
            for row in 32..<65 {
                #expect(pixel(lowered, 32, row) == pixel(nominal, 32, row))
                #expect(pixel(raised, 32, row) == pixel(nominal, 32, row))
            }
        }
    }

    @Test func screenDownscalingSmoothsFineDiagonalsInTheProjection() throws {
        let width = 2048, height = 1024
        var bytes = Data(count: width * height * 4)
        bytes.withUnsafeMutableBytes { storage in
            let pixels = storage.bindMemory(to: UInt32.self)
            for y in 0..<height {
                for x in 0..<width {
                    pixels[y * width + x] = (x + y) % 4 < 2 ? 0xff00_0000 : 0xffff_ffff
                }
            }
        }
        let image = CIImage(bitmapData: bytes, bytesPerRow: width * 4, size: .init(width: width, height: height),
                            format: .RGBA8, colorSpace: nil)
        let size = CGSize(width: 193, height: 109)
        let source = VRSource(format: .init(projection: .equirectangular360))
        let view = VRViewSnapshot(source: source, pixelSize: size)
        let input = VRProjectionRenderer.displayProjectionSize(sourceSize: image.extent.size, view: view)
        let projection = try #require(VRProjectionRenderer.project(image, view: view, size: input))
        let picture = input == size ? projection : ImageScaling.lanczos(projection, to: size)
        #expect(picture.extent == CGRect(origin: .zero, size: size))
        let crop = CGRect(x: 48, y: 27, width: 96, height: 54)
        var output = [SIMD4<Float>](repeating: .zero, count: Int(crop.width * crop.height))
        context.render(picture, toBitmap: &output, rowBytes: Int(crop.width) * MemoryLayout<SIMD4<Float>>.stride,
                       bounds: crop, format: .RGBAf, colorSpace: nil)
        // Subpixel stripes should converge toward midgray, without erasing the picture's mean luminance.
        let error = output.reduce(0.0) { $0 + pow(Double($1.x) - 0.5, 2) } / Double(output.count)
        #expect(sqrt(error) < 0.15)
    }

    @Test func perEyeMeshUsesPackedUVsClipsCoverageAndPreservesHDR() throws {
        let hdr = CIImage(bitmapData: withUnsafeBytes(of: SIMD4<Float>(2, 0, 0, 1)) { Data($0) },
                          bytesPerRow: 16, size: CGSize(width: 1, height: 1), format: .RGBAf, colorSpace: nil)
        let image = hdr.clampedToExtent().cropped(to: CGRect(x: 0, y: 16, width: 32, height: 16))
            .composited(over: patch(.green, 0, 0, 32, 16).composited(over: patch(.blue, 0, 0, 64, 32)))
        func quad(u: Float) -> VRMesh {
            VRMesh(positions: [SIMD3(-0.4, -1, -1), SIMD3(0.4, -1, -1), SIMD3(-0.4, 1, -1), SIMD3(0.4, 1, -1)],
                   textureCoordinates: [SIMD2(u, 0), SIMD2(u + 0.5, 0), SIMD2(u, 1), SIMD2(u + 0.5, 1)],
                   indices: [0, 1, 2, 2, 1, 3])
        }
        let source = VRSource(format: .init(projection: .mesh, stereoLayout: .sideBySide), meshes: [quad(u: 0), quad(u: 0.5)])
        let left = try project(image, source), right = try project(image, source, eye: .right)
        #expect(pixel(left, 32, 50) == SIMD4(2, 0, 0, 1))
        #expect(pixel(left, 32, 14) == SIMD4(0, 1, 0, 1))
        #expect(pixel(right, 32, 50) == SIMD4(0, 0, 1, 1))
        #expect(pixel(left, 1, 32) == SIMD4(0, 0, 0, 1))
        #expect(pixel(right, 63, 32) == SIMD4(0, 0, 0, 1))
    }
}
