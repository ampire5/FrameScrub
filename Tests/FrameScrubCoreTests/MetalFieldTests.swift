import CoreImage
import Metal
import Testing
@testable import FrameScrubCore

@Suite struct MetalFieldTests {
    private func sample(_ n: Int, ten: Bool) throws -> DecodedFrame {
        var buffer: CVPixelBuffer?
        let format = ten ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary, kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary
        CVPixelBufferCreate(nil, 256, 128, format, attributes, &buffer)
        let pb = try #require(buffer)
        CVPixelBufferLockBaseAddress(pb, [])
        for plane in 0...1 {
            let base = CVPixelBufferGetBaseAddressOfPlane(pb, plane)!
            let stride = CVPixelBufferGetBytesPerRowOfPlane(pb, plane)
            for y in 0..<CVPixelBufferGetHeightOfPlane(pb, plane) {
                let v = plane == 0 ? 40 + n * 10 + (y % 2) * 70 : 128
                if ten {
                    let row = base.advanced(by: y * stride).assumingMemoryBound(to: UInt16.self)
                    for x in 0..<256 { row[x] = UInt16(v << 8 | 64) }
                } else { memset(base.advanced(by: y * stride), Int32(v), 256) }
            }
        }
        CVPixelBufferUnlockBaseAddress(pb, [])
        return DecodedFrame(number: n, pts: Int64(n * 1001), pixelBuffer: pb, dynamicRange: .sdr)
    }

    @Test(arguments: [false, true]) func continuousAndSeek(ten: Bool) async throws {
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        let frames = try (0..<6).map { try sample($0, ten: ten) }
        let processor = MetalFieldProcessor()
        for method in [DeinterlaceMethod.bwdif, .bwdecomb, .yadif] {
            for i in [1, 2, 3, 1] {
                let f = try await processor.process(frames[i], previous: frames[i-1], next: frames[i+1],
                                                    method: method, order: .topFirst)
                #expect(f.pts == frames[i].pts && f.number == i)
                let pb = f.pixelBuffer
                #expect(CVPixelBufferGetPixelFormatType(pb) == CVPixelBufferGetPixelFormatType(frames[i].pixelBuffer))
                CVPixelBufferLockBaseAddress(pb, .readOnly)
                let base = CVPixelBufferGetBaseAddressOfPlane(pb, 0)!
                let y = ten ? Int(base.load(as: UInt16.self)) >> 6 : Int(base.load(as: UInt8.self))
                CVPixelBufferUnlockBaseAddress(pb, .readOnly)
                #expect(y == (ten ? (40 + i*10)*4 + 1 : 40 + i*10))
            }
        }
    }

    // Opt-in, no frames or paths written. Each row is a synchronous render into the same
    // full-resolution target, with crop diagnostics taken separately after timing.
    @Test func comparison() async throws {
        guard let path = ProcessInfo.processInfo.environment["FRAMESCRUB_FIELD_SAMPLE"] else { return }
        let source = try MediaSource(url: URL(fileURLWithPath: path))
        let decoder = try VideoDecoder(source: source, index: source.approximateIndex())
        let order = try #require(source.interlacedFields)
        let kernel = try #require(FieldReconstruction())
        let ctx = CIContext(options: [.cacheIntermediates: false])
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, source.width, source.height, kCVPixelFormatType_64RGBAHalf,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
        let target = try #require(buffer)
        let width = min(960, source.width), height = min(720, source.height)
        let bounds = CGRect(x: (source.width-width)/2, y: (source.height-height)/2, width: width, height: height)
        func stats(_ image: CIImage) -> (Int, Int) {
            var bytes = [UInt8](repeating: 0, count: width*height*4)
            ctx.render(image, toBitmap: &bytes, rowBytes: width*4, bounds: bounds, format: .RGBA8,
                       colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            var count = 0, detail = 0
            for i in stride(from: width*4+1, to: bytes.count-width*4, by: 8) {
                let a = Int(bytes[i])-Int(bytes[i-width*4]), b = Int(bytes[i])-Int(bytes[i+width*4])
                if a*b > 0 && min(abs(a),abs(b)) > 10 { count += 1 }
                detail += abs(a+b)
            }
            return (count, detail)
        }
        let methods = DeinterlaceMethod.allCases + [.bwdif, .bwdecomb]
        let processors = methods.indices.map { MetalFieldProcessor(strictStill: $0 >= DeinterlaceMethod.allCases.count) }
        for (round, second) in [60,300,650,910,1200,1540].enumerated() where Double(second) < source.durationSeconds {
            try decoder.seek(toFrame: Int(Double(second)*source.frameRate) - 1)
            var prior = try #require(try decoder.nextFrame())
            var frame = try #require(try decoder.nextFrame())
            for offset in 0..<12 {
                let next = try #require(try decoder.nextFrame())
                let plain = FrameImageRenderer.displayImage(for: frame, rotationClockwise: 0, plan: .none)
                ctx.render(plain, to: target)
                let raw = stats(plain)
                for k in methods.indices {
                    let index = (k+round+offset)%methods.count
                    let method = methods[index]
                    let start = CFAbsoluteTimeGetCurrent()
                    let image: CIImage
                    if method == .match {
                        image = kernel.displayImage(for: frame, previous: prior, order: order, rotationClockwise: 0, plan: .none)
                    } else {
                        let result = try await processors[index].process(frame, previous: prior, next: next, method: method, order: order)
                        image = FrameImageRenderer.displayImage(for: result, rotationClockwise: 0, plan: .none)
                    }
                    ctx.render(image, to: target)
                    let ms = (CFAbsoluteTimeGetCurrent()-start)*1000
                    let result = stats(image)
                    print("FIELDRESULT", method.rawValue + (index >= DeinterlaceMethod.allCases.count ? "-strict" : ""), frame.number, offset, ms, raw.0, result.0, raw.1, result.1)
                }
                prior = frame
                frame = next
            }
        }
    }
}
