import CFFmpeg
import CoreVideo

public enum DeinterlaceMethod: String, CaseIterable, Sendable {
    case match, bwdif, bwdecomb, yadif

    public var title: String {
        switch self {
        case .match: "Field Match"
        case .bwdif: "BWDIF Metal"
        case .bwdecomb: "BWDecomb Metal"
        case .yadif: "YADIF Metal"
        }
    }
}

/// Serial owner of FFmpeg's temporal window. A discontinuity must never mix scenes or
/// reuse BWDecomb's accumulated votes. Continuous forward playback needs just one push.
public actor MetalFieldProcessor {
    private final class Graph {
        let handle: UnsafeMutablePointer<CFFFields>
        let method: DeinterlaceMethod
        let order: FieldOrder
        var previous: CVPixelBuffer?
        var current: CVPixelBuffer?
        var nextNumber: Int?

        init(_ pb: CVPixelBuffer, method: DeinterlaceMethod, order: FieldOrder, strictStill: Bool) throws {
            self.method = method
            self.order = order
            let ten: Bool, full: Bool
            switch CVPixelBufferGetPixelFormatType(pb) {
            case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange: (ten, full) = (false, false)
            case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange: (ten, full) = (false, true)
            case kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange: (ten, full) = (true, false)
            case kCVPixelFormatType_420YpCbCr10BiPlanarFullRange: (ten, full) = (true, true)
            default: throw FFmpegError(-1, "Metal needs NV12 or P010")
            }
            guard method != .match,
                  let graph = cff_fields_create(Int32(CVPixelBufferGetWidth(pb)), Int32(CVPixelBufferGetHeight(pb)),
                                                ten ? 1 : 0, full ? 1 : 0, order == .topFirst ? 1 : 0,
                                                method == .yadif ? 2 : method == .bwdecomb ? 1 : 0, strictStill ? 1 : 0)
            else { throw FFmpegError(-1, "Create " + method.title) }
            handle = graph
        }
        deinit { cff_fields_free(handle) }

        func push(_ buffer: CVPixelBuffer, number: Int) throws -> CVPixelBuffer? {
            var output: UnsafeMutableRawPointer?
            let result = cff_fields_push(handle, Unmanaged.passUnretained(buffer).toOpaque(), Int64(number), &output)
            if result == cff_error_eagain() { return nil }
            try check(result, method.title)
            return output.map { Unmanaged<CVPixelBuffer>.fromOpaque($0).takeRetainedValue() }
        }
    }
    private var graph: Graph?
    private let strictStill: Bool
    public init(strictStill: Bool = false) { self.strictStill = strictStill }
    public func reset() { graph = nil }

    public func process(_ frame: DecodedFrame, previous: DecodedFrame, next: DecodedFrame,
                        method: DeinterlaceMethod, order: FieldOrder) throws -> DecodedFrame {
        let pb = frame.pixelBuffer, n = frame.number
        guard FieldReconstruction.canPair(frame, with: previous), FieldReconstruction.canPair(next, with: frame),
              CVPixelBufferGetPixelFormatType(previous.pixelBuffer) == CVPixelBufferGetPixelFormatType(pb),
              CVPixelBufferGetPixelFormatType(next.pixelBuffer) == CVPixelBufferGetPixelFormatType(pb)
        else { throw FFmpegError(-1, "Non-contiguous Metal field references") }
        do {
            let run: Graph
            if let graph, graph.method == method, graph.order == order, graph.nextNumber == n,
               graph.previous === previous.pixelBuffer, graph.current === pb {
                run = graph
            } else {
                graph = nil
                run = try Graph(pb, method: method, order: order, strictStill: strictStill)
                _ = try run.push(previous.pixelBuffer, number: n - 1)
                _ = try run.push(pb, number: n)
            }
            guard let output = try run.push(next.pixelBuffer, number: n + 1) else {
                throw FFmpegError(-1, "No output from " + method.title)
            }
            run.previous = pb
            run.current = next.pixelBuffer
            run.nextNumber = n + 1
            graph = run
            return DecodedFrame(number: n, pts: frame.pts, pixelBuffer: output, dynamicRange: frame.dynamicRange,
                                pictureType: frame.pictureType)
        } catch {
            graph = nil
            throw error
        }
    }
}
