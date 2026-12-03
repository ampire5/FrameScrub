import CoreGraphics
import CFFmpeg
import Foundation
import Testing
import zlib
@testable import FrameScrubCore

@Suite struct VRViewingTests {
    @Test func explicitHintsRequireCoverageAndPacking() {
        #expect(VRFormat.filenameHint("landscape.180_SBS.mp4") == VRFormat(projection: .equirectangular180, stereoLayout: .sideBySide))
        #expect(VRFormat.filenameHint("view-vr360-bt.mov") == VRFormat(projection: .equirectangular360, stereoLayout: .topBottom, reversedEyes: true))
        #expect(VRFormat.filenameHint("wide.7680x2160.mov") == nil)
        #expect(VRFormat.filenameHint("concert.180p.mp4") == nil)
        #expect(VRFormat.filenameHint("my.SBS.mp4") == nil)
        #expect(VRFormat.filenameHint("clip_VR180_8K_HSBS.mp4") == VRFormat(projection: .equirectangular180, stereoLayout: .sideBySide))
        #expect(VRFormat.filenameHint("clip.360.3D.TAB.mp4") == VRFormat(projection: .equirectangular360, stereoLayout: .topBottom))
        #expect(VRFormat.filenameHint("clip.180.SBS.360.mp4") == nil)
        #expect(VRFormat.filenameHint("clip.VR180.SBS.8K.TB.mp4") == nil)
        #expect(VRFormat.filenameHint("clip.VR180.fisheye.SBS.mp4") == nil)
    }

    @Test func roundedMetadataKeepsRecordedHemisphereBounds() throws {
        let (projection, bounds) = try #require(VRSource.tiledCoverage(left: (1 << 30) - 200_000,
                                                                      right: 1 << 30, top: 0, bottom: 0))
        #expect(projection == .equirectangular180)
        #expect(bounds.width > 0.5)
        #expect(VRSource.tiledCoverage(left: 0, right: 0, top: 0, bottom: 0)?.0 == .equirectangular360)
    }

    @Test func viewpointWrapsOrClamps() {
        let view = VRViewpoint(yaw: 195, pitch: -110, verticalFOV: .nan)
        #expect(view.constrained(to: .equirectangular360) == VRViewpoint(yaw: -165, pitch: -90))
        #expect(view.constrained(to: .equirectangular180) == VRViewpoint(yaw: 90, pitch: -90))
        #expect(VRSource(format: .init(projection: .equirectangular180)).bounds == CGRect(x: 0.25, y: 0, width: 0.5, height: 1))
    }

    @Test func horizonTiltRoundTripsAndDefaultsToLevelForSavedViews() throws {
        let old = Data(#"{"yaw":15,"pitch":-12,"verticalFOV":42}"#.utf8)
        let level = try JSONDecoder().decode(VRViewpoint.self, from: old)
        #expect(level == VRViewpoint(yaw: 15, pitch: -12, verticalFOV: 42))
        let tilted = VRViewpoint(yaw: 15, pitch: -12, verticalFOV: 42, roll: 200)
            .constrained(to: .equirectangular180)
        #expect(tilted.roll == -160)
        let encoded = try JSONEncoder().encode(tilted)
        #expect(try JSONDecoder().decode(VRViewpoint.self, from: encoded) == tilted)
    }

    @Test func viewerHeightRoundTripsAndOldFramingResumesAtRecordingHeight() throws {
        let centered = VRViewpoint(yaw: 15, pitch: -12, verticalFOV: 42, roll: 20)
        for oldKey in ["verticalShift", "viewerHeight"] {
            let old = Data(#"{"yaw":15,"pitch":-12,"verticalFOV":42,"roll":20,"\#(oldKey)":0.3}"#.utf8)
            #expect(try JSONDecoder().decode(VRViewpoint.self, from: old) == centered)
        }
        var raised = centered
        raised.viewerHeight = VRViewpoint.heightStep
        let encoded = try JSONEncoder().encode(raised)
        #expect(try JSONDecoder().decode(VRViewpoint.self, from: encoded) == raised)
        raised.viewerHeight = 10
        #expect(raised.constrained(to: .equirectangular180).viewerHeight == VRViewpoint.heightLimit)
    }

    @Test func displayUpscalingUsesPerEyeDensityAndKeepsOutputBounded() {
        let drawable = CGSize(width: 1920, height: 1080)
        let packed = CGSize(width: 3840, height: 1920)
        let source = VRSource(format: .init(projection: .equirectangular360, stereoLayout: .topBottom))
        var view = VRViewSnapshot(source: source, pixelSize: drawable)
        let standard = VRProjectionRenderer.displayProjectionSize(sourceSize: packed, view: view)
        #expect(standard.width < drawable.width)
        #expect(standard.height < drawable.height)
        #expect(abs(standard.width / standard.height - drawable.width / drawable.height) < 0.002)
        view.viewpoint.yaw = 120
        view.viewpoint.roll = 30
        #expect(VRProjectionRenderer.displayProjectionSize(sourceSize: packed, view: view) == standard)
        view.viewpoint.verticalFOV = 30
        #expect(VRProjectionRenderer.displayProjectionSize(sourceSize: packed, view: view).height < standard.height)
        #expect(VRProjectionRenderer.displayProjectionSize(sourceSize: CGSize(width: 12000, height: 12000), view: view) == drawable)
    }

    @Test func displayDownscalingHonorsBilinearAndLimitsTheProjectionArea() {
        let source = VRSource(format: .init(projection: .equirectangular180, stereoLayout: .sideBySide))
        let packed = CGSize(width: 7680, height: 4320)
        var view = VRViewSnapshot(source: source, viewpoint: .init(verticalFOV: 100), pixelSize: .init(width: 1024, height: 440))
        #expect(VRProjectionRenderer.displayProjectionSize(sourceSize: packed, view: view, mode: .bilinear) == view.pixelSize)
        #expect(VRProjectionRenderer.displayProjectionSize(sourceSize: packed, view: view) == CGSize(width: 2048, height: 880))
        view.pixelSize = CGSize(width: 2560, height: 1440)
        #expect(VRProjectionRenderer.displayProjectionSize(sourceSize: packed, view: view) == CGSize(width: 3840, height: 2160))
    }

    @Test func authoredTileAndPoseBoundTheLookDirection() {
        let south = VRSource(format: .init(projection: .equirectangular360),
                             bounds: CGRect(x: 0, y: 0.5, width: 1, height: 0.5))
        let edge = VRViewpoint(yaw: 45, pitch: 70).constrained(to: south)
        #expect(abs(edge.yaw - 45) < 0.00001)
        #expect(abs(edge.pitch) < 0.00001)
        let hemisphere = VRSource(format: .init(projection: .equirectangular180), orientation: .init(yaw: 80))
        #expect(VRViewpoint(yaw: -150).constrained(to: hemisphere).yaw == -150)
        #expect(abs(VRViewpoint(yaw: 40).constrained(to: hemisphere).yaw - 10) < 0.00001)
    }

    @Test func selectedSphericalStreamAndEyeOrder() throws {
        let media = try MediaSource(url: Fixtures.url(Fixtures.withAudio))
        #expect(media.vrSource == nil)
        let par = media.videoStream.pointee.codecpar!
        let sphere = try #require(av_packet_side_data_new(&par.pointee.coded_side_data, &par.pointee.nb_coded_side_data,
            AV_PKT_DATA_SPHERICAL, MemoryLayout<AVSphericalMapping>.size, 0))
        // Adding the next entry can reallocate the AVPacketSideData array. Its payload stays owned by FFmpeg.
        let sphericalPayload = try #require(sphere.pointee.data)
        let stereo = try #require(av_packet_side_data_new(&par.pointee.coded_side_data, &par.pointee.nb_coded_side_data,
            AV_PKT_DATA_STEREO3D, MemoryLayout<AVStereo3D>.size, 0))
        var mapping = AVSphericalMapping()
        mapping.projection = AV_SPHERICAL_EQUIRECTANGULAR_TILE
        mapping.bound_left = 1 << 30
        mapping.bound_right = 1 << 30
        mapping.yaw = 45 << 16
        var layout = AVStereo3D()
        layout.type = AV_STEREO3D_TOPBOTTOM
        layout.flags = AV_STEREO3D_FLAG_INVERT
        UnsafeMutableRawPointer(stereo.pointee.data).storeBytes(of: layout, as: AVStereo3D.self)
        func write(_ projection: AVSphericalProjection) {
            mapping.projection = projection
            UnsafeMutableRawPointer(sphericalPayload).storeBytes(of: mapping, as: AVSphericalMapping.self)
        }
        write(AV_SPHERICAL_EQUIRECTANGULAR_TILE)
        let resolved = try #require(media.metadata.vrSource(videoStreamIndex: Int(media.videoStreamIndex)))
        #expect(resolved.format == VRFormat(projection: .equirectangular180, stereoLayout: .topBottom, reversedEyes: true))
        #expect(abs(resolved.bounds.width - 0.5) < 1e-8)
        #expect(resolved.orientation.yaw == 45)
        #expect(media.metadata.vrSource(videoStreamIndex: Int(media.audioStreamIndex!)) == nil)
        write(AV_SPHERICAL_EQUIRECTANGULAR)
        #expect(media.vrSource?.format.projection == .equirectangular360)
        write(AV_SPHERICAL_HALF_EQUIRECTANGULAR)
        #expect(media.vrSource?.format.projection == .equirectangular180)
        write(AV_SPHERICAL_RECTILINEAR)
        #expect(media.vrSource == nil)
        write(AV_SPHERICAL_CUBEMAP)
        #expect(media.vrSource == nil)
    }
}

extension VRViewingTests {
    // Three rays (-1,-1,-1), (1,-1,-1), (0,1,-1), with a single authored triangle.
    static let rawMesh = Data(base64Encoded: "AAAAAOwfsaNyYXcgAAAALm1lc2gAAAADv4AAAAAAAAA/gAAAAAAAAwAlAEDAUAAAAAEAAAAAAAMJAA==")!
    static let compressedMesh = Data(base64Encoded: "AAAAAHu6wmJkZmw4Y2Bg0MtNLc5gYGBg3t/AAAb2EJqZQZXB4UAAkMUI4XMyAAA=")!

    @Test func rawAndDeflatedMeshDecodeToSameTriangle() throws {
        for bytes in [Self.rawMesh, Self.compressedMesh] {
            let meshes = try #require(VRContainerMetadata.decodeMeshes(bytes))
            #expect(meshes.count == 1)
            #expect(meshes[0].positions == [SIMD3(-1,-1,-1), SIMD3(1,-1,-1), SIMD3(0,1,-1)])
            #expect(meshes[0].textureCoordinates == [SIMD2(0,0), SIMD2(1,0), SIMD2(0,1)])
            #expect(meshes[0].indices == [0,1,2])
        }
        var corrupt = Self.rawMesh
        corrupt[corrupt.count - 1] ^= 1
        #expect(VRContainerMetadata.decodeMeshes(corrupt) == nil)
        // Recompute the checksum so validation reaches the count and delta-index decoders.
        for (offset, replacement) in [(20, UInt8(0x7f)), (Self.rawMesh.count - 2, UInt8(0xff))] {
            var invalid = Self.rawMesh
            invalid[offset] = replacement
            let checksum = invalid.withUnsafeBytes {
                UInt32(crc32(0, $0.bindMemory(to: UInt8.self).baseAddress! + 8, UInt32(invalid.count - 8))).bigEndian
            }
            withUnsafeBytes(of: checksum) { invalid.replaceSubrange(4..<8, with: $0) }
            #expect(VRContainerMetadata.decodeMeshes(invalid) == nil)
        }
        #expect(VRContainerMetadata.decodeMeshes(Self.compressedMesh.prefix(18)) == nil)
    }
}

extension VRViewingTests {
    /// Small seekable movie structure with an empty edit before the three camera samples.
    private func meshMovie(equirectangular: Bool = false, mode: UInt8 = 4, rotation: Bool = true,
                           packets: [Data]? = nil, samplesPerChunk: Int = 4, gapBeforeChunk: Int? = nil,
                           wideOffsets: Bool = false, legacyXML: String? = nil, includeV2: Bool = true) -> Data {
        func words(_ values: UInt32...) -> Data {
            var data = Data()
            for value in values {
                withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) }
            }
            return data
        }
        func box(_ type: String, _ data: Data) -> Data {
            words(UInt32(data.count + 8)) + Data(type.utf8) + data
        }
        func descriptor(_ entry: Data) -> Data { box("stsd", words(0, 1) + entry) }
        func trackID(_ id: UInt32) -> Data { box("tkhd", words(0, 0, 0, id)) }
        func table(_ boxes: Data) -> Data { box("minf", box("stbl", boxes)) }
        func header(_ type: String) -> Data { box(type, words(0, 0, 0, 1000)) }
        let pose = box("prhd", words(0, 12 << 16, 0, 0))
        let geometry = equirectangular ? box("equi", words(0, 0, 0, 1 << 30, 1 << 30)) : box("mshp", Self.compressedMesh)
        let projection = box("sv3d", box("proj", pose + geometry))
        let stereo = box("st3d", Data([0, 0, 0, 0, mode]))
        let visual = box("avc1", Data(repeating: 0, count: 78) + (includeV2 ? stereo + projection : Data()))
        let uuid = words(0xffcc8263, 0xf8554a93, 0x8814587a, 0x02521fdd)
        let legacy = legacyXML.map { box("uuid", uuid + Data($0.utf8)) } ?? Data()
        let video = box("trak", trackID(11) + box("mdia", table(descriptor(visual))) + legacy)
        let record: UInt32 = rotation ? 0 : 0x0000_0200  // Type 2 (gyroscope), little endian.
        var samples = words(record, 0, 0, 0, record, 0, (Float.pi / 2).bitPattern.byteSwapped, 0, 1, 0, 0, 0)
        let entry = descriptor(box("camm", Data(repeating: 0, count: 8)))
        let sampleCount = UInt32(packets?.count ?? 3)
        let chunk = box("stsc", words(0, 1, 1, packets == nil ? 3 : UInt32(samplesPerChunk), 1))
        let timing = box("stts", words(0, 1, sampleCount, 1000))
        var offset = box("stco", words(0, 1, 8))
        var lengths = box("stsz", words(0, 16, 3))
        if let packets {
            samples = Data()
            let chunkCount = packets.count / samplesPerChunk
            precondition(chunkCount * samplesPerChunk == packets.count)
            var addresses = words(0, UInt32(chunkCount))
            var sizes = words(0, 0, sampleCount)
            for (i, packet) in packets.enumerated() {
                if i.isMultiple(of: samplesPerChunk) {
                    if i / samplesPerChunk == gapBeforeChunk { samples += Data(repeating: 0, count: 96 << 10) }
                    if wideOffsets { addresses += words(0) }
                    addresses += words(UInt32(samples.count + 8))
                }
                sizes += words(UInt32(packet.count))
                samples += packet
            }
            offset = box(wideOffsets ? "co64" : "stco", addresses)
            lengths = box("free", Data(repeating: 0, count: 8 << 10)) + box("stsz", sizes)
        }
        let edits = box("edts", box("elst", words(0, 2, 1000, .max, 1 << 16, sampleCount * 1000, 0, 1 << 16)))
        let handler = box("hdlr", words(0, 0) + Data("meta".utf8))
        let media = box("mdia", header("mdhd") + handler + table(entry + chunk + timing + offset + lengths))
        let camera = box("trak", trackID(12) + edits + media)
        return box("mdat", samples) + box("moov", header("mvhd") + camera + video)
    }

    private func rotationPacket(_ radians: Float = .pi / 2) -> Data {
        var data = Data(repeating: 0, count: 8)
        withUnsafeBytes(of: radians.bitPattern.littleEndian) { data.append(contentsOf: $0) }
        data.append(contentsOf: [0, 0, 0, 0])
        return data
    }

    private func sensorPacket(size: Int = 20) -> Data {
        var data = Data(repeating: 0, count: size)
        data[2] = 2
        return data
    }

    private func motionInput(_ data: Data) throws -> (ReadCache, CountingByteSource) {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try data.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let source = try CountingByteSource(url: file)
        return (try ReadCache(url: file, budgetBytes: 0, source: source), source)
    }

    @Test func mixedCammTrackFindsRotationsBetweenItsOriginalProbePoints() throws {
        let sensors: Set<Int> = [0, 1, 2, 3, 20, 40, 79]
        let packets = (0..<80).map { sensors.contains($0) ? sensorPacket() : rotationPacket() }
        let (cache, io) = try motionInput(meshMovie(packets: packets))
        let motion = try #require(VRContainerMetadata.read(cache: cache, videoTrackID: 11, videoStartSeconds: 1)?.motion)
        #expect(cache.stats.bytesFromFile < 32 << 10)
        let angle = try #require(motion.orientation(at: 5))
        #expect(abs(angle.y + sin(Float.pi / 4)) < 0.0001)

        let cancelledAt = io.readCalls + 2
        #expect(VRContainerMetadata.read(cache: cache, videoTrackID: 11,
                                         cancelled: { io.readCalls >= cancelledAt }) == nil)
        #expect(io.readCalls == cancelledAt)
    }

    @Test func failedAndCancelledMotionReadsLeaveTheSameTimeRetryable() throws {
        let (cache, io) = try motionInput(meshMovie())
        let motion = try #require(VRContainerMetadata.read(cache: cache, videoTrackID: 11, videoStartSeconds: 1)?.motion)
        io.failNext = 1
        #expect(motion.orientation(at: 0) == nil)
        #expect(!motion.containsCachedTime(0))
        let cancelledAt = io.readCalls + 1
        #expect(motion.orientation(at: 0, cancelled: { io.readCalls >= cancelledAt }) == nil)
        #expect(io.readCalls == cancelledAt)
        #expect(!motion.containsCachedTime(0))
        #expect(motion.orientation(at: 0) == SIMD4<Float>(0, 0, 0, 1))
        let beforeCached = io.readCalls
        #expect(motion.orientation(at: 2) == nil)
        #expect(motion.containsCachedTime(2))
        #expect(io.readCalls == beforeCached)
    }

    @Test func anUnprobedSectionCanEnableStabilizationWhenVisited() throws {
        for hasRotation in [false, true] {
            let packets = (0..<80).map { $0 == 63 && hasRotation ? rotationPacket() : sensorPacket() }
            let (cache, _) = try motionInput(meshMovie(packets: packets))
            let motion = try #require(VRContainerMetadata.read(cache: cache, videoTrackID: 11, videoStartSeconds: 1)?.motion)
            #expect(!motion.hasKnownOrientation)
            #expect((motion.orientation(at: 63) != nil) == hasRotation)
            #expect(motion.hasKnownOrientation == hasRotation)
        }
    }

    @Test(arguments: [false, true]) func variableCammWindowsReadTableRangesAndSparseBracket(wideOffsets: Bool) throws {
        let packets = (0..<192).map {
            $0.isMultiple(of: 7) ? sensorPacket(size: 24) : rotationPacket($0 < 96 ? .pi / 2 : .pi / 4)
        }
        let (cache, io) = try motionInput(meshMovie(packets: packets, gapBeforeChunk: 24, wideOffsets: wideOffsets))
        let motion = try #require(VRContainerMetadata.read(cache: cache, videoTrackID: 11, videoStartSeconds: 1)?.motion)
        func measure(_ name: String, at seconds: Double, angle: Float, calls ceiling: Int, bytes limit: Int64) throws {
            let beforeCalls = io.readCalls, beforeBytes = cache.stats.bytesFromFile
            let result = try #require(motion.orientation(at: seconds))
            let calls = io.readCalls - beforeCalls, bytes = cache.stats.bytesFromFile - beforeBytes
            print("CAMM \(wideOffsets ? "co64" : "stco") \(name) \(calls) reads, \(bytes) bytes")
            #expect(abs(result.y + sin(angle / 2)) < 0.0001)
            #expect(calls <= ceiling)
            #expect(bytes <= limit)
        }
        try measure("contiguous", at: 23.5, angle: .pi / 2, calls: 3, bytes: 1024)
        try measure("sparse chunk boundary", at: 95.5, angle: 3 * .pi / 8, calls: 4, bytes: 1024)
    }

    @Test func readyOnlyPreviewDoesNotResolveColdCameraMotion() async throws {
        let packets = Array(repeating: rotationPacket(), count: 80)
        let (cache, io) = try motionInput(meshMovie(packets: packets))
        let metadata = try #require(VRContainerMetadata.read(cache: cache, videoTrackID: 11, videoStartSeconds: 1))
        let source = try #require(metadata.source)
        let motion = try #require(metadata.motion)
        let (video, index) = try openIndexed(Fixtures.h264)
        let frame = try #require(try VideoDecoder(source: video, index: index).nextFrame())
        let frameCache = FrameCache(budgetBytes: 32 << 20)
        frameCache.insert(frame)
        let render: @Sendable (DecodedFrame, Int, VRCameraMotion.Orientation) -> CGImage? = { frame, width, orientation in
            guard orientation != .pending else { return nil }
            return VRPreviewPicture.render(frame, view: VRViewSnapshot(
                source: source, pixelSize: VRPreviewPicture.size(width: width), cameraOrientation: orientation.rotation))
        }
        func makeProvider() -> PreviewProvider {
            PreviewProvider(url: video.url, index: index, rotationClockwise: 0, widthPixels: 80,
                            policy: .network, frameCache: frameCache,
                            renderThumbnail: { frame, seconds, width in render(frame, width, motion.resolveOrientation(at: seconds)) },
                            canRenderReadyThumbnail: { motion.containsCachedTime($0) },
                            renderReadyThumbnail: { frame, seconds, width in render(frame, width, motion.cachedOrientationState(at: seconds)) })
        }
        let provider = makeProvider()
        defer { provider.stop() }
        let finished = Locked(0), images = Locked(0)
        provider.onRequestFinished = { finished.mutate { $0 += 1 } }
        provider.onImage = { _ in images.mutate { $0 += 1 } }

        let before = io.readCalls
        #expect(!provider.canReuse(seconds: 0))
        provider.request(seconds: 0, readyOnly: true)
        try #require(await eventually { finished.value == 1 })
        #expect(io.readCalls == before)
        #expect(images.value == 0)
        #expect(!motion.containsCachedTime(0))

        provider.request(seconds: 0)
        try #require(await eventually { finished.value == 2 })
        #expect(io.readCalls > before)
        #expect(images.value == 1)
        #expect(motion.cachedOrientation(at: 0) != nil && provider.decodeCount == 0)

        let warm = makeProvider()
        defer { warm.stop() }
        warm.onImage = { _ in images.mutate { $0 += 1 } }
        let warmed = io.readCalls
        #expect(warm.canReuse(seconds: 0))
        warm.request(seconds: 0, readyOnly: true)
        try #require(await eventually { images.value == 2 })
        #expect(io.readCalls == warmed && warm.decodeCount == 0)
    }

    @Test func fastStartIsOptionalAndLargeMediaPayloadsAreSkipped() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let length = 512 << 20
        var header = withUnsafeBytes(of: UInt32(length).bigEndian) { Data($0) }
        header.append(contentsOf: "mdat".utf8)
        try header.write(to: file)
        let handle = try FileHandle(forWritingTo: file)
        try handle.seek(toOffset: UInt64(length))
        try handle.write(contentsOf: meshMovie(equirectangular: true))
        try handle.close()
        let cache = try ReadCache(url: file, budgetBytes: 0)
        #expect(VRContainerMetadata.read(cache: cache, videoTrackID: 11)?.source?.format.reversedEyes == true)
        #expect(cache.stats.bytesFromFile < 16_384)
    }

    @Test func unrelatedCammSensorsKeepTheMeshWithoutStabilization() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try meshMovie(rotation: false).write(to: file)
        let cache = try ReadCache(url: file, budgetBytes: 0)
        let parsed = try #require(VRContainerMetadata.read(cache: cache, videoTrackID: 11))
        #expect(parsed.source?.format.projection == .mesh)
        #expect(parsed.motion == nil)
    }

    @Test func rightFirstEquirectAndUnsupportedCustomPacking() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        func source(mode: UInt8) throws -> VRSource? {
            try meshMovie(equirectangular: true, mode: mode).write(to: file)
            let cache = try ReadCache(url: file, budgetBytes: 0)
            return try #require(VRContainerMetadata.read(cache: cache, videoTrackID: 11)).source
        }
        #expect(try source(mode: 4)?.format == VRFormat(projection: .equirectangular180, stereoLayout: .sideBySide, reversedEyes: true))
        #expect(try source(mode: 3) == nil)
    }

    @Test func readsLegacyPanoramaCoverageAndPrefersV2() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        func read(cropped: Int, left: Int, includeV2: Bool = false) throws -> VRSource? {
            let xml = """
                <s:Video xmlns:s="http://ns.google.com/videos/1.0/spherical/">
                    <s:Spherical>true</s:Spherical><s:Stitched>true</s:Stitched>
                    <s:ProjectionType>equirectangular</s:ProjectionType><s:StereoMode>left-right</s:StereoMode>
                    <s:FullPanoWidthPixels>4096</s:FullPanoWidthPixels>
                    <s:CroppedAreaImageWidthPixels>\(cropped)</s:CroppedAreaImageWidthPixels>
                    <s:CroppedAreaLeftPixels>\(left)</s:CroppedAreaLeftPixels>
                    <s:FullPanoHeightPixels>1024</s:FullPanoHeightPixels>
                    <s:CroppedAreaImageHeightPixels>1024</s:CroppedAreaImageHeightPixels>
                </s:Video>
                """
            try meshMovie(equirectangular: true, legacyXML: xml, includeV2: includeV2).write(to: file)
            let cache = try ReadCache(url: file, budgetBytes: 0)
            defer { cache.close() }
            return VRContainerMetadata.read(cache: cache, videoTrackID: 11)?.source
        }
        let half = try #require(try read(cropped: 2048, left: 1024))
        #expect(half.format == VRFormat(projection: .equirectangular180, stereoLayout: .sideBySide))
        #expect(half.bounds == CGRect(x: 0.25, y: 0, width: 0.5, height: 1))
        let full = try #require(try read(cropped: 4096, left: 0))
        #expect(full.format.projection == .equirectangular360)
        #expect(full.bounds == CGRect(x: 0, y: 0, width: 1, height: 1))
        #expect(try read(cropped: 4000, left: 1000) == nil)
        #expect(try read(cropped: 4096, left: 0, includeV2: true)?.format == VRFormat(projection: .equirectangular180, stereoLayout: .sideBySide, reversedEyes: true))
    }

    @Test func selectedMovieTrackAndEditedCameraSamples() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try meshMovie().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let io = try CountingByteSource(url: file)
        let cache = try ReadCache(url: file, budgetBytes: 0, source: io)
        #expect(VRContainerMetadata.read(cache: cache, videoTrackID: 11, cancelled: { true }) == nil)
        #expect(io.readCalls == 0)
        #expect(VRContainerMetadata.read(cache: cache, videoTrackID: 10) == nil)
        let parsed = try #require(VRContainerMetadata.read(cache: cache, videoTrackID: 11, videoStartSeconds: 1))
        let source = try #require(parsed.source)
        #expect(source.orientation.yaw == 12)
        #expect(source.format.reversedEyes)
        #expect(source.meshes.map { $0.textureCoordinates[0].x } == [0, 0.5])
        let motion = try #require(parsed.motion)
        #expect(motion.orientation(at: 0) == SIMD4(0, 0, 0, 1))
        let reads = io.readCalls
        #expect(motion.containsCachedTime(0.5))
        let middle = try #require(motion.cachedOrientation(at: 0.5))
        #expect(abs(middle.y + sin(Float.pi / 8)) < 0.0001)
        #expect(motion.orientation(at: 0.5) == middle)
        #expect(motion.cachedOrientation(at: 2) == nil)
        #expect(motion.containsCachedTime(2))
        #expect(motion.orientation(at: 4) == nil)
        #expect(io.readCalls == reads)
        let noEditOffset = try #require(VRContainerMetadata.read(cache: cache, videoTrackID: 11)?.motion)
        #expect(noEditOffset.orientation(at: 0.5) == nil)
        #expect(noEditOffset.orientation(at: 1) == SIMD4(0, 0, 0, 1))
    }
}
