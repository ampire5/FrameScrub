// swiftc -O Sources/FrameScrubCore/SceneCuts.swift scripts/bench/atlas-signature.swift -o .build/atlas-signature
// Input is up to 60 tightly packed 160x90 RGBA posters, streamed from ffmpeg.
// Standalone experiment. Both paths begin with an in-memory CGImage and end with readable RGB bytes.
import CoreImage
import Metal
import Foundation

@main struct AtlasProbe {
    static func main() throws {
        let w = 160, h = 90, size = w*h*4
        var posters = [CGImage]()
        for _ in 0..<60 {
            let frame = FileHandle.standardInput.readData(ofLength: size)
            guard frame.count == size else { break }
            let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w*4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: CGDataProvider(data: frame as CFData)!, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
            posters.append(image)
        }
        guard posters.count > 1, let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            print("Requires Metal and at least two posters")
            exit(1)
        }
        let shader = """
        #include <metal_stdlib>
        using namespace metal;
        kernel void reduce(texture2d<float, access::sample> src [[texture(0)]],
                           device uchar *out [[buffer(0)]], uint2 xy [[thread_position_in_grid]]) {
            constexpr sampler linear(coord::normalized, address::clamp_to_edge, filter::linear);
            float3 rgb = 0;
            for (int y=0;y<3;y++) for (int x=0;x<3;x++) {
                float2 pos = (float2(xy)+(float2(x,y)+0.5)/3.0)/float2(64,36);
                rgb += src.sample(linear,pos).rgb;
            }
            rgb /= 9.0;
            rgb = select(12.92*rgb, 1.055*pow(rgb,float3(1.0/2.4))-0.055, rgb>0.0031308);
            for (int k=0;k<3;k++) out[(xy.y*64+xy.x)*3+k] = uchar(round(saturate(rgb[k])*255));
        }
        """
        let function = try device.makeLibrary(source: shader, options: nil).makeFunction(name: "reduce")!
        let pipeline = try device.makeComputePipelineState(function: function)
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm_srgb, width: w, height: h, mipmapped: false)
        desc.storageMode = .shared
        let texture = device.makeTexture(descriptor: desc)!
        let buffer = device.makeBuffer(length: 64*36*3, options: .storageModeShared)!
        func metal(_ poster: CGImage) -> SceneSignature {
            let bytes = poster.dataProvider!.data!
            texture.replace(region: MTLRegionMake2D(0,0,w,h), mipmapLevel: 0,
                            withBytes: CFDataGetBytePtr(bytes)!, bytesPerRow: w*4)
            let command = queue.makeCommandBuffer()!
            let encoder = command.makeComputeCommandEncoder()!
            encoder.setComputePipelineState(pipeline)
            encoder.setTexture(texture, index: 0)
            encoder.setBuffer(buffer, offset: 0, index: 0)
            encoder.dispatchThreads(MTLSize(width: 64,height: 36,depth: 1), threadsPerThreadgroup: MTLSize(width: 8,height: 4,depth: 1))
            encoder.endEncoding()
            command.commit()
            command.waitUntilCompleted()
            precondition(command.status == .completed)
            return SceneSignature(rgb: Array(UnsafeBufferPointer(start: buffer.contents().assumingMemoryBound(to: UInt8.self), count: buffer.length)))
        }
        func measure(_ name: String, _ operation: (CGImage) -> SceneSignature) -> [SceneSignature] {
            _ = operation(posters[0])
            var times = [Double]()
            var result = [SceneSignature]()
            for _ in 0..<3 {
                result = posters.map { poster in
                    let start = ProcessInfo.processInfo.systemUptime
                    let sample = autoreleasepool { operation(poster) }
                    times.append((ProcessInfo.processInfo.systemUptime - start)*1000)
                    return sample
                }
            }
            times.sort()
            print(name, "posters", result.count, "p50_ms", times[times.count/2], "p95_ms", times[times.count*95/100])
            return result
        }
        let ref = measure("Core Image") { SceneSignature.of(CIImage(cgImage: $0)) }
        let test = measure("Metal", metal)
        let differences = zip(ref, test).map { $0.difference($1) }
        var changes = 0
        for i in ref.indices {
            for j in 0..<i {
                let cutoff = SceneCutDetector.defaultThreshold
                if (ref[i].difference(ref[j]) < cutoff) != (test[i].difference(test[j]) < cutoff) { changes += 1 }
            }
        }
        print("byte_mae", differences.reduce(0,+)/Double(ref.count), "changed_pairs", changes, "of", ref.count*(ref.count-1)/2)
    }
}
