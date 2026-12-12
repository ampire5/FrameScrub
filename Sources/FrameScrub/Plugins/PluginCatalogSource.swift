import AppKit
import FrameScrubCore
import HomeScreenKit
import HomeScreenModel
import ImageIO

/// Lives with a registered page. Browser subscriptions and thumbnail work stop when Home leaves.
@MainActor final class PluginCatalogSource {
    let descriptor: PluginCutCatalog
    let origin: PluginOrigin
    let page: Int
    var locationID: String { "plugin-cut:\(origin):\(descriptor.id)" }
    private var retired = false
    private var cards: [String: VirtualCutCard] = [:]
    private(set) var lastListing: BrowserListing?
    private var listingTask: Task<Void, Never>?
    private var imageTask: Task<Void, Never>?
    private var wantedImages: [String] = []
    private var images: [String: CGImage] = [:]

    init(descriptor: PluginCutCatalog, origin: PluginOrigin, page: Int) {
        self.descriptor = descriptor
        self.origin = origin
        self.page = page
    }

    func listing() -> AsyncThrowingStream<BrowserListing, Error> {
        guard !retired else { return AsyncThrowingStream { $0.finish() } }
        listingTask?.cancel()
        let endpoint = descriptor.endpoint
        return AsyncThrowingStream { continuation in
            let task = Task { [weak self] in
                var failure: (any Error)?
                defer {
                    if !Task.isCancelled { self?.listingTask = nil }
                    continuation.finish(throwing: failure)
                }
                do {
                    let list: [VirtualCutCard] = try await CatalogHTTP.decode(endpoint, limit: 1_048_576)
                    try Task.checkCancellation()
                    guard let self, !retired else { return }
                    guard list.count <= 2000, list.allSatisfy(\.isValid),
                          Set(list.map(\.id)).count == list.count else { throw CatalogHTTP.Failure.invalid }
                    let incoming = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
                    images = images.filter { incoming[$0.key]?.revision == cards[$0.key]?.revision }
                    cards = incoming
                    let listing = BrowserListing(entries: list.map {
                        BrowserEntry(url: endpoint.appendingPathComponent($0.id), name: $0.title, kind: .collection,
                                     key: $0.id, subtitle: FrameNaming.timecode($0.duration))
                    }, complete: true)
                    lastListing = listing
                    continuation.yield(listing)
                } catch {
                    if !Task.isCancelled, !(error is CancellationError) { failure = error }
                }
            }
            listingTask = task
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func cut(_ id: String) async throws -> (VirtualCut, VirtualCutTimeline) {
        guard !retired else { throw CancellationError() }
        guard cards[id] != nil else { throw CatalogHTTP.Failure.invalid }
        let result = try await CatalogHTTP.cut(descriptor.endpoint.appendingPathComponent(id), id: id)
        guard !retired else { throw CancellationError() }
        return result
    }

    func want(_ ids: [String], publish: @escaping (String, CGImage) -> Void) {
        guard !retired else { return }
        for id in ids { if let image = images[id] { publish(id, image) } }
        wantedImages = Array(ids.prefix(48)).filter { cards[$0] != nil && images[$0] == nil }
        guard imageTask == nil, !wantedImages.isEmpty else { return }
        imageTask = Task(priority: .utility) { [weak self] in
            while let self, !Task.isCancelled, !wantedImages.isEmpty {
                let id = wantedImages.removeFirst()
                guard let revision = cards[id]?.revision else { continue }
                let url = descriptor.endpoint.appendingPathComponent(id).appendingPathComponent("preview")
                if let image = try? await CatalogHTTP.image(url), !Task.isCancelled, cards[id]?.revision == revision {
                    if images.count >= 64 { images.removeAll(keepingCapacity: true) }
                    images[id] = image
                    publish(id, image)
                }
            }
            if !Task.isCancelled { self?.imageTask = nil }
        }
    }

    func stop() {
        imageTask?.cancel()
        imageTask = nil
        wantedImages = []
    }

    func retire() {
        retired = true
        listingTask?.cancel()
        listingTask = nil
        stop()
        lastListing = nil
        cards.removeAll()
        images.removeAll()
    }
}

private enum CatalogHTTP {
    enum Failure: LocalizedError {
        case invalid, unavailable
        var errorDescription: String? {
            switch self {
            case .invalid: "The plugin returned an invalid catalog response."
            case .unavailable: "The plugin catalog could not be reached."
            }
        }
    }

    final class RejectRedirects: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static let session = URLSession(configuration: .ephemeral, delegate: RejectRedirects(), delegateQueue: nil)

    static func decode<T: Decodable & Sendable>(_ url: URL, limit: Int) async throws -> T {
        let data = try await data(url, limit: limit)
        return try JSONDecoder().decode(T.self, from: data)
    }

    @concurrent static func cut(_ url: URL, id: String) async throws -> (VirtualCut, VirtualCutTimeline) {
        let cut: VirtualCut = try await decode(url, limit: 2_097_152)
        try Task.checkCancellation()
        guard cut.id == id, let timeline = cut.timeline else { throw Failure.invalid }
        return (cut, timeline)
    }

    static func image(_ url: URL) async throws -> CGImage? {
        let data = try await data(url, limit: 524_288)
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 512,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary)
    }

    private static func data(_ url: URL, limit: Int) async throws -> Data {
        try Task.checkCancellation()
        let (stream, response) = try await session.bytes(for: URLRequest(url: url, timeoutInterval: 12))
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw Failure.unavailable }
        guard response.expectedContentLength <= Int64(limit) else { throw Failure.invalid }
        var bytes = Data()
        if response.expectedContentLength > 0 { bytes.reserveCapacity(Int(response.expectedContentLength)) }
        for try await byte in stream {
            guard bytes.count < limit else { throw Failure.invalid }
            bytes.append(byte)
        }
        return bytes
    }
}
