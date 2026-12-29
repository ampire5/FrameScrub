import Testing
@testable import FrameScrubCore

private func signature(_ pixel: (Int) -> (UInt8, UInt8, UInt8)) -> SceneSignature {
    let rgb = (0..<(SceneSignature.width * SceneSignature.height)).flatMap {
        let (r, g, b) = pixel($0)
        return [r, g, b]
    }
    return SceneSignature(rgb: rgb)
}

private func grayscale(_ level: UInt8) -> SceneSignature {
    signature { _ in (level, level, level) }
}

@Suite struct ActivityTests {
    @Test func measuredStillnessAndUnknownIntervalsStayDistinct() throws {
        let scene = grayscale(50)
        let first = ActivityFrame(time: 1, signature: scene)
        let second = ActivityFrame(time: 2, signature: scene)
        let measured = try #require(ActivitySample.compare(first, second, maximumGap: 1))
        #expect(measured.score == 0)
        #expect(ActivitySample.compare(second, first, maximumGap: 1) == nil)
        #expect(ActivitySample.compare(first, second, maximumGap: 0.9) == nil)
        let map = ActivityMap(duration: 4, samples: [measured])
        #expect(map.coverage == 0.25)
        #expect(map.coverage(in: 1..<2) == 1)
        #expect(map.coverage(in: 2..<3) == 0)
        #expect(map.peaks.isEmpty)
    }

    @Test func aUniformFlashIsWeakerThanLargeLocalChange() throws {
        let first = ActivityFrame(time: 0, signature: grayscale(50))
        let flash = ActivityFrame(time: 1, signature: grayscale(150))
        let motion = ActivityFrame(time: 1, signature: signature { index in
            let level: UInt8 = index.isMultiple(of: 3) ? 160 : 50
            return (level, level, level)
        })
        let flashSample = try #require(ActivitySample.compare(first, flash, maximumGap: 1))
        let motionSample = try #require(ActivitySample.compare(first, motion, maximumGap: 1))
        #expect(flashSample.reason == .lightingChange)
        #expect(motionSample.reason == .pictureChange)
        #expect(flashSample.score < motionSample.score)
        #expect(ActivityMap(duration: 2, samples: [flashSample]).peaks.isEmpty)
        #expect(ActivityMap(duration: 2, samples: [motionSample]).peaks.map(\.time) == [1])
    }

    @Test func chromaticCutSurvivesLightingDiscountAndNoiseDoesNotCreateEvent() throws {
        let first = ActivityFrame(time: 0, signature: grayscale(50))
        let noise = ActivityFrame(time: 1, signature: signature { index in
            let level = UInt8(44 + index % 12)
            return (level, level, level)
        })
        let cut = ActivityFrame(time: 1, signature: signature { _ in (30, 30, 190) })
        let noiseSample = try #require(ActivitySample.compare(first, noise, maximumGap: 1))
        let cutSample = try #require(ActivitySample.compare(first, cut, maximumGap: 1))
        #expect(noiseSample.score == 0)
        #expect(cutSample.reason == .sceneCut)
        #expect(ActivityMap(duration: 2, samples: [cutSample]).peaks.map(\.time) == [1])
    }

    @Test func evaluatesElapsedTimeAndGroupsMeasuredPanWhileKeepingSeparateEvents() throws {
        let first = ActivityFrame(time: 0, signature: grayscale(50))
        let changing = signature { index in
            let level: UInt8 = index % 3 == 0 ? 160 : 50
            return (level, level, level)
        }
        let fast = try #require(ActivitySample.compare(first, .init(time: 0.25, signature: changing), maximumGap: 1))
        let slow = try #require(ActivitySample.compare(first, .init(time: 1, signature: changing), maximumGap: 1))
        #expect(fast.score > slow.score)

        let samples = try [
            #require(ActivitySample(start: 0, end: 0.25, score: 0.5, reason: .pictureChange)),
            #require(ActivitySample(start: 0.25, end: 0.5, score: 0.8, reason: .pictureChange)),
            #require(ActivitySample(start: 0.5, end: 0.75, score: 0.6, reason: .pictureChange)),
            #require(ActivitySample(start: 1, end: 1.25, score: 0.7, reason: .pictureChange))
        ]
        let map = ActivityMap(duration: 2, samples: samples)
        #expect(map.peaks.map(\.time) == [0.5, 1.25])
        #expect(map.peaks.first?.range == 0..<0.75)
        #expect(map.nextPeak(after: 0.5)?.time == 1.25)
        #expect(map.previousPeak(before: 1.25)?.time == 0.5)
        #expect(map.nextPeak(after: 1.25) == nil)
        #expect(map.previousPeak(before: 0.5) == nil)
    }

    @Test func overlappingComparisonsAreGroupedInPresentationTimeOrder() throws {
        let wide = try #require(ActivitySample(start: 0, end: 10, score: 0.7, reason: .pictureChange))
        let early = try #require(ActivitySample(start: 1, end: 2, score: 0.8, reason: .pictureChange))
        let neighbor = try #require(ActivitySample(start: 2, end: 2.5, score: 0.9, reason: .pictureChange))
        let map = ActivityMap(duration: 12, samples: [wide, early, neighbor])
        #expect(map.peaks.map(\.time) == [2.5, 10])
    }

    @Test func analysisSamplesRealVFRPresentationTimes() throws {
        let (_, index) = try openIndexed(Fixtures.vfr)
        let url = Fixtures.url(Fixtures.vfr)
        let shared = try ReadCache(url: url, budgetBytes: ReadCache.blockSize)
        let range = 0.25..<2.25
        let result = try ActivityMediaAnalysis.collect(in: range, url: url, sharedCache: shared, isCancelled: { false })
        #expect(result.samples.count >= 2)
        for sample in result.samples {
            #expect(range.contains(sample.range.lowerBound))
            #expect(range.contains(sample.time))
            let frame = index.frameNumber(forSeconds: sample.time)
            #expect(abs(index.seconds(forFrame: frame) - sample.time) < 1e-8)
        }
    }

    @Test func cancelledAnalysisStartsNoSharedRead() throws {
        let url = Fixtures.url(Fixtures.vfr)
        let shared = try ReadCache(url: url, budgetBytes: ReadCache.blockSize)
        #expect(throws: CancellationError.self) {
            try ActivityMediaAnalysis.collect(in: 0..<2, url: url, sharedCache: shared, isCancelled: { true })
        }
        #expect(shared.stats.requests == 0)
    }
}
