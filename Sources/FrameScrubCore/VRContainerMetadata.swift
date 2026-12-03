import Foundation
import simd
import zlib

/// Extra metadata that FFmpeg does not expose. Run on a cancellable media worker, never on the display thread.
public struct VRContainerMetadata: Sendable {
    public let source: VRSource?
    public let motion: VRCameraMotion?

    /// MP4 track IDs are independent of FFmpeg stream indices. Skip media payloads, including large mdat atoms.
    public static func read(cache: ReadCache, videoTrackID: Int, videoStartSeconds: Double = 0, demuxedSource: VRSource? = nil,
                            cancelled: () -> Bool = { false }) -> Self? {
        guard videoTrackID > 0, videoStartSeconds.isFinite, !cancelled() else { return nil }
        return try? withoutActuallyEscaping(cancelled) { isCancelled in
            let input = VRAtomReader(cache: cache, cancelled: isCancelled)
            guard let movie = try input.children(0..<cache.fileSize, stopAt: "moov").first(where: { $0.type == "moov" })
            else { return nil }
            let contents = try input.children(movie.body)
            let tracks = contents.filter { $0.type == "trak" }
            var declaration: VRDeclaration = .absent
            for track in tracks {
                let atoms = try input.children(track.body)
                guard let header = atoms.first(where: { $0.type == "tkhd" }) else { continue }
                let data = try input.prefix(header, count: 32)
                let idOffset = try data.u8(0) == 1 ? 20 : 12
                guard try Int(data.u32(idOffset)) == videoTrackID else { continue }
                guard let media = atoms.first(where: { $0.type == "mdia" }),
                      let table = try input.sampleTable(media), let description = try input.child(table, "stsd")
                else { return nil }
                declaration = try input.sourceDeclaration(description)
                if case .absent = declaration, let legacy = try input.legacyProjection(atoms, demuxed: demuxedSource) {
                    declaration = .authored(legacy)
                }
                break
            }
            guard case .authored(let source) = declaration, !isCancelled() else { return nil }
            guard source?.format.projection == .mesh else { return .init(source: source, motion: nil) }
            var motion: VRCameraMotion?
            if let header = contents.first(where: { $0.type == "mvhd" }),
               let scale = try? input.timescale(header), scale > 0 {
                for track in tracks {
                    guard !isCancelled() else { return nil }
                    if let found = try? input.motion(track: track, movieScale: scale, videoStart: videoStartSeconds) {
                        if found.hasKnownOrientation {
                            motion = found
                            break
                        }
                        if motion == nil { motion = found }
                    }
                }
            }
            guard !isCancelled() else { return nil }
            return .init(source: source, motion: motion)
        }
    }

    /// Full mshp payload starting at the version field (no size/fourcc).
    static func decodeMeshes(_ bytes: Data, cancelled: () -> Bool = { false }) -> [VRMesh]? {
        try? parseMeshes(bytes, cancelled: cancelled)
    }

    private static func parseMeshes(_ bytes: Data, cancelled: () -> Bool) throws -> [VRMesh] {
        // A typical 40×40 VR180 grid has 1,600 vertices. These file-format limits also cap inflated input and GPU data.
        let limit = 4 << 20
        guard bytes.count >= 12, bytes.count <= limit, try bytes.u32(0) == 0,
              bytes.withUnsafeBytes({ ptr in
                  crc32(0, ptr.bindMemory(to: UInt8.self).baseAddress! + 8, UInt32(bytes.count - 8))
              }) == (try bytes.u32(4)) else { throw VRParse.invalid }
        let payload: Data
        switch try bytes.fourCC(8) {
        case "raw ": payload = bytes.subdata(in: 12..<bytes.count)
        case "dfl8":
            var stream = z_stream()
            guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK
            else { throw VRParse.invalid }
            defer { inflateEnd(&stream) }
            payload = try bytes.withUnsafeBytes { ptr in
                stream.next_in = UnsafeMutablePointer(mutating: ptr.bindMemory(to: UInt8.self).baseAddress! + 12)
                stream.avail_in = UInt32(bytes.count - 12)
                var output = Data()
                var chunk = [UInt8](repeating: 0, count: 32 << 10)
                while !cancelled() {
                    let status = chunk.withUnsafeMutableBufferPointer { buffer in
                        stream.next_out = buffer.baseAddress
                        stream.avail_out = UInt32(buffer.count)
                        return inflate(&stream, Z_NO_FLUSH)
                    }
                    let n = chunk.count - Int(stream.avail_out)
                    guard output.count <= limit - n else { throw VRParse.invalid }
                    output.append(contentsOf: chunk.prefix(n))
                    if status == Z_STREAM_END { return output }
                    guard status == Z_OK, n > 0 else { throw VRParse.invalid }
                }
                throw CancellationError()
            }
        default: throw VRParse.invalid
        }

        var offset = 0, boxCount = 0
        var result: [VRMesh] = []
        while offset < payload.count {
            let length = try Int(payload.u32(offset))
            guard !cancelled(), boxCount < 128, length >= 8, length <= payload.count - offset else { throw VRParse.invalid }
            if try payload.fourCC(offset + 4) == "mesh" {
                guard result.count < 2 else { throw VRParse.invalid }
                let data = payload.subdata(in: (offset + 8)..<(offset + length))
                try result.append(decodeMesh(data, cancelled: cancelled))
            }
            offset += length
            boxCount += 1
        }
        guard !result.isEmpty else { throw VRParse.invalid }
        return result
    }

    private static func decodeMesh(_ data: Data, cancelled: () -> Bool) throws -> VRMesh {
        let count = try Int(data.u32(0))
        guard (1...65_536).contains(count), count <= (data.count - 4) / 4 else { throw VRParse.invalid }
        var coordinates: [Float] = []
        coordinates.reserveCapacity(count)
        for i in 0..<count {
            let f = try Float(bitPattern: data.u32(4 + 4*i))
            guard f.isFinite else { throw VRParse.invalid }
            coordinates.append(f)
        }
        let vertexOffset = 4 + count * 4
        let vertices = try Int(data.u32(vertexOffset))
        let coordBits = Int.bitWidth - (count * 2 - 1).leadingZeroBitCount
        var bits = VRBits(data: data, bit: (vertexOffset + 4) * 8)
        guard (3...65_536).contains(vertices), vertices * 5 * coordBits <= bits.remaining else { throw VRParse.invalid }
        var positions: [SIMD3<Float>] = [], uv: [SIMD2<Float>] = []
        positions.reserveCapacity(vertices)
        uv.reserveCapacity(vertices)
        var previous = [Int](repeating: 0, count: 5)
        for i in 0..<vertices {
            if i % 256 == 0 && cancelled() { throw CancellationError() }
            for j in previous.indices {
                previous[j] += try bits.delta(coordBits)
                guard coordinates.indices.contains(previous[j]) else { throw VRParse.invalid }
            }
            let position = SIMD3(coordinates[previous[0]], coordinates[previous[1]], coordinates[previous[2]])
            let tex = SIMD2(coordinates[previous[3]], coordinates[previous[4]])
            let length = simd_length_squared(position)
            guard length.isFinite, length > 0, (0...1).contains(tex.x), (0...1).contains(tex.y) else { throw VRParse.invalid }
            positions.append(position)
            uv.append(tex)
        }
        bits.align()
        let lists = try bits.word()
        guard (1...256).contains(lists) else { throw VRParse.invalid }
        let vertexBits = Int.bitWidth - (vertices * 2 - 1).leadingZeroBitCount
        var triangles: [UInt32] = []
        for _ in 0..<lists {
            let texture = try bits.take(8), mode = try bits.take(8), n = try bits.word()
            guard texture == 0, mode <= 2, (3...262_144).contains(n), mode != 0 || n % 3 == 0,
                  n * vertexBits <= bits.remaining else { throw VRParse.invalid }
            let size = mode == 0 ? n : (n - 2) * 3
            guard size <= 393_216 - triangles.count else { throw VRParse.invalid }
            var index = 0, first: UInt32 = 0, older: UInt32 = 0, last: UInt32 = 0
            for i in 0..<n {
                if i % 1024 == 0 && cancelled() { throw CancellationError() }
                index += try bits.delta(vertexBits)
                guard positions.indices.contains(index) else { throw VRParse.invalid }
                let current = UInt32(index)
                if mode == 0 { triangles.append(current) }
                else if i >= 2 {
                    if mode == 2 { triangles.append(contentsOf: [first, last, current]) }
                    else if i.isMultiple(of: 2) { triangles.append(contentsOf: [older, last, current]) }
                    else { triangles.append(contentsOf: [last, older, current]) }
                }
                if i == 0 { first = current }
                older = last
                last = current
            }
            bits.align()
        }
        return VRMesh(positions: positions, textureCoordinates: uv, indices: triangles)
    }
}

private enum VRParse: Error { case invalid }

private extension Data {
    func u8(_ i: Int) throws -> UInt8 {
        guard i >= 0, i < count else { throw VRParse.invalid }
        return self[startIndex + i]
    }
    func u32(_ i: Int) throws -> UInt32 {
        guard i >= 0, i <= count - 4 else { throw VRParse.invalid }
        return withUnsafeBytes { UInt32(bigEndian: $0.loadUnaligned(fromByteOffset: i, as: UInt32.self)) }
    }
    func u64(_ i: Int) throws -> UInt64 {
        guard i >= 0, i <= count - 8 else { throw VRParse.invalid }
        return withUnsafeBytes { UInt64(bigEndian: $0.loadUnaligned(fromByteOffset: i, as: UInt64.self)) }
    }
    func fourCC(_ i: Int) throws -> String {
        guard i >= 0, i <= count - 4 else { throw VRParse.invalid }
        return String(decoding: self[(startIndex + i)..<(startIndex + i + 4)], as: UTF8.self)
    }
}

private struct VRBits {
    let data: Data
    var bit: Int
    var remaining: Int { data.count * 8 - bit }
    mutating func align() { bit = (bit + 7) & ~7 }
    mutating func take(_ n: Int) throws -> Int {
        guard n <= remaining else { throw VRParse.invalid }
        var result = 0, left = n
        while left > 0 {
            let count = min(8 - bit % 8, left)
            let value = Int(data[bit / 8]) >> (8 - bit % 8 - count)
            result = (result << count) | (value & ((1 << count) - 1))
            left -= count
            bit += count
        }
        return result
    }
    mutating func delta(_ n: Int) throws -> Int {
        let value = try take(n)
        return value.isMultiple(of: 2) ? value >> 1 : -(value >> 1) - 1
    }
    mutating func word() throws -> Int {
        let value = try data.u32(bit / 8)
        bit += 32
        return Int(value)
    }
}

private enum VRDeclaration { case absent, authored(VRSource?) }

private struct VRAtom {
    let type: String
    let body: Range<Int64>
}

/// Walk only known container paths. Unexpected sizes and excessive table/header nesting never expand a read.
private final class VRAtomReader {
    let cache: ReadCache
    let cancelled: () -> Bool
    var budget = 8 << 20
    var boxes = 2_048
    // Small adjacent headers share a range even when the user's shared read cache is disabled.
    var page = Data(), pageStart: Int64 = -1

    init(cache: ReadCache, cancelled: @escaping () -> Bool) {
        self.cache = cache
        self.cancelled = cancelled
    }
    func bytes(_ at: Int64, _ size: Int) throws -> Data {
        guard !cancelled() else { throw CancellationError() }
        guard size >= 0, at >= 0, at <= cache.fileSize - Int64(size) else { throw VRParse.invalid }
        if pageStart >= 0, at >= pageStart, at - pageStart <= Int64(page.count - size) {
            let local = Int(at - pageStart)
            return page.subdata(in: local..<(local + size))
        }
        let n = size <= 4096 ? Int(min(4096, cache.fileSize - at)) : size
        let data = try exactBytes(at, n)
        guard n != size || size <= 4096 else { return data }
        pageStart = at
        page = data
        return data.prefix(size)
    }
    func exactBytes(_ at: Int64, _ n: Int) throws -> Data {
        guard budget >= n else { throw VRParse.invalid }
        budget -= n
        return try VRAtomReader.range(cache, at, n, cancelled: cancelled)
    }
    static func range(_ cache: ReadCache, _ at: Int64, _ size: Int, cancelled: () -> Bool = { false }) throws -> Data {
        guard size >= 0, at >= 0, at <= cache.fileSize - Int64(size) else { throw VRParse.invalid }
        var data = Data(count: size), cursor = ReadCursor()
        try data.withUnsafeMutableBytes { ptr in
            var offset = 0
            while offset < size {
                guard !cancelled() else { throw CancellationError() }
                let position = at + Int64(offset)
                let cached = cache.isCached(block: position / Int64(ReadCache.blockSize))
                let n = try cache.read(at: position, count: min(64 << 10, size - offset),
                                       into: ptr.baseAddress! + offset, cached: cached, cursor: &cursor, readAhead: false)
                guard n > 0 else { throw POSIXError(.EIO) }
                offset += n
            }
        }
        return data
    }
    func prefix(_ atom: VRAtom, count: Int) throws -> Data {
        try bytes(atom.body.lowerBound, min(count, Int(atom.body.count)))
    }
    func children(_ range: Range<Int64>, stopAt: String? = nil) throws -> [VRAtom] {
        var position = range.lowerBound, result: [VRAtom] = []
        while position < range.upperBound {
            let left = range.upperBound - position
            guard boxes > 0, left >= 8 else { throw VRParse.invalid }
            boxes -= 1
            let data = try bytes(position, Int(min(16, left)))
            let n = try data.u32(0), type = try data.fourCC(4)
            let header: Int64 = n == 1 ? 16 : 8
            let length: Int64
            if n == 1 {
                guard let size = try Int64(exactly: data.u64(8)) else { throw VRParse.invalid }
                length = size
            } else {
                length = n == 0 ? left : Int64(n)
            }
            guard length >= header, length <= left else { throw VRParse.invalid }
            let end = position + length
            result.append(.init(type: type, body: (position + header)..<end))
            if type == stopAt { break }
            position = end
        }
        return result
    }
    func child(_ atom: VRAtom, _ type: String) throws -> VRAtom? {
        try children(atom.body, stopAt: type).first { $0.type == type }
    }
    func sampleTable(_ media: VRAtom) throws -> VRAtom? {
        guard let minf = try child(media, "minf") else { return nil }
        return try child(minf, "stbl")
    }
    func descriptions(_ atom: VRAtom) throws -> [VRAtom] {
        let header = try prefix(atom, count: 8)
        guard try header.u32(0) == 0, try header.u32(4) == 1, atom.body.count >= 8 else { throw VRParse.invalid }
        return try children((atom.body.lowerBound + 8)..<atom.body.upperBound)
    }
    func sourceDeclaration(_ description: VRAtom) throws -> VRDeclaration {
        let entries = try descriptions(description)
        guard entries.count == 1, let entry = entries.first, entry.body.count >= 78 else { return .absent }
        let atoms = try children((entry.body.lowerBound + 78)..<entry.body.upperBound)
        guard let sv3d = atoms.first(where: { $0.type == "sv3d" }) else { return .absent }
        return .authored(try? projection(sv3d, stereo: atoms.first(where: { $0.type == "st3d" })))
    }

    func legacyProjection(_ atoms: [VRAtom], demuxed: VRSource?) throws -> VRSource? {
        // Spherical Video V1 stores its declaration on the track under this UUID.
        let uuid = Data([0xff, 0xcc, 0x82, 0x63, 0xf8, 0x55, 0x4a, 0x93, 0x88, 0x14, 0x58, 0x7a, 0x02, 0x52, 0x1f, 0xdd])
        let namespace = "http://ns.google.com/videos/1.0/spherical/"
        for atom in atoms where atom.type == "uuid" && (17...32_768).contains(atom.body.count) {
            guard try prefix(atom, count: 16) == uuid else { continue }
            let bytes = try bytes(atom.body.lowerBound + 16, atom.body.count - 16)
            guard let xml = String(data: Data(bytes.prefix { $0 != 0 }), encoding: .utf8),
                  !xml.contains("<!DOCTYPE"), !xml.contains("<!ENTITY"),
                  let document = try? XMLDocument(xmlString: xml, options: .nodeLoadExternalEntitiesNever),
                  let nodes = try? document.nodes(forXPath: "//*") else { return nil }
            let names: Set<String> = ["Spherical", "ProjectionType", "StereoMode", "FullPanoWidthPixels",
                "FullPanoHeightPixels", "CroppedAreaImageWidthPixels", "CroppedAreaImageHeightPixels",
                "CroppedAreaLeftPixels", "CroppedAreaTopPixels"]
            var fields: [String: String] = [:]
            for node in nodes where node.uri == namespace {
                if let name = node.localName, names.contains(name), let value = node.stringValue {
                    fields[name] = value.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            guard fields["Spherical"] == "true", fields["ProjectionType"] == "equirectangular" else { return nil }
            func axis(full: String, extent: String, start: String) -> (Double, Double)? {
                if fields[full] == nil, fields[extent] == nil, fields[start] == nil { return (0, 1) }
                guard let total = fields[full].flatMap(Int.init), let length = fields[extent].flatMap(Int.init),
                      let offset = Int(fields[start] ?? "0"), length > 0, total >= length,
                      offset >= 0, offset <= total - length else { return nil }
                return (Double(offset) / Double(total), Double(length) / Double(total))
            }
            guard let (x, width) = axis(full: "FullPanoWidthPixels", extent: "CroppedAreaImageWidthPixels", start: "CroppedAreaLeftPixels"),
                  let (y, height) = axis(full: "FullPanoHeightPixels", extent: "CroppedAreaImageHeightPixels", start: "CroppedAreaTopPixels"),
                  fields["CroppedAreaImageWidthPixels"] != nil || fields["CroppedAreaImageHeightPixels"] != nil else { return nil }
            let layout: VRStereoLayout
            switch fields["StereoMode"] {
            case "left-right": layout = .sideBySide
            case "top-bottom": layout = .topBottom
            case "mono": layout = .mono
            case nil: layout = demuxed?.format.stereoLayout ?? .mono
            default: return nil
            }
            let format = VRFormat(projection: VRSource.equirectangularProjection(width: width), stereoLayout: layout,
                                  reversedEyes: demuxed?.format.stereoLayout == layout && demuxed?.format.reversedEyes == true)
            return VRSource(format: format, orientation: demuxed?.orientation ?? .init(),
                            bounds: CGRect(x: x, y: y, width: width, height: height))
        }
        return nil
    }
    func projection(_ sv3d: VRAtom, stereo: VRAtom?) throws -> VRSource? {
        guard let proj = try child(sv3d, "proj") else { return nil }
        let fields = try children(proj.body)
        var pose = VROrientation()
        if let header = fields.first(where: { $0.type == "prhd" }) {
            let p = try prefix(header, count: 16)
            guard try p.u32(0) == 0 else { return nil }
            func angle(_ n: Int) throws -> Double { try Double(Int32(bitPattern: p.u32(n))) / 65_536 }
            pose = try VROrientation(yaw: angle(4), pitch: angle(8), roll: angle(12))
            guard abs(pose.yaw) <= 180, abs(pose.pitch) <= 90, abs(pose.roll) <= 180 else { return nil }
        }
        var mode: UInt8 = 0
        if let stereo {
            let data = try prefix(stereo, count: 5)
            guard try data.u32(0) == 0 else { return nil }
            mode = try data.u8(4)
        }
        // FFmpeg's MOV demuxer drops the right-left and custom st3d modes. A verified V2
        // declaration takes precedence over demuxed/v1 geometry for the same track.
        if let equi = fields.first(where: { $0.type == "equi" }) {
            guard !fields.contains(where: { $0.type == "mshp" || $0.type == "cbmp" }),
                  [0, 1, 2, 4].contains(mode) else { return nil }
            let data = try prefix(equi, count: 20)
            guard try data.u32(0) == 0,
                  let (type, bounds) = try VRSource.tiledCoverage(left: data.u32(12), right: data.u32(16),
                                                                  top: data.u32(4), bottom: data.u32(8)) else { return nil }
            let layout: VRStereoLayout = mode == 0 ? .mono : (mode == 1 ? .topBottom : .sideBySide)
            return .init(format: .init(projection: type, stereoLayout: layout, reversedEyes: mode == 4),
                         orientation: pose, bounds: bounds)
        }
        guard !fields.contains(where: { $0.type == "cbmp" }), let mshp = fields.first(where: { $0.type == "mshp" }),
              mshp.body.count <= 4 << 20,
              let meshes = try VRContainerMetadata.decodeMeshes(bytes(mshp.body.lowerBound, mshp.body.count), cancelled: cancelled)
        else { return nil }
        guard mode <= 4, mode != 3 || meshes.count == 2, mode != 0 || meshes.count == 1 else { return nil }
        if mode == 0 || mode == 3 {
            let layout: VRStereoLayout = mode == 3 ? .sideBySide : .mono
            return .init(format: .init(projection: .mesh, stereoLayout: layout), orientation: pose, meshes: meshes)
        }
        let layout: VRStereoLayout = mode == 1 ? .topBottom : .sideBySide
        let reversed = mode == 4
        // Physical slot order allows the renderer to use the same eye-order flag as a packed equirectangular source.
        let packed = (0...1).map { slot in
            let eye = reversed ? 1 - slot : slot
            let mesh = meshes.count == 1 ? meshes[0] : meshes[eye]
            let coords = mesh.textureCoordinates.map { uv in
                layout == .sideBySide ? SIMD2((uv.x + Float(slot)) * 0.5, uv.y)
                    : SIMD2(uv.x, (uv.y + Float(1 - slot)) * 0.5)
            }
            return VRMesh(positions: mesh.positions, textureCoordinates: coords, indices: mesh.indices)
        }
        return .init(format: .init(projection: .mesh, stereoLayout: layout, reversedEyes: reversed), orientation: pose, meshes: packed)
    }

    func timescale(_ header: VRAtom) throws -> Double {
        let data = try prefix(header, count: 24)
        let version = try data.u8(0)
        guard version <= 1 else { throw VRParse.invalid }
        return try Double(data.u32(version == 0 ? 12 : 20))
    }
}

private struct VRTimeRun: Sendable {
    let first: Int
    let tick: Double
    let duration: Double
}

private struct VRChunkRun: Sendable {
    let first: Int
    let chunk: Int
    let perChunk: Int
}

private struct VREdit: Sendable {
    let start: Double
    let end: Double
    let mediaStart: Double?
}

private extension Array {
    /// Last element at or before a position in an ordered table.
    func lastIndexBefore(_ includes: (Element) -> Bool) -> Int? {
        var low = 0, high = count
        while low < high {
            let middle = (low + high) / 2
            if includes(self[middle]) { low = middle + 1 } else { high = middle }
        }
        return low == 0 ? nil : low - 1
    }
}

/// Only the timing/chunk runs live for the session. Packet offsets and variable sizes remain in the source.
/// Display reads bounded, immutable sample windows under a short lock. Workers perform all source I/O outside it.
public final class VRCameraMotion: @unchecked Sendable {
    public enum Orientation: Equatable, Sendable {
        case pending
        case unavailable
        case resolved(SIMD4<Float>)

        public var rotation: SIMD4<Float>? {
            if case let .resolved(value) = self { return value }
            return nil
        }
    }

    private let cache: ReadCache
    private let times: [VRTimeRun]
    private let chunks: [VRChunkRun]
    private let offsets: Int64
    private let wideOffsets: Bool
    private let sizes: Int64
    private let fixedSize: Int
    private let sampleCount: Int
    private let scale: Double
    private let endTick: Double
    private let videoStart: Double
    private let edits: [VREdit]

    private struct Window {
        let first: Int
        let samples: [Orientation]

        func orientation(_ left: Int, _ right: Int, alpha: Float) -> Orientation {
            guard left >= first, right < first + samples.count else { return .pending }
            let a = samples[left - first], b = samples[right - first]
            if left == right { return a }
            if a == .unavailable || b == .unavailable { return .unavailable }
            guard let a = a.rotation, let b = b.rotation else { return .pending }
            return .resolved(simd_slerp(simd_quatf(vector: a), simd_quatf(vector: b), alpha).vector)
        }
    }
    private let lock = NSLock()
    private var windows: [Window] = []
    private var foundOrientation = false
    public var hasKnownOrientation: Bool { lock.withLock { foundOrientation } }

    fileprivate init(cache: ReadCache, times: [VRTimeRun], chunks: [VRChunkRun], offsets: Int64, wide: Bool,
                     sizes: Int64, fixedSize: Int, sampleCount: Int, scale: Double, endTick: Double,
                     videoStart: Double, edits: [VREdit]) {
        self.cache = cache
        self.times = times
        self.chunks = chunks
        self.offsets = offsets
        wideOffsets = wide
        self.sizes = sizes
        self.fixedSize = fixedSize
        self.sampleCount = sampleCount
        self.scale = scale
        self.endTick = endTick
        self.videoStart = videoStart
        self.edits = edits
    }

    private func bracket(_ seconds: Double) -> (Int, Int, Float)? {
        guard seconds.isFinite, seconds >= 0 else { return nil }
        var movie = seconds + videoStart
        if !edits.isEmpty {
            guard let i = edits.lastIndexBefore({ $0.start <= movie }), movie < edits[i].end,
                  let media = edits[i].mediaStart else { return nil }
            movie = movie - edits[i].start + media
        }
        var tick = movie * scale
        // Preserve an exact sample when PTS/time-base conversion differs by a few ulps.
        if abs(tick.rounded() - tick) <= 8 * tick.ulp { tick = tick.rounded() }
        guard tick >= 0, tick < endTick, let run = times.lastIndexBefore({ $0.tick <= tick }) else { return nil }
        let time = times[run]
        let relative = (tick - time.tick) / time.duration
        let index = time.first + Int(relative.rounded(.down))
        guard index >= 0, index < sampleCount else { return nil }
        let alpha = Float(relative - relative.rounded(.down))
        return (index, alpha > 0 ? min(index + 1, sampleCount - 1) : index, alpha)
    }

    private func cached(_ a: Int, _ b: Int, _ alpha: Float) -> Orientation {
        let snapshot = lock.withLock { windows }
        for window in snapshot.reversed() {
            let orientation = window.orientation(a, b, alpha: alpha)
            if orientation != .pending { return orientation }
        }
        return .pending
    }

    public func containsCachedTime(_ sourceSeconds: Double) -> Bool {
        cachedOrientationState(at: sourceSeconds) != .pending
    }

    public func cachedOrientation(at sourceSeconds: Double) -> SIMD4<Float>? {
        cachedOrientationState(at: sourceSeconds).rotation
    }

    public func cachedOrientationState(at sourceSeconds: Double) -> Orientation {
        guard let (a, b, alpha) = bracket(sourceSeconds) else { return .unavailable }
        return cached(a, b, alpha)
    }

    /// Source seconds are relative to the first video PTS, including for reverse playback, export and virtual cuts.
    public func orientation(at sourceSeconds: Double, cancelled: () -> Bool = { false }) -> SIMD4<Float>? {
        resolveOrientation(at: sourceSeconds, cancelled: cancelled).rotation
    }

    public func resolveOrientation(at sourceSeconds: Double, cancelled: () -> Bool = { false }) -> Orientation {
        guard !cancelled() else { return .pending }
        guard let (a, b, alpha) = bracket(sourceSeconds) else { return .unavailable }
        let hit = cached(a, b, alpha)
        if hit != .pending { return hit }
        let local = try? withoutActuallyEscaping(cancelled) { isCancelled in
            try readWindow(a, b, using: VRAtomReader(cache: cache, cancelled: isCancelled))
        }
        guard let local, !cancelled() else { return .pending }
        lock.withLock {
            if windows.count >= 4 { windows.removeFirst() }
            windows.append(local)
            if !foundOrientation { foundOrientation = local.samples.contains { $0.rotation != nil } }
        }
        return local.orientation(a, b, alpha: alpha)
    }

    private func readWindow(_ a: Int, _ b: Int, using input: VRAtomReader) throws -> Window {
        let start = max(0, a - 8), end = min(sampleCount - 1, max(b, a + 23))
        let offsets = try packetOffsets(start...end, using: input)
        var samples = offsets.map { $0 == nil ? Orientation.unavailable : .pending }
        let packets = offsets.enumerated().compactMap { index, offset in offset.map { (index: index, offset: $0) } }
        let sorted = packets.sorted { $0.offset < $1.offset }
        if let first = sorted.first, let last = sorted.last, last.offset - first.offset <= (64 << 10) - 16 {
            try readPackets(sorted, into: &samples, using: input)
        } else if let target = packets.first(where: { $0.index == a - start || $0.index == b - start }) {
            // At an interleave boundary read the group around the first bracket and the other bracket separately.
            let near = sorted.filter { abs($0.offset - target.offset) <= 16 << 10 }
            try readPackets(near, into: &samples, using: input)
            if let other = packets.first(where: { $0.index == b - start && abs($0.offset - target.offset) > 16 << 10 }) {
                try readPackets([other], into: &samples, using: input)
            }
        }
        return Window(first: start, samples: samples)
    }

    private func readPackets(_ sorted: [(index: Int, offset: Int64)], into samples: inout [Orientation],
                             using input: VRAtomReader) throws {
        guard let first = sorted.first?.offset, let last = sorted.last?.offset else { return }
        let bytes = try input.exactBytes(first, Int(last - first) + 16)
        for packet in sorted {
            let rotation = Self.rotation(bytes, at: Int(packet.offset - first))
            samples[packet.index] = rotation.map(Orientation.resolved) ?? .unavailable
        }
    }

    fileprivate static func rotation(_ bytes: Data, at start: Int) -> SIMD4<Float>? {
        guard start >= 0, start <= bytes.count - 16, (try? bytes.u32(start)) == 0 else { return nil }
        let axis: SIMD3<Float> = bytes.withUnsafeBytes { ptr in
            func value(_ offset: Int) -> Float {
                Float(bitPattern: UInt32(littleEndian: ptr.loadUnaligned(fromByteOffset: start + offset, as: UInt32.self)))
            }
            // CAMM uses +Y down, +Z forward. Conjugate both coordinate frames into OpenGL axes.
            return .init(value(4), -value(8), -value(12))
        }
        let angle = simd_length(axis)
        guard angle.isFinite else { return nil }
        if angle == 0 { return .init(0, 0, 0, 1) }
        return simd_quatf(angle: angle, axis: axis / angle).vector
    }

    /// Test a bounded prefix and a few distant samples. Keep inconclusive tracks for discovery
    /// at the playhead, while enabling stabilization only after observing an angle-axis packet.
    fileprivate func mayHaveOrientation(using input: VRAtomReader) -> Bool {
        let prefixCount = min(8, sampleCount)
        let distant = Set([sampleCount / 4, sampleCount / 2, sampleCount - 1]).filter { $0 >= prefixCount }.sorted()
        let probes = [0...(prefixCount - 1)] + distant.map { $0...$0 }
        do {
            for range in probes {
                let offsets = try packetOffsets(range, using: input)
                let packets = offsets.enumerated().compactMap { i, offset in offset.map { (index: i, offset: $0) } }
                    .sorted { $0.offset < $1.offset }
                var samples = Array(repeating: Orientation.unavailable, count: range.count)
                if let first = packets.first, let last = packets.last, last.offset - first.offset <= 4096 - 16 {
                    try readPackets(packets, into: &samples, using: input)
                } else {
                    for packet in packets {
                        try readPackets([packet], into: &samples, using: input)
                        if samples[packet.index].rotation != nil { break }
                    }
                }
                if samples.contains(where: { $0.rotation != nil }) {
                    guard !input.cancelled() else { return false }
                    lock.withLock { foundOrientation = true }
                    return true
                }
            }
        } catch {
            return !input.cancelled()
        }
        return prefixCount + distant.count < sampleCount
    }

    private func chunk(at sample: Int) -> (number: Int, first: Int, count: Int) {
        let run = chunks[chunks.lastIndexBefore { $0.first <= sample }!]
        let relative = sample - run.first
        return (run.chunk + relative / run.perChunk, sample - relative % run.perChunk, run.perChunk)
    }

    private func packetOffsets(_ samples: ClosedRange<Int>, using input: VRAtomReader) throws -> [Int64?] {
        var positions: [Int64?] = Array(repeating: nil, count: samples.count)
        let lower = samples.lowerBound, upper = samples.upperBound
        let firstChunk = chunk(at: lower)
        // Keep the existing bound on variable-size prefix sums even for corrupt or unusually large chunks.
        let maxPrefix = 8192
        let first = fixedSize == 0 && lower - firstChunk.first >= maxPrefix ? firstChunk.first + firstChunk.count : lower
        guard first <= upper else { return positions }
        var group = chunk(at: first)
        let startChunk = group.number
        let endChunk = chunk(at: upper).number
        let word = wideOffsets ? 8 : 4
        let addresses = try input.exactBytes(offsets + Int64(startChunk * word), (endChunk - startChunk + 1) * word)
        let sizeStart = group.first
        let table = fixedSize == 0 ? try input.exactBytes(sizes + Int64(sizeStart * 4), (upper - sizeStart + 1) * 4) : nil
        let startSample = table == nil ? first : sizeStart
        var byteOffset = Int64((startSample - group.first) * fixedSize)
        for sample in startSample...upper {
            if sample == group.first + group.count {
                group = chunk(at: sample)
                byteOffset = 0
            }
            let size = try table.map { try Int($0.u32((sample - sizeStart) * 4)) } ?? fixedSize
            defer { byteOffset += Int64(size) }
            guard sample >= first, size == 16, table == nil || sample - group.first < maxPrefix else { continue }
            let entry = (group.number - startChunk) * word
            let unsigned = try wideOffsets ? addresses.u64(entry) : UInt64(addresses.u32(entry))
            guard let chunkStart = Int64(exactly: unsigned), chunkStart <= cache.fileSize - 16,
                  byteOffset <= cache.fileSize - 16 - chunkStart else { continue }
            positions[sample - lower] = chunkStart + byteOffset
        }
        return positions
    }
}

private extension VRAtomReader {
    func motion(track: VRAtom, movieScale: Double, videoStart: Double) throws -> VRCameraMotion? {
        guard let media = try child(track, "mdia"), let handler = try child(media, "hdlr"),
              try prefix(handler, count: 12).fourCC(8) == "meta",
              let table = try sampleTable(media), let description = try child(table, "stsd"),
              try descriptions(description).map(\.type) == ["camm"], let header = try child(media, "mdhd")
        else { return nil }
        let scale = try timescale(header)
        let atoms = try children(table.body)
        guard scale > 0, !atoms.contains(where: { $0.type == "ctts" }),
              let timing = atoms.first(where: { $0.type == "stts" }),
              let grouping = atoms.first(where: { $0.type == "stsc" }),
              let offsets = atoms.first(where: { $0.type == "stco" || $0.type == "co64" }),
              let sizes = atoms.first(where: { $0.type == "stsz" }) else { return nil }
        let sizesHeader = try prefix(sizes, count: 12)
        let fixedSize = try Int(sizesHeader.u32(4)), sampleCount = try Int(sizesHeader.u32(8))
        let chunkCount = try Int(prefix(offsets, count: 8).u32(4))
        let word = offsets.type == "co64" ? 8 : 4
        guard fixedSize == 0 || fixedSize == 16, sampleCount > 0, chunkCount > 0,
              fixedSize != 0 || sampleCount <= (sizes.body.count - 12) / 4,
              chunkCount <= (offsets.body.count - 8) / word else { return nil }
        let timeTable = try runTable(timing, stride: 8)
        var tick = 0.0, samples = 0, times: [VRTimeRun] = []
        for i in stride(from: 0, to: timeTable.count, by: 8) {
            let n = try Int(timeTable.u32(i)), duration = try Double(timeTable.u32(i + 4))
            guard n > 0, n <= sampleCount - samples, duration > 0 else { throw VRParse.invalid }
            times.append(.init(first: samples, tick: tick, duration: duration))
            samples += n
            tick += Double(n) * duration
        }
        guard samples == sampleCount else { return nil }
        let chunkTable = try runTable(grouping, stride: 12)
        var chunks: [VRChunkRun] = []
        samples = 0
        for i in stride(from: 0, to: chunkTable.count, by: 12) {
            let first = try Int(chunkTable.u32(i)) - 1
            let next = i + 12 < chunkTable.count ? try Int(chunkTable.u32(i + 12)) - 1 : chunkCount
            let n = try Int(chunkTable.u32(i + 4))
            guard first >= 0, i != 0 || first == 0, next <= chunkCount, next > first, n > 0,
                  n <= (sampleCount - samples) / (next - first), try chunkTable.u32(i + 8) == 1 else { return nil }
            chunks.append(.init(first: samples, chunk: first, perChunk: n))
            samples += (next - first) * n
        }
        guard samples == sampleCount else { return nil }
        let edits = try editsForTrack(track, movieScale: movieScale, mediaScale: scale)
        let motion = VRCameraMotion(cache: cache, times: times, chunks: chunks, offsets: offsets.body.lowerBound + 8,
                              wide: word == 8, sizes: sizes.body.lowerBound + 12, fixedSize: fixedSize,
                              sampleCount: sampleCount, scale: scale, endTick: tick, videoStart: videoStart, edits: edits)
        return motion.mayHaveOrientation(using: self) ? motion : nil
    }

    func runTable(_ atom: VRAtom, stride: Int) throws -> Data {
        let header = try prefix(atom, count: 8)
        let n = try Int(header.u32(4))
        guard try header.u32(0) == 0, (1...65_536).contains(n), n <= (atom.body.count - 8) / stride
        else { throw VRParse.invalid }
        return try bytes(atom.body.lowerBound + 8, n * stride)
    }
    func editsForTrack(_ track: VRAtom, movieScale: Double, mediaScale: Double) throws -> [VREdit] {
        guard let edts = try child(track, "edts"), let elst = try child(edts, "elst") else { return [] }
        let header = try prefix(elst, count: 8)
        let version = try header.u8(0), count = try Int(header.u32(4))
        let stride = version == 1 ? 20 : 12
        guard version <= 1, count <= 256, count <= (elst.body.count - 8) / stride else { throw VRParse.invalid }
        let table = try bytes(elst.body.lowerBound + 8, count * stride)
        var result: [VREdit] = [], movie = 0.0
        for i in 0..<count {
            let position = i * stride
            let duration = try version == 1 ? Double(table.u64(position)) : Double(table.u32(position))
            let media = try version == 1 ? Int64(bitPattern: table.u64(position + 8))
                : Int64(Int32(bitPattern: table.u32(position + 4)))
            guard media >= -1, try table.u32(position + stride - 4) == 0x0001_0000 else { throw VRParse.invalid }
            let end = movie + duration / movieScale
            result.append(.init(start: movie, end: end, mediaStart: media == -1 ? nil : Double(media) / mediaScale))
            movie = end
        }
        return result
    }
}
