import Foundation
import Testing
@testable import FrameScrubCore

@Suite struct DirectorReturnTests {
    @Test func manualSwitchReusesOnlyTheVerifiedExactPicture() throws {
        let currentURL = Fixtures.url(Fixtures.withAudioGOP25)
        let currentCache = try ReadCache(url: currentURL, budgetBytes: 0)
        defer { currentCache.close() }
        let currentIdentity = try #require(MediaFileIdentity.read(currentURL))
        let index = try #require(try MediaSource.containerIndex(url: currentURL, readCache: currentCache))
        let current = DirectorMedia.Source(identity: currentIdentity, index: index, cache: currentCache, rotation: 0)
        let alternate = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        try FileManager.default.copyItem(at: currentURL, to: alternate)
        defer { try? FileManager.default.removeItem(at: alternate) }

        @Sendable func open() throws -> PreparedOpen {
            let cache = try ReadCache(url: alternate, budgetBytes: ReadCache.blockSize)
            let source = try MediaSource(url: alternate, readCache: cache, readAhead: false)
            cache.probe = StreamProbe(source)
            return PreparedOpen(url: alternate, policy: .local, readCache: cache, source: source,
                                identity: MediaFileIdentity.read(alternate))
        }

        func prepare(at seconds: Double, retained: DirectorMedia.RetainedAngle? = nil,
                     version: String? = nil) throws -> DirectorMedia.Destination {
            try #require(try DirectorMedia.prepare(camera: 1, url: alternate, seconds: seconds, bounds: nil,
                requiredCoverageEnd: nil, expectedVersion: version, current: current, automatic: false,
                cancellation: OpenCancellation(), shouldYield: { false }, retained: retained, open: open))
        }

        let first = try prepare(at: 0.4)
        defer { first.prepared.discard() }
        let retained = try #require(DirectorMedia.RetainedAngle(identity: first.identity, version: first.version,
                                                                 index: first.index, picture: first.frame))
        let repeated = try prepare(at: first.seconds, retained: retained, version: first.version)
        defer { repeated.prepared.discard() }
        #expect(repeated.frame.pixelBuffer === first.frame.pixelBuffer)

        let moved = try prepare(at: 1.4, retained: retained, version: first.version)
        defer { moved.prepared.discard() }
        #expect(moved.frame.number == index.frameNumber(forSeconds: 1.4))
        #expect(moved.frame.pixelBuffer !== first.frame.pixelBuffer)

        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)],
                                              ofItemAtPath: alternate.path)
        let changed = try prepare(at: first.seconds, retained: retained, version: first.version)
        defer { changed.prepared.discard() }
        #expect(changed.identity != first.identity)
        #expect(changed.frame.pts == first.frame.pts)
        #expect(changed.frame.pixelBuffer !== first.frame.pixelBuffer)

        #expect(throws: DirectorMedia.Failure.changed) {
            _ = try prepare(at: first.seconds, retained: retained, version: "wrong")
        }
    }

    @Test func verifiedReturnReusesEntryPictureAndRejectsChangedContent() throws {
        let (source, index) = try openIndexed(Fixtures.h264)
        let identity = try #require(MediaFileIdentity.read(source.url))
        let decoder = try VideoDecoder(source: source, index: index, preferHardware: false)
        let frame = try #require(try decoder.nextFrame())
        let oldCache = try ReadCache(url: source.url, budgetBytes: 0)
        defer { oldCache.close() }
        let version = try VirtualCutMediaVersion.read(from: oldCache)

        @Sendable func open() throws -> PreparedOpen {
            let url = URL(fileURLWithPath: identity.path)
            let cache = try ReadCache(url: url, budgetBytes: 0)
            let reopened = try MediaSource(url: url, readCache: cache)
            return PreparedOpen(url: url, policy: .local, readCache: cache, source: reopened, identity: identity)
        }
        let returned = try DirectorMedia.restore(camera: 0, identity: identity, version: version, index: index,
                                                 picture: frame, cancellation: OpenCancellation(), open: open)
        defer { returned.prepared.discard() }
        #expect(returned.frame.pixelBuffer === frame.pixelBuffer)
        #expect(returned.index.frameCount == index.frameCount)
        #expect(returned.seconds == index.seconds(forPTS: frame.pts))
        #expect(throws: DirectorMedia.Failure.changed) {
            _ = try DirectorMedia.restore(camera: 0, identity: identity, version: "wrong", index: index,
                                          picture: frame, cancellation: OpenCancellation(), open: open)
        }
        let stopped = OpenCancellation()
        stopped.cancel()
        #expect(throws: CancellationError.self) {
            _ = try DirectorMedia.restore(camera: 0, identity: identity, version: version, index: index,
                                          picture: frame, cancellation: stopped) { throw DirectorMedia.Failure.changed }
        }
        let wrongIndex = FrameIndex(pts: [frame.pts + 1], keyframePTS: [], timeBase: index.timeBase)
        #expect(throws: DirectorMedia.Failure.pictureUnavailable) {
            _ = try DirectorMedia.restore(camera: 0, identity: identity, version: version, index: wrongIndex,
                                          picture: frame, cancellation: OpenCancellation()) { throw DirectorMedia.Failure.changed }
        }
    }
}
