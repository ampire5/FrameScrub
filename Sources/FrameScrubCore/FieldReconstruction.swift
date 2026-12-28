import CoreImage
import CoreImage.CIFilterBuiltins

/// First coded field, independent of the container's presentation swap.
public enum FieldOrder: Sendable { case topFirst, bottomFirst }

/// A lazy, source-resolution operation. The normal display CIContext runs it on its GPU.
/// Immutable after compilation. No decoder work, pixel buffer locks or GPU readbacks.
public final class FieldReconstruction: @unchecked Sendable {
    private let kernel: CIKernel
    private let comparison: CIKernel

    public init?() {
        // M4 Max, 3840x2160 Main 10, six 8-frame windows: the 8x8 stride and
        // 4:1 threshold matched the reference weave on all 14 strongly combed
        // frames (central crop counts within 2%). Warm CI render to RGBAh:
        // 4.9–6.2 ms/frame over six runs of 20, including the reduction.
        // One sample per 8x8 block. Compare the *same* retained lines against both
        // candidates. A large change in both directions is a comb, a slope is not.
        guard let comparison = CIKernel(source: """
        kernel vec4 compareFields(sampler src, sampler prior, float height, float replaceRow) {
            vec2 pos = floor(destCoord()) * 8.0 + vec2(3.5, 3.5);
            pos.y = height - pos.y - 1.0 + replaceRow;
            vec2 v = vec2(0.0, 1.0);
            vec3 l = vec3(0.2126, 0.7152, 0.0722);
            float a = sqrt(max(0.0, dot(sample(src, samplerTransform(src,pos-v)).rgb,l)));
            float b = sqrt(max(0.0, dot(sample(src, samplerTransform(src,pos+v)).rgb,l)));
            float c = sqrt(max(0.0, dot(sample(src, samplerTransform(src,pos)).rgb,l)));
            float d = sqrt(max(0.0, dot(sample(prior, samplerTransform(prior,pos)).rgb,l)));
            // A single bright rule or subtitle edge cannot justify replacing a field.
            // Require the next line of the same parity to repeat the extremum.
            float e = sqrt(max(0.0, dot(sample(src, samplerTransform(src,pos+2.0*v)).rgb,l)));
            float f = sqrt(max(0.0, dot(sample(prior, samplerTransform(prior,pos+2.0*v)).rgb,l)));
            vec2 y = vec2(c,d);
            vec2 repeatY = vec2(e,f);
            vec2 score = max(min(min(y-a,y-b),repeatY-b),min(min(a-y,b-y),b-repeatY));
            return vec4(smoothstep(vec2(0.025), vec2(0.085), score), 0.0, 1.0);
        }
        """), let kernel = CIKernel(source: """
        kernel vec4 restoreField(sampler src, sampler prior, sampler scores, float height, float replaceRow, float temporal) {
            vec2 p = destCoord();
            vec4 c = sample(src, samplerTransform(src, p));
            // CI coordinates start at the bottom. Keep the first field exactly.
            if (mod(floor(height - p.y), 2.0) != replaceRow) return c;
            vec2 cost = sample(scores, samplerTransform(scores, vec2(0.5))).rg;
            // Telecine: a decisive win keeps even weak edges and the first/last
            // scanlines intact. Do not assume a fixed cadence across cuts.
            if (cost.x > 0.001 && cost.x > 4.0*cost.y)
                return sample(prior, samplerTransform(prior,p));
            if (cost.y > 0.001 && cost.y > 4.0*cost.x) return c;
            if (p.y < 2.0 || p.y > height - 2.0) return c;
            vec2 v = vec2(0.0, 1.0);
            vec4 a = sample(src, samplerTransform(src, p - v));
            vec4 b = sample(src, samplerTransform(src, p + v));
            vec3 luma = vec3(0.2126, 0.7152, 0.0722);
            float y = sqrt(max(0.0, dot(c.rgb, luma)));
            float u = sqrt(max(0.0, dot(a.rgb, luma)));
            float d = sqrt(max(0.0, dot(b.rgb, luma)));
            // A line must be an extremum against BOTH neighbours. Reject ordinary slopes.
            float comb = max(min(y-u, y-d), min(u-y, d-y));
            if (comb < 0.012) return c;
            float lo = sqrt(max(0.0, dot(sample(src, samplerTransform(src, p - 2.0*v)).rgb, luma)));
            float hi = sqrt(max(0.0, dot(sample(src, samplerTransform(src, p + 2.0*v)).rgb, luma)));
            // Require alternating lines, not an isolated horizontal detail.
            float repeatError = min(abs(y-lo), abs(y-hi));
            if (repeatError >= 0.75*comb || abs(u-d) > comb*1.5) return c;
            vec4 spatial = (a+b)*0.5;
            if (temporal > 0.5) {
                vec4 old = sample(prior, samplerTransform(prior, p));
                float last = sqrt(max(0.0, dot(old.rgb, luma)));
                if (abs(last-y) < 0.012) return c;
                // Use an existing field sample only where it agrees with the retained field.
                float error = abs(last - 0.5*(u+d));
                if (error < 0.45*comb && distance(old.rgb, spatial.rgb) < distance(c.rgb, spatial.rgb)*0.65)
                    return old;
            }
            // Random seek or no field match. Only interpolate a strong, regular comb.
            float strength = smoothstep(0.012, 0.035, comb - 0.5*max(repeatError, abs(u-d)));
            return mix(c, spatial, strength);
        }
        """) else { return nil }
        self.comparison = comparison
        self.kernel = kernel
    }

    func apply(_ image: CIImage, previous: CIImage?, order: FieldOrder) -> CIImage {
        let prior = previous.flatMap { $0.extent == image.extent ? $0 : nil }
        let extent = image.extent
        let row = order == .topFirst ? 1.0 : 0.0
        let grid = CGRect(x: 0, y: 0, width: floor(extent.width / 8), height: floor(extent.height / 8))
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        var scores = CIImage(color: .black).cropped(to: unit)
        if let prior, grid.width * grid.height >= 16,
           let samples = comparison.apply(extent: grid, roiCallback: { _, _ in extent },
                                          arguments: [image, prior, extent.height, row]) {
            // The decision stays on the GPU. Never read the result back on the display thread.
            let average = CIFilter.areaAverage()
            average.inputImage = samples
            average.extent = grid
            scores = average.outputImage ?? scores
        }
        return kernel.apply(extent: extent, roiCallback: { index, rect in
            if index == 2 { return unit }
            return index == 0 ? rect.insetBy(dx: 0, dy: -2) : rect
        }, arguments: [image, prior ?? image, scores, extent.height, row,
                       prior == nil ? 0.0 : 1.0]) ?? image
    }

    public static func canPair(_ frame: DecodedFrame, with previous: DecodedFrame) -> Bool {
        previous.number == frame.number - 1 && previous.pts < frame.pts &&
            previous.dynamicRange == frame.dynamicRange &&
            CVPixelBufferGetWidth(previous.pixelBuffer) == CVPixelBufferGetWidth(frame.pixelBuffer) &&
            CVPixelBufferGetHeight(previous.pixelBuffer) == CVPixelBufferGetHeight(frame.pixelBuffer)
    }

    public func displayImage(for frame: DecodedFrame, previous: DecodedFrame?, order: FieldOrder,
                             rotationClockwise: Int, plan: ToneMapPlan) -> CIImage {
        let image = FrameImageRenderer.displayImage(for: frame, rotationClockwise: 0, plan: plan)
        let prior = previous.flatMap { candidate -> CIImage? in
            guard Self.canPair(frame, with: candidate) else { return nil }
            return FrameImageRenderer.displayImage(for: candidate, rotationClockwise: 0, plan: plan)
        }
        return apply(image, previous: prior, order: order)
            .oriented(FrameImageRenderer.orientation(forClockwiseRotation: rotationClockwise))
    }
}
