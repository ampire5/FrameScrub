import Testing
@testable import FrameScrubCore

@Suite struct MapProjectionTests {
    @Test func compressionKeepsPeakAtItsOriginalPresentationTime() throws {
        let earlier = try #require(ActivitySample(start: 401.4, end: 401.5, score: 0.85, reason: .pictureChange))
        let later = try #require(ActivitySample(start: 449, end: 450, score: 0.4, reason: .sceneCut))
        let map = ActivityMap(duration: 1_000, samples: [later, earlier])
        let projection = map.projection(in: 0..<1_000, columns: 10)
        #expect(projection.columns.count == 10)
        #expect(projection.columns[4].peak?.time == 401.5)
        #expect(projection.columns[4].intensity == 0.85)
        #expect(projection.columns[5].coverage == 0)
        #expect(projection.columns[5].peak == nil)
        #expect(projection.columns.filter { $0.peak != nil }.count == 1)
    }

    @Test func partialAndOverlappingCoverageIsCountedOnce() throws {
        let still = try #require(ActivitySample(start: 1, end: 4, score: 0, reason: .pictureChange))
        let overlap = try #require(ActivitySample(start: 2, end: 5, score: 0, reason: .pictureChange))
        let map = ActivityMap(duration: 8, samples: [still, overlap])
        let projection = map.projection(in: 0..<8, columns: 4)
        #expect(map.coverage == 0.5)
        #expect(projection.columns.map(\.coverage) == [0.5, 1, 0.5, 0])
        #expect(projection.columns.allSatisfy { $0.intensity == 0 })
    }

    @Test func peakAtSourceEndIsRetainedAndSubrangeIsClipped() throws {
        let sample = try #require(ActivitySample(start: 6, end: 8, score: 0.75, reason: .sceneCut))
        let map = ActivityMap(duration: 8, samples: [sample])
        let projection = map.projection(in: 4..<10, columns: 2)
        #expect(projection.range == 4..<8)
        #expect(projection.columns.last?.peak?.time == 8)
        #expect(map.projection(in: 9..<10, columns: 4).columns.isEmpty)
    }
}
