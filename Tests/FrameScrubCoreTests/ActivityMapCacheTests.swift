import Foundation
import Testing
@testable import FrameScrubCore

@Suite struct ActivityMapCacheTests {
    private func fixture() throws -> (URL, URL, MediaFileIdentity) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("clip.mp4")
        try Data([1, 2, 3]).write(to: file)
        return (root.appendingPathComponent("catalog.sqlite"), file, try #require(MediaFileIdentity.read(file)))
    }

    private func sample(_ start: Double, score: Double = 0.8, reason: ActivityReason = .sceneCut) -> ActivitySample {
        ActivitySample(start: start, end: start + 0.5, score: score, reason: reason)!
    }

    @Test func reopenReusesOnlyMeasurementsAndClearDropsThem() async throws {
        let (db, _, id) = try fixture()
        defer { try? FileManager.default.removeItem(at: db.deletingLastPathComponent()) }
        let catalog = MediaCatalog(url: db)
        let cache = ActivityMapCache(catalog: catalog)
        try catalog.put([.init(identity: id, readerVersion: 1, payload: Data([9]))])
        let first = [sample(0), sample(0.5, score: 0.1, reason: .lightingChange)]
        let second = [sample(7, score: 0, reason: .pictureChange)]
        cache.store(first, in: 0..<6, for: id, duration: 12)
        cache.store(second, in: 6..<12, for: id, duration: 12)
        let reopened = ActivityMapCache(catalog: MediaCatalog(url: db))
        let snapshot = try #require(reopened.load(for: id, duration: 12))
        #expect(snapshot.map == ActivityMap(duration: 12, samples: first + second))
        #expect(snapshot.map.coverage(in: 1..<7) == 0)
        #expect(snapshot.map.coverage(in: 7..<7.5) == 1)
        #expect(snapshot.map.peaks.count == 1)
        #expect(snapshot.examined.count == 2)
        #expect(try catalog.records([id], readerVersion: 1)[id]?.payload == Data([9]))
        #expect(reopened.load(for: id, duration: 12, isCancelled: { true }) == nil)
        #expect(reopened.load(for: id, duration: 13) == nil)
        try await catalog.clear()
        #expect(reopened.load(for: id, duration: 12) == nil)
    }

    @Test func staleIdentityAndOldAlgorithmCannotReplaceANewMeasurement() throws {
        let (db, file, old) = try fixture()
        defer { try? FileManager.default.removeItem(at: db.deletingLastPathComponent()) }
        let catalog = MediaCatalog(url: db)
        let cache = ActivityMapCache(catalog: catalog)
        cache.store([sample(0)], in: 0..<6, for: old, duration: 12)
        let recorded = try #require(try catalog.activityWindows(for: old, reader: ActivityMapCache.readerVersion, limit: 1).first)
        #expect(!String(decoding: recorded, as: UTF8.self).contains(file.path))
        try catalog.storeActivityWindow(recorded, for: old, reader: ActivityMapCache.readerVersion + 1, start: 0)
        #expect(cache.load(for: old, duration: 12) == nil)
        cache.store([sample(0)], in: 0..<6, for: old, duration: 12)
        try Data([4, 5, 6]).write(to: file, options: .atomic)
        let current = try #require(MediaFileIdentity.read(file))
        #expect(current != old)
        #expect(cache.load(for: current, duration: 12) == nil)
        cache.store([sample(1)], in: 0..<6, for: current, duration: 12)
        cache.store([sample(2)], in: 0..<6, for: old, duration: 12)
        #expect(cache.load(for: current, duration: 12)?.map.samples == [sample(1)])
    }

    @Test func isolatedBenchCatalogSharesNoEntriesWithAnotherSession() throws {
        let (db, _, id) = try fixture()
        defer { try? FileManager.default.removeItem(at: db.deletingLastPathComponent()) }
        let catalog = MediaCatalog(url: nil)
        let cache = ActivityMapCache(catalog: catalog)
        cache.store([sample(0)], in: 0..<6, for: id, duration: 12)
        #expect(cache.load(for: id, duration: 12)?.map.samples == [sample(0)])
        #expect(try catalog.statistics().diskBytes == 0)
        #expect(ActivityMapCache(catalog: MediaCatalog(url: nil)).load(for: id, duration: 12) == nil)
    }

    @Test func boundedCacheIgnoresInvalidPayloadsAndKeepsLaterWindows() throws {
        let (db, _, id) = try fixture()
        defer { try? FileManager.default.removeItem(at: db.deletingLastPathComponent()) }
        let catalog = MediaCatalog(url: db, limits: .init(metadataTotalBytes: ActivityMapCache.windowBytes * 2))
        let cache = ActivityMapCache(catalog: catalog)
        cache.store([sample(0)], in: 0..<6, for: id, duration: 18)
        cache.store([sample(6)], in: 6..<12, for: id, duration: 18)
        cache.store([sample(12)], in: 12..<18, for: id, duration: 18)
        #expect(cache.load(for: id, duration: 18)?.map.samples == [sample(6), sample(12)])
        try catalog.storeActivityWindow(Data([0]), for: id, reader: ActivityMapCache.readerVersion, start: 6)
        #expect(cache.load(for: id, duration: 18)?.map.samples == [sample(12)])
        cache.store([], in: 12..<18, for: id, duration: 18)
        #expect(cache.load(for: id, duration: 18)?.map.samples == [sample(12)])
    }
}
