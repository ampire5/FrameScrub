import Foundation
import Testing
@testable import FrameScrubCore

@Suite struct DirectorReturnTests {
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
