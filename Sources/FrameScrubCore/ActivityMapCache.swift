import Foundation

/// A worker-only cache of successful measurements. Decoding a window never
/// implies that its whole time range was measured (e.g. low frame rates).
public struct ActivityMapCache: Sendable {
    public struct Snapshot: Sendable {
        public let map: ActivityMap
        public let examined: [Range<Double>]
    }

    // One half-second comparison per sample in a six-second window. The payload
    // fits twelve sets of three IEEE doubles + a reason, with JSON overhead.
    static let windowBytes = 2 << 10
    static let readerVersion = 1
    public static let maximumWindows = VirtualCutTimeline.maximumRanges / 12
    public static let windowLength = 6.0

    private struct Window: Codable {
        let duration: Double
        let start: Double
        let end: Double
        let samples: [Sample]
    }

    private struct Sample: Codable {
        let start: Double
        let end: Double
        let score: Double
        let reason: Int

        init(_ sample: ActivitySample) {
            start = sample.range.lowerBound
            end = sample.range.upperBound
            score = sample.score
            switch sample.reason {
            case .pictureChange: reason = 0
            case .sceneCut: reason = 1
            case .lightingChange: reason = 2
            }
        }

        func validated(in range: Range<Double>) -> ActivitySample? {
            guard start >= range.lowerBound, end <= range.upperBound else { return nil }
            let kind: ActivityReason
            switch reason {
            case 0: kind = .pictureChange
            case 1: kind = .sceneCut
            case 2: kind = .lightingChange
            default: return nil
            }
            return ActivitySample(start: start, end: end, score: score, reason: kind)
        }
    }

    private let catalog: MediaCatalog
    public init(catalog: MediaCatalog = .shared) { self.catalog = catalog }

    public func load(for id: MediaFileIdentity, duration: Double,
                     isCancelled: () -> Bool = { false }) -> Snapshot? {
        guard !isCancelled(), let records = try? catalog.activityWindows(for: id, reader: Self.readerVersion,
                                                                        limit: Self.maximumWindows) else { return nil }
        var samples: [ActivitySample] = []
        var examined: [Range<Double>] = []
        let decoder = JSONDecoder()
        for data in records {
            guard !isCancelled() else { return nil }
            guard let window = try? decoder.decode(Window.self, from: data),
                  window.duration == duration, window.start >= 0, window.start < window.end,
                  window.end <= duration, window.end <= window.start + Self.windowLength,
                  (1...12).contains(window.samples.count) else { continue }
            let range = window.start..<window.end
            let valid = window.samples.compactMap { $0.validated(in: range) }
            guard valid.count == window.samples.count else { continue }
            examined.append(range)
            samples += valid
        }
        guard !samples.isEmpty, !isCancelled() else { return nil }
        return Snapshot(map: ActivityMap(duration: duration, samples: samples), examined: examined)
    }

    public func store(_ samples: [ActivitySample], in range: Range<Double>, for id: MediaFileIdentity,
                      duration: Double) {
        guard !samples.isEmpty else { return }
        let window = Window(duration: duration, start: range.lowerBound, end: range.upperBound,
                            samples: samples.map(Sample.init))
        guard let data = try? JSONEncoder().encode(window) else { return }
        try? catalog.storeActivityWindow(data, for: id, reader: Self.readerVersion, start: window.start)
    }
}
