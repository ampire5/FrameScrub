import CoreImage
import Foundation
import Testing
@testable import FrameScrubCore

@Suite struct KeyframeThumbnailTests {
    @Test func momentsSkipBlackAndCollapseRepeatedFrames() throws {
        let context = try #require(CGContext(data: nil, width: 288, height: 162, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 288, height: 162))
        context.setFillColor(gray: 0.5, alpha: 1)
        context.fill(CGRect(x: 96, y: 54, width: 192, height: 54))
        let atlas = try #require(context.makeImage())
        let slots = CardStoryboard.moments(atlas)
        #expect(slots.count == 1)
        #expect(slots.first == 4 || slots.first == 5)
        #expect(CardStoryboard.sample(9, in: atlas) == nil)
        #expect(CardStoryboard.sample(0, in: atlas)?.width == 96)
    }

    @Test func storyboardIsBoundedAndCancellationPrecedesFileAccess() throws {
        let flag = CancellationFlag()
        let result = try CardStoryboard.make(url: Fixtures.url(Fixtures.withAudioGOP25), cancel: flag)
        let image = try #require(result)
        #expect(image.width == 576 && image.height == 324)
        #expect(image.bytesPerRow * image.height <= 768 * 1024)
        flag.cancel()
        let missing = makeTemporaryDirectory().appendingPathComponent("missing.mp4")
        let cancelled = try CardStoryboard.make(url: missing, cancel: flag)
        #expect(cancelled == nil)
    }

    @Test func storyboardCacheReopensSeparatesLayoutsAndRejectsReplacements() throws {
        let directory = makeTemporaryDirectory()
        let url = directory.appendingPathComponent("clip.mp4")
        try FileManager.default.copyItem(at: Fixtures.url(Fixtures.withAudioGOP25), to: url)
        let flag = CancellationFlag()
        var generations = 0
        func read(_ format: CardStoryboard.Format) throws -> CGImage? {
            try CardStoryboard.cached(url: url, format: format, cancel: flag, directory: directory) {
                generations += 1
                return try CardStoryboard.make(url: url, cancel: flag, format: format)
            }
        }
        for format in [CardStoryboard.Format.compactSheet, .sheet, .largeStrip, .largeSkim] {
            let first = try read(format)
            let reopened = try read(format)
            #expect(first?.width == format.width)
            #expect(reopened?.height == format.height)
        }
        #expect(generations == 4)
        try Data(contentsOf: url).write(to: url, options: .atomic)
        _ = try read(.sheet)
        #expect(generations == 5)
        flag.cancel()
        let cancelled = try read(.sheet)
        #expect(cancelled == nil)
        #expect(generations == 5)
    }

    @Test func identityDateMatchesTheListingDate() throws {
        let url = makeTemporaryDirectory().appendingPathComponent("video.mp4")
        try Data().write(to: url)
        let identity = try #require(MediaFileIdentity.read(url))
        let listed = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        #expect(identity.modificationDate == listed)
    }
    @Test(arguments: ["", "not a video"])
    func aDamagedFileReportsFailureAndDoesNotBlockTheNextPoster(payload: String) throws {
        let directory = makeTemporaryDirectory()
        let bad = directory.appendingPathComponent("damaged.mp4")
        try Data(payload.utf8).write(to: bad)
        let worker = RecentThumbnailer(store: ThumbnailStore(directory: directory.appendingPathComponent("pictures")),
                                       callbackQueue: DispatchQueue(label: "test.thumbnail-completion"))
        let failed = DispatchSemaphore(value: 0), completed = DispatchSemaphore(value: 0)
        worker.start([.init(url: bad, seconds: nil), .init(url: Fixtures.url(Fixtures.withAudioGOP25), seconds: nil)],
                     failed: { url, failure in
                         #expect(url == bad)
                         #expect(failure.marksUnreadable)
                         failed.signal()
                     }) { url, _ in
            #expect(url == Fixtures.url(Fixtures.withAudioGOP25))
            completed.signal()
        }
        #expect(completed.wait(timeout: .now() + 5) == .success)
        #expect(failed.wait(timeout: .now() + 1) == .success)
        worker.cancel()
    }

    @Test func picksTheKeyframeAtOrBeforeThePositionAndKnowsTheLength() throws {
        let result = try #require(KeyframeThumbnail.make(url: Fixtures.url(Fixtures.withAudioGOP25), at: 2.5))
        #expect(abs(result.duration - 4) < 0.1)
        #expect(result.picture.extent == CGRect(x: 0, y: 0, width: 640, height: 360))
        #expect(abs(result.seconds - 2) < 0.05)   // keyframes every second
    }

    @Test func withoutAPositionItLooksTenPercentIn() throws {
        let result = try #require(KeyframeThumbnail.make(url: Fixtures.url(Fixtures.h264), at: nil))
        #expect(result.seconds == 0)   // 10 % of 20 s is 2 s; the keyframe before it is the first
        #expect(abs(result.duration - 20) < 0.1)
    }

    @Test func thePictureIsUprightWithSquarePixels() throws {
        let rotated = try #require(KeyframeThumbnail.make(url: Fixtures.url(Fixtures.rotated), at: 1))
        #expect(rotated.picture.extent.size == CGSize(width: 360, height: 640))
        let anamorphic = try #require(KeyframeThumbnail.make(url: Fixtures.url(Fixtures.anamorphic), at: 0))
        #expect(abs(anamorphic.picture.extent.width / anamorphic.picture.extent.height - 720 * 64 / 45 / 576.0) < 0.01)
    }

    @Test func aFileThatCannotBeDecodedHasNone() throws {
        #expect(KeyframeThumbnail.make(url: Fixtures.url(Fixtures.noDecoder), at: 1) == nil)
    }

    @Test func theRecentFilesWorkerSavesPicturesAndReportsLengths() async throws {
        let store = ThumbnailStore(directory: makeTemporaryDirectory())
        let worker = RecentThumbnailer(store: store, callbackQueue: DispatchQueue(label: "test"))
        let url = Fixtures.url(Fixtures.withAudioGOP25)
        let duration: Double = await withCheckedContinuation { continuation in
            worker.start([RecentThumbnailer.Job(url: url, seconds: 1)]) { _, facts in continuation.resume(returning: facts.duration ?? 0) }
        }
        #expect(abs(duration - 4) < 0.1)
        #expect(store.image(for: url) != nil)
    }

    @Test func theRecentFilesWorkerKeepsAnExistingPlaybackPicture() async throws {
        let store = ThumbnailStore(directory: makeTemporaryDirectory())
        let worker = RecentThumbnailer(store: store, callbackQueue: DispatchQueue(label: "test"), fillsMissingOnly: true)
        let url = Fixtures.url(Fixtures.withAudioGOP25)
        let picture = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 42, height: 24))
        _ = try #require(store.save(picture, for: url, context: CIContext()))
        await withCheckedContinuation { (completion: CheckedContinuation<Void, Never>) in
            worker.start([.init(url: url, seconds: 1)], failed: { _, _ in
                Issue.record("Could not generate the fixture's thumbnail")
                completion.resume()
            }) { _, _ in completion.resume() }
        }
        let kept = try #require(store.image(for: url))
        #expect(kept.width == 42 && kept.height == 24)
    }

    /// A kept poster without facts: a probe brings them and makes no picture.
    @Test func aFactsOnlyJobProbesWithoutAPicture() async throws {
        let store = ThumbnailStore(directory: makeTemporaryDirectory())
        let worker = RecentThumbnailer(store: store, callbackQueue: DispatchQueue(label: "test"))
        let url = Fixtures.url(Fixtures.h264)
        let codec: String? = await withCheckedContinuation { continuation in
            worker.start([RecentThumbnailer.Job(url: url, seconds: nil, factsOnly: true)]) { _, facts in
                continuation.resume(returning: facts.codec)
            }
        }
        #expect(codec == "H.264")
        #expect(store.image(for: url) == nil)
    }
}
