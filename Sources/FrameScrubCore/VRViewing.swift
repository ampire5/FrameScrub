import CoreGraphics
import Foundation
import simd

public enum VRProjection: String, Codable, CaseIterable, Sendable { case equirectangular180, equirectangular360, mesh }
public enum VRStereoLayout: String, Codable, CaseIterable, Sendable { case mono, sideBySide, topBottom }
public enum VREye: String, Codable, CaseIterable, Sendable { case left, right }

public struct VRFormat: Codable, Hashable, Sendable {
    public var projection: VRProjection
    public var stereoLayout: VRStereoLayout
    public var reversedEyes: Bool

    public init(projection: VRProjection, stereoLayout: VRStereoLayout = .mono, reversedEyes: Bool = false) {
        self.projection = projection
        self.stereoLayout = stereoLayout
        self.reversedEyes = reversedEyes
    }

    /// A fallback for filenames that explicitly identify both coverage and packing.
    public static func filenameHint(_ filename: String) -> Self? {
        let tokens = URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent.lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .filter { $0 != "3d" && !($0.last == "k" && $0.count > 1 && $0.dropLast().allSatisfy(\.isNumber)) }
        guard !tokens.contains(where: { $0 == "fisheye" || $0 == "cubemap" || $0 == "eac" }) else { return nil }
        let coverage: [Substring: VRProjection] = ["180": .equirectangular180, "vr180": .equirectangular180,
                                                 "360": .equirectangular360, "vr360": .equirectangular360]
        let packing: [Substring: (VRStereoLayout, Bool)] = ["sbs": (.sideBySide, false), "lr": (.sideBySide, false),
            "hsbs": (.sideBySide, false), "fsbs": (.sideBySide, false), "rl": (.sideBySide, true),
            "tb": (.topBottom, false), "ou": (.topBottom, false), "tab": (.topBottom, false),
            "htab": (.topBottom, false), "ftab": (.topBottom, false),
            "bt": (.topBottom, true), "mono": (.mono, false)]
        let projections = Set(tokens.compactMap { coverage[$0] })
        guard projections.count == 1, let projection = projections.first else { return nil }
        let formats = Set(tokens.compactMap { packing[$0] }.map { Self(projection: projection, stereoLayout: $0.0, reversedEyes: $0.1) })
        guard formats.count == 1, let format = formats.first else { return nil }
        for (i, token) in tokens.enumerated() {
            guard coverage[token] != nil else { continue }
            if token.hasPrefix("vr") || [i - 1, i + 1].contains(where: {
                tokens.indices.contains($0) && (packing[tokens[$0]] != nil || tokens[$0] == "vr")
            }) { return format }
        }
        return nil
    }
}

public struct VROrientation: Codable, Equatable, Sendable {
    public let yaw: Double
    public let pitch: Double
    public let roll: Double
    public init(yaw: Double = 0, pitch: Double = 0, roll: Double = 0) {
        self.yaw = yaw
        self.pitch = pitch
        self.roll = roll
    }
}

/// Immutable geometry. A session prepares it once and snapshots share its identity.
public final class VRMesh: Equatable, Sendable {
    public let positions: [SIMD3<Float>]
    /// Packed full-picture coordinates, with (0,0) at the bottom left.
    public let textureCoordinates: [SIMD2<Float>]
    public let indices: [UInt32]
    public init(positions: [SIMD3<Float>], textureCoordinates: [SIMD2<Float>], indices: [UInt32]) {
        self.positions = positions
        self.textureCoordinates = textureCoordinates
        self.indices = indices
    }
    public static func == (lhs: VRMesh, rhs: VRMesh) -> Bool { lhs === rhs }
}

public struct VRSource: Equatable, Sendable {
    public let format: VRFormat
    public let orientation: VROrientation
    /// The recorded region of the complete equirectangular panorama in normalized, top-left coordinates.
    public let bounds: CGRect
    /// Physical eye order. A single mesh is monoscopic.
    public let meshes: [VRMesh]

    /// ISO/IEC spherical bounds are unsigned 0.32 fixed-point fractions cropped from each edge.
    static func tiledCoverage(left: UInt32, right: UInt32, top: UInt32, bottom: UInt32) -> (VRProjection, CGRect)? {
        guard UInt64(left) + UInt64(right) < UInt32.max, UInt64(top) + UInt64(bottom) < UInt32.max else { return nil }
        let unit = 4_294_967_296.0
        let x = Double(left) / unit, y = Double(top) / unit
        let width = 1 - x - Double(right) / unit, height = 1 - y - Double(bottom) / unit
        // Editors can round crop bounds to whole pixels before writing the fixed-point fractions.
        return (equirectangularProjection(width: width), CGRect(x: x, y: y, width: width, height: height))
    }

    static func equirectangularProjection(width: Double) -> VRProjection {
        abs(width * 360 - 180) <= 0.1 ? .equirectangular180 : .equirectangular360
    }

    public init(format: VRFormat, orientation: VROrientation = .init(), bounds: CGRect? = nil, meshes: [VRMesh] = []) {
        self.format = format
        self.orientation = orientation
        self.bounds = bounds ?? (format.projection == .equirectangular360 ? CGRect(x: 0, y: 0, width: 1, height: 1)
                                 : CGRect(x: 0.25, y: 0, width: 0.5, height: 1))
        self.meshes = meshes
    }
}

public struct VRViewpoint: Codable, Equatable, Sendable {
    public var yaw: Double
    public var pitch: Double
    public var verticalFOV: Double
    public var roll: Double
    /// Offset along world up as a fraction of the assumed recording height above ground.
    public var viewerHeight: Double
    public static let heightLimit = 0.5
    public static let heightStep = 0.05
    public init(yaw: Double = 0, pitch: Double = 0, verticalFOV: Double = 60, roll: Double = 0, viewerHeight: Double = 0) {
        self.yaw = yaw
        self.pitch = pitch
        self.verticalFOV = verticalFOV
        self.roll = roll
        self.viewerHeight = viewerHeight
    }

    private enum CodingKeys: String, CodingKey {
        case yaw, pitch, verticalFOV, roll
        case viewerHeight = "groundHeightOffset"
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        yaw = try values.decode(Double.self, forKey: .yaw)
        pitch = try values.decode(Double.self, forKey: .pitch)
        verticalFOV = try values.decode(Double.self, forKey: .verticalFOV)
        roll = try values.decodeIfPresent(Double.self, forKey: .roll) ?? 0
        // Previous crop and sphere offsets used different units from the ground-plane model.
        viewerHeight = Self.boundedHeight(try values.decodeIfPresent(Double.self, forKey: .viewerHeight) ?? 0)
    }

    private static func boundedHeight(_ height: Double) -> Double {
        height.isFinite ? min(heightLimit, max(-heightLimit, height)) : 0
    }

    private static func wrappedAngle(_ degrees: Double) -> Double {
        guard degrees.isFinite else { return 0 }
        return (degrees.truncatingRemainder(dividingBy: 360) + 540).truncatingRemainder(dividingBy: 360) - 180
    }

    public func constrained(to projection: VRProjection) -> Self {
        let x = yaw.isFinite ? yaw : 0
        let horizontal = projection == .equirectangular360 ? Self.wrappedAngle(x) : min(90, max(-90, x))
        return .init(yaw: horizontal, pitch: pitch.isFinite ? min(90, max(-90, pitch)) : 0,
                     verticalFOV: verticalFOV.isFinite ? min(140, max(20, verticalFOV)) : 60,
                     roll: Self.wrappedAngle(roll), viewerHeight: Self.boundedHeight(viewerHeight))
    }

    /// Clamp the central viewing ray in the nominal authored coordinate system. Stabilization
    /// is intentionally absent here so moving the camera never changes a saved looking direction.
    public func constrained(to source: VRSource) -> Self {
        let bounds = source.bounds
        let pose = source.orientation
        let ordinaryBounds = CGRect(x: 0, y: 0, width: 1, height: 1)
        if bounds == ordinaryBounds { return constrained(to: .equirectangular360) }
        if pose == VROrientation(), bounds == CGRect(x: 0.25, y: 0, width: 0.5, height: 1) {
            return constrained(to: .equirectangular180)
        }
        let point = constrained(to: .equirectangular360)
        let rad = Double.pi / 180
        func ray(_ yaw: Double, _ pitch: Double) -> SIMD3<Double> {
            let horizontal = cos(pitch * rad)
            return .init(sin(yaw * rad) * horizontal, sin(pitch * rad), -cos(yaw * rad) * horizontal)
        }
        func angles(_ ray: SIMD3<Double>) -> (Double, Double) {
            return (atan2(ray.x, -ray.z) / rad, asin(min(1, max(-1, ray.y))) / rad)
        }
        let rotation = simd_quatd(angle: pose.yaw * rad, axis: SIMD3(0, 1, 0))
            * simd_quatd(angle: pose.pitch * rad, axis: SIMD3(1, 0, 0))
            * simd_quatd(angle: pose.roll * rad, axis: SIMD3(0, 0, 1))
        let (longitude, latitude) = angles(rotation.inverse.act(ray(point.yaw, point.pitch)))
        let low = (bounds.minX - 0.5) * 360, high = (bounds.maxX - 0.5) * 360
        var x = longitude
        if longitude < low || longitude > high {
            // For an off-center tile the nearest endpoint can lie across the panorama seam.
            func distance(_ edge: Double) -> Double {
                let delta = abs(longitude - edge)
                return min(delta, 360 - delta)
            }
            x = distance(low) <= distance(high) ? low : high
        }
        let y = min(90 - bounds.minY * 180, max(90 - bounds.maxY * 180, latitude))
        guard abs(x - longitude) > 1e-9 || abs(y - latitude) > 1e-9 else { return point }
        let (worldYaw, worldPitch) = angles(rotation.act(ray(x, y)))
        return .init(yaw: worldYaw, pitch: worldPitch, verticalFOV: point.verticalFOV,
                     roll: point.roll, viewerHeight: point.viewerHeight)
    }
}

public struct VRViewSnapshot: Equatable, Sendable {
    public var source: VRSource
    public var viewpoint: VRViewpoint
    public var eye: VREye
    public var pixelSize: CGSize
    /// Camera-to-world unit quaternion in OpenGL axes, in xyzw order.
    public var cameraOrientation: SIMD4<Float>?
    public init(source: VRSource, viewpoint: VRViewpoint = .init(), eye: VREye = .left,
                pixelSize: CGSize, cameraOrientation: SIMD4<Float>? = nil) {
        self.source = source
        self.viewpoint = viewpoint.constrained(to: source)
        self.eye = eye
        self.pixelSize = pixelSize
        self.cameraOrientation = cameraOrientation
    }
}
