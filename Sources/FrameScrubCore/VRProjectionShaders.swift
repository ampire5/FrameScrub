import CoreImage
import Metal

enum VRProjectionShaders {
    /// Share the geometry and edge filtering between stitchable Metal and the CI kernel
    /// language supported by Intel GPUs without dynamic Metal libraries.
    private static func panorama(metal: Bool) -> String {
        func fetch(_ point: String) -> String {
            metal ? "picture.sample(picture.transform(\(point)))" : "sample(picture, samplerTransform(picture, \(point)))"
        }
        let azimuth = metal ? "atan2" : "atan"
        return """
        vec2 screen = (point / frame.xy * 2.0 - 1.0) * frame.zw;
        vec3 ray = rightAxis * screen.x + upAxis * screen.y - zAxis;
        // Reproject intersections with a level ground plane. Rays at or above the
        // horizon remain at infinity. ground.w is the inverse height ratio minus one.
        if (ground.w != 0.0) {
            float elevation = min(dot(ground.xyz, ray), 0.0);
            ray += (ground.w * elevation) * ground.xyz;
        }
        ray = normalize(ray);
        float longitude = \(azimuth)(ray.x, -ray.z) * 0.159154943091895 + 0.5;
        float latitude = 0.5 - asin(clamp(ray.y, -1.0, 1.0)) * 0.318309886183791;
        vec2 uv = (vec2(longitude, latitude) - bounds.xy) / bounds.zw;
        if (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0) {
            return vec4(0.0, 0.0, 0.0, 1.0);
        }
        vec2 raw = vec2(uv.x, 1.0 - uv.y) * eye.zw;
        vec2 pixel = clamp(raw, vec2(0.5), eye.zw - 0.5);
        vec4 color = \(fetch("eye.xy + pixel"));
        // Bilinear taps across the 360 seam come from opposite ends of the same eye.
        if (bounds.z == 1.0) {
            float edge = min(raw.x, eye.z - raw.x);
            if (edge < 0.5) {
                float other = raw.x < 0.5 ? eye.z - 0.5 : 0.5;
                color = mix(color, \(fetch("eye.xy + vec2(other, pixel.y)")), 0.5 - edge);
            }
        }
        return color;
        """
    }

    static func panoramaKernel() -> CIKernel? {
        let metal = """
        #include <CoreImage/CoreImage.h>
        using namespace metal;
        using vec2 = float2;
        using vec3 = float3;
        using vec4 = float4;
        extern "C" [[stitchable]] float4 vrPanorama(coreimage::sampler picture,
            float4 eye, float4 bounds, float4 frame, float3 rightAxis, float3 upAxis, float3 zAxis, float4 ground,
            coreimage::destination destination) {
            float2 point = destination.coord();
            \(panorama(metal: true))
        }
        """
        // The display can bind a different GPU from a default export context on a dual-GPU Mac.
        let devices = MTLCopyAllDevices()
        if !devices.isEmpty, devices.allSatisfy(\.supportsDynamicLibraries),
           let compiled = try? CIKernel.kernels(withMetalString: metal).first { return compiled }

        return CIKernel(source: """
            kernel vec4 vrPanorama(sampler picture, vec4 eye, vec4 bounds, vec4 frame,
                                   vec3 rightAxis, vec3 upAxis, vec3 zAxis, vec4 ground) {
                vec2 point = destCoord();
                \(panorama(metal: false))
            }
            """)
    }

    static let mesh = """
        #include <metal_stdlib>
        using namespace metal;

        struct MeshVertex {
            float4 position [[position]];
            float2 uv;
            float clipDistance [[clip_distance]];
        };

        vertex MeshVertex vrMeshVertex(device const float3 *positions [[buffer(0)]],
            device const float2 *uvs [[buffer(1)]], constant float3x3 &sourceToView [[buffer(2)]],
            constant float2 &frustum [[buffer(3)]], constant float4 &tile [[buffer(4)]],
            constant float4 &ground [[buffer(5)]],
            uint index [[vertex_id]], uint hemisphere [[instance_id]]) {
            float3 ray = sourceToView * positions[index];
            float clipDistance = 1.0;
            // Draw separate hemispheres so triangles crossing the horizon keep
            // the exact UV transform on each side of the ground-plane boundary.
            if (ground.w != 0.0) {
                float elevation = dot(ground.xyz, ray);
                if (hemisphere == 0) {
                    clipDistance = elevation;
                } else {
                    clipDistance = -elevation;
                    ray += (ground.w * elevation) * ground.xyz;
                }
            }
            float depth = -ray.z;
            float2 clip = ray.xy / frustum;
            return {float4(clip * tile.xy + depth * tile.zw, depth * 0.5, depth), uvs[index], clipDistance};
        }

        fragment half4 vrMeshFragment(MeshVertex interpolated [[stage_in]], texture2d<half> source [[texture(0)]],
                                      constant float4 &mapping [[buffer(0)]]) {
            constexpr sampler linearPixel(coord::pixel, address::clamp_to_edge, filter::linear);
            return source.sample(linearPixel, interpolated.uv * mapping.xy + mapping.zw);
        }
        """
}
