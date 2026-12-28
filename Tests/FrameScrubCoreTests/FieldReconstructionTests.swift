import CoreImage
import Testing
@testable import FrameScrubCore

@Suite struct FieldReconstructionTests {
    @Test func automaticByDefaultAndSwitchable() {
        #expect(Config().deinterlaceMethod == .match)
        for method in DeinterlaceMethod.allCases {
            let (parsed, issues) = Config.parse("deinterlace-method=\(method.rawValue)")
            #expect(issues.isEmpty)
            #expect(parsed.deinterlaceMethod == method)
            #expect(parsed.text(forKey: "deinterlace-method") == method.rawValue)
        }
        #expect(Config().deinterlace)
        #expect(Config().deinterlaceTemporal)
        #expect(!Config.parse("deinterlace-temporal=no").0.deinterlaceTemporal)
        let (config, warnings) = Config.parse("deinterlace=no")
        #expect(warnings.isEmpty)
        #expect(!config.deinterlace)
        #expect(config.text(forKey: "deinterlace") == "no")
    }

    private func picture(_ rows: [UInt8]) -> CIImage {
        let pixels = rows.flatMap { Array(repeating: [$0, $0, $0, UInt8.max], count: 8).flatMap { $0 } }
        return CIImage(bitmapData: Data(pixels), bytesPerRow: 32, size: CGSize(width: 8, height: rows.count),
                       format: .RGBA8, colorSpace: nil)
    }

    private func rows(_ image: CIImage) -> [UInt8] {
        var data = [UInt8](repeating: 0, count: 32 * Int(image.extent.height))
        CIContext().render(image, toBitmap: &data, rowBytes: 32, bounds: image.extent, format: .RGBA8, colorSpace: nil)
        return stride(from: 0, to: data.count, by: 32).map { data[$0] }
    }

    @Test func restoresEitherParityWithoutCachedNeighbour() throws {
        let kernel = try #require(FieldReconstruction())
        let comb = picture((0..<16).map { $0.isMultiple(of: 2) ? 40 : 200 })
        for order in [FieldOrder.topFirst, .bottomFirst] {
            let result = rows(kernel.apply(comb, previous: nil, order: order))
            #expect(result[2..<14].allSatisfy { $0 == (order == .topFirst ? 40 : 200) })
        }
    }

    @Test func matchUsesWholeFieldIncludingSubtleLinesAndBorders() throws {
        let kernel = try #require(FieldReconstruction())
        for order in [FieldOrder.topFirst, .bottomFirst] {
            let keep = order == .topFirst ? 0 : 1
            let reference = (0..<128).map { UInt8(60 + $0 / 4) }
            var mixed = reference
            for i in 0..<128 where i % 2 != keep {
                mixed[i] = i < 80 ? 200 : reference[i] + 2
            }
            let clean = picture(reference)
            let comb = picture(mixed)
            #expect(rows(kernel.apply(comb, previous: clean, order: order)) == reference)
            #expect(rows(kernel.apply(clean, previous: comb, order: order)) == reference)
        }
    }

    @Test func singleLineCannotTriggerAWholeFieldReplacement() throws {
        let kernel = try #require(FieldReconstruction())
        var detail = [UInt8](repeating: 40, count: 128)
        detail[35] = 200
        let prior = picture([UInt8](repeating: 40, count: 128))
        #expect(rows(kernel.apply(picture(detail), previous: prior, order: .topFirst)) == detail)
    }

    @Test func recoversRealSamplesAndProtectsStaticTextureAndFineLines() throws {
        let kernel = try #require(FieldReconstruction())
        let comb = picture((0..<16).map { $0.isMultiple(of: 2) ? 40 : 200 })
        let prior = picture(Array(repeating: 48, count: 16))
        let recovered = rows(kernel.apply(comb, previous: prior, order: .topFirst))
        #expect(recovered[6] == 40 && recovered[7] == 48)
        #expect(rows(kernel.apply(comb, previous: comb, order: .topFirst)) == rows(comb))
        var detail = [UInt8](repeating: 40, count: 16)
        detail[7] = 200
        let clean = picture(detail)
        #expect(rows(kernel.apply(clean, previous: prior, order: .topFirst)) == detail)
        #expect(rows(kernel.apply(clean, previous: nil, order: .topFirst)) == detail)
        let gradient = (0..<16).map { UInt8($0 * 15) }
        #expect(rows(kernel.apply(picture(gradient), previous: prior, order: .topFirst)) == gradient)
    }
}
