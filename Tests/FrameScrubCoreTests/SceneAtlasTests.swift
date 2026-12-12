import Testing
@testable import FrameScrubCore

struct SceneAtlasTests {
    private func solid(_ value: UInt8) -> SceneSignature {
        SceneSignature(rgb: Array(repeating: value, count: SceneSignature.width * SceneSignature.height * 3))
    }

    @Test func recurringPicturesKeepTheirGroupAndSkipDuplicatePTS() {
        var index = SceneAtlas()
        #expect(index.insert(pts: 100, signature: solid(0)) == 0)
        #expect(index.insert(pts: 200, signature: solid(255)) == 1)
        #expect(index.insert(pts: 300, signature: solid(20)) == 0)
        #expect(index.insert(pts: 300, signature: solid(0)) == nil)
        #expect(index.insert(pts: 400, signature: solid(40)) == 2)
        #expect(index.insert(pts: 500, signature: solid(24)) == 2)
    }

    @Test func sparseSampleCoversEveryBandAndExpandsWithoutRepeats() {
        let index = FrameIndex(pts: (100..<1300).map(Int64.init), keyframePTS: [100], timeBase: 0.1)
        let cells = SceneAtlas.targets(duration: 120, time: 87, index: index)
        #expect(cells.count == 60)
        #expect(Set(cells.map(\.target)).count == cells.count)
        #expect(cells.prefix(12).map { Int($0.target / 10) } == Array(0..<12))
        #expect(cells.prefix(12).contains { $0.target == 87 })
    }

    @Test func shortAndVariableRateClipsKeepOnlyRealFrames() {
        let index = FrameIndex(pts: [11, 12, 42], keyframePTS: [11], timeBase: 1)
        let cells = SceneAtlas.targets(duration: 32, time: 12, index: index)
        #expect(cells.map(\.target) == [0, 1, 31])
        #expect(SceneAtlas.targets(duration: 0, time: 0, index: index).isEmpty)
    }
}
