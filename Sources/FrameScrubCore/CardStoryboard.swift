import CoreImage
import Foundation

/// Nine full-frame samples share an atlas across Home presentations.
public enum CardStoryboard {
    public enum Format: Hashable, Sendable {
        case compactSheet, sheet, strip, wideStrip, largeStrip, skim, wideSkim, largeSkim

        public static func strip(pixels: CGFloat) -> Self {
            pixels <= 5 * 256 ? .strip : pixels <= 5 * 384 ? .wideStrip : .largeStrip
        }

        public static func skim(pixels: CGFloat) -> Self {
            pixels <= 480 ? .skim : pixels <= 720 ? .wideSkim : .largeSkim
        }

        var tileWidth: Int {
            switch self {
            case .compactSheet: 96
            case .sheet: 192
            case .strip: 256
            case .wideStrip: 384
            case .largeStrip: 576
            case .skim: 480
            case .wideSkim: 720
            case .largeSkim: 960
            }
        }

        var columns: Int {
            switch self {
            case .strip, .wideStrip, .largeStrip: 5
            default: 3
            }
        }
        var rows: Int { columns == 5 ? 1 : 3 }
        public var isStrip: Bool { columns == 5 }
        public var tileHeight: Int { isStrip ? tileWidth : tileWidth * 9 / 16 }
        public var width: Int { columns * tileWidth }
        public var height: Int { rows * tileHeight }
        public var bytes: Int { width * height * 4 }
    }

    private static let renderer = CIContext(options: [.cacheIntermediates: false])

    public static func cached(url: URL, format: Format, cancel: CancellationFlag) throws -> CGImage? {
        let directory = ThumbnailStore.storyboardDirectory
        return try cached(url: url, format: format, cancel: cancel, directory: directory) {
            if !format.isStrip, let identity = MediaFileIdentity.read(url) {
                for larger in [Format.sheet, .skim, .wideSkim, .largeSkim] where larger.tileHeight > format.tileHeight {
                    guard !cancel.isCancelled else { return nil }
                    let store = ThumbnailStore(directory: directory, limit: 2000, maxSide: CGFloat(larger.width),
                                               variantSuffix: "-h" + String(larger.height))
                    if let existing = store.image(for: identity, predecode: true),
                       existing.width == larger.width, existing.height == larger.height {
                        return scaled(existing, to: format)
                    }
                }
                if format == .sheet || format == .compactSheet {
                    guard let master = try make(url: url, cancel: cancel, format: .skim),
                          !cancel.isCancelled, identity.isCurrent else { return nil }
                    let store = ThumbnailStore(directory: directory, limit: 2000, maxSide: CGFloat(Format.skim.width),
                                               variantSuffix: "-h" + String(Format.skim.height))
                    store.save(CIImage(cgImage: master), for: url, context: renderer, identity: identity)
                    return scaled(master, to: format)
                }
            }
            return try make(url: url, cancel: cancel, format: format)
        }
    }

    private static func scaled(_ image: CGImage, to format: Format) -> CGImage? {
        let small = ImageScaling.lanczos(CIImage(cgImage: image), to: CGSize(width: format.width, height: format.height))
        return renderer.createCGImage(small, from: small.extent)
    }

    public static func sample(_ slot: Int, in atlas: CGImage) -> CGImage? {
        guard (0..<9).contains(slot) else { return nil }
        let w = atlas.width / 3, h = atlas.height / 3
        return atlas.cropping(to: CGRect(x: slot % 3 * w, y: slot / 3 * h, width: w, height: h))
    }

    /// The sharpest well-exposed sample first, followed by visually distinct alternatives.
    public static func moments(_ atlas: CGImage) -> [Int] {
        let frames = (0..<9).compactMap { sample($0, in: atlas).map { SceneSignature.of(CIImage(cgImage: $0)) } }
        guard frames.count == 9 else { return [4] }
        let scores = frames.map { frame -> Double in
            var edge = 0, light = 0
            for i in stride(from: 0, to: frame.rgb.count, by: 3) {
                let value = Int(frame.rgb[i + 1])
                if value > 16 && value < 240 { light += 1 }
                if (i / 3) % SceneSignature.width != 0 { edge += abs(value - Int(frame.rgb[i - 2])) }
            }
            return Double(edge + light * 4) * Double(light)
        }
        var picks: [Int] = []
        for i in scores.indices.sorted(by: { scores[$0] > scores[$1] }) {
            if picks.isEmpty || (scores[i] > 0 && picks.allSatisfy({ frames[$0].difference(frames[i]) >= 30 })) {
                picks.append(i)
            }
            if picks.count == 4 { break }
        }
        return picks
    }

    static func cached(url: URL, format: Format, cancel: CancellationFlag, directory: URL,
                       generate: () throws -> CGImage?) throws -> CGImage? {
        guard !cancel.isCancelled, let identity = MediaFileIdentity.read(url) else { return nil }
        // The two largest layouts can have the same width. Keep the height in
        // the variant as well so they cannot replace each other.
        let store = ThumbnailStore(directory: directory, limit: 2000, maxSide: CGFloat(format.width),
                                   variantSuffix: "-h" + String(format.height))
        if let image = store.image(for: identity, predecode: true),
           image.width == format.width, image.height == format.height {
            return cancel.isCancelled ? nil : image
        }
        guard !cancel.isCancelled, let image = try generate(), !cancel.isCancelled,
              identity.isCurrent else { return nil }
        store.save(CIImage(cgImage: image), for: url, context: renderer, identity: identity)
        return cancel.isCancelled ? nil : image
    }

    public static func make(url: URL, cancel: CancellationFlag, format: Format = .sheet) throws -> CGImage? {
        guard !cancel.isCancelled else { return nil }
        let source = try MediaSource(url: url, readAhead: false)
        guard source.durationSeconds.isFinite, source.durationSeconds > 0 else { return nil }
        let index = source.approximateIndex()
        let decoder = try VideoDecoder(source: source, index: index, preferHardware: true,
                                       allowVideoToolboxBackend: true, softwareThreads: 1)
        let width = format.tileWidth, height = format.tileHeight
        let count = format.columns * format.rows
        guard let canvas = CGContext(data: nil, width: format.width, height: format.height,
                                     bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        canvas.setFillColor(gray: 0.05, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: format.width, height: format.height))
        var lastSample: Int64?
        for slot in 0..<count {
            guard !cancel.isCancelled else { return nil }
            let ok = try autoreleasepool { () throws -> Bool in
                let time = source.durationSeconds * (Double(slot) + 0.5) / Double(count)
                try decoder.seekToKeyframe(near: index.frameNumber(forSeconds: time))
                guard !cancel.isCancelled, var frame = try decoder.nextFrame() else { return false }
                // Short clips can have only one keyframe. Advance within a repeated
                // GOP without turning each thumbnail into an unbounded exact seek.
                if let lastSample, frame.pts <= lastSample {
                    for _ in 0..<min(24, slot * 3) {
                        guard !cancel.isCancelled else { return false }
                        if index.seconds(forPTS: frame.pts) >= time { break }
                        guard let next = try decoder.nextFrame() else { break }
                        frame = next
                    }
                }
                lastSample = frame.pts
                let rotation = source.rotationClockwise
                let geometry = DisplayGeometry.resolve(mode: .auto,
                    upright: FrameImageRenderer.uprightSize(of: frame, rotationClockwise: rotation),
                    rotationClockwise: rotation, sampleAspect: source.sampleAspect, detectedCrop: nil)
                var image = geometry.applied(to: FrameImageRenderer.image(for: frame, rotationClockwise: rotation, toneMapToSDR: true))
                if format.columns == 5 {
                    let size = min(image.extent.width, image.extent.height)
                    image = image.cropped(to: CGRect(x: image.extent.midX - size / 2, y: image.extent.midY - size / 2,
                                                     width: size, height: size))
                }
                let scale = min(CGFloat(width) / image.extent.width, CGFloat(height) / image.extent.height)
                let target = CGSize(width: max(1, (image.extent.width * scale).rounded()),
                                    height: max(1, (image.extent.height * scale).rounded()))
                let small = ImageScaling.lanczos(image, to: target)
                guard !cancel.isCancelled, let sample = renderer.createCGImage(small, from: small.extent) else { return false }
                canvas.draw(sample, in: CGRect(x: slot % format.columns * width + (width - sample.width) / 2,
                                               y: (format.rows - 1 - slot / format.columns) * height + (height - sample.height) / 2,
                                               width: sample.width, height: sample.height))
                return true
            }
            if !ok { return nil }
        }
        if format == .sheet || format.columns == 5 {
            canvas.setFillColor(gray: 0, alpha: 0.85)
            for x in 1..<format.columns {
                canvas.fill(CGRect(x: x * width - 1, y: 0, width: 2, height: format.height))
            }
            for y in 1..<format.rows {
                canvas.fill(CGRect(x: 0, y: y * height - 1, width: format.width, height: 2))
            }
        }
        return canvas.makeImage()
    }
}
