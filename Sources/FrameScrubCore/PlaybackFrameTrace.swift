import Foundation
import QuartzCore

/// One bounded, opt-in capture. Numeric event IDs join stages even when the GPU and presentation
/// callbacks arrive out of order. All host times use the same monotonic clock.
public final class PlaybackFrameTrace: @unchecked Sendable {
    public enum Event: Encodable, Sendable {
        case refresh(timestamp: Double, target: Double, width: Int, height: Int, visible: Bool)
        case selection(refresh: Int, clock: Double, clockAt: Double, previous: Int?, target: Int, targetPTS: Int64,
                       ready: Bool, output: Int?, readyBypassed: Int?, exactIndex: Bool)
        case audio(host: Double, media: Double, rate: Double, generation: Int)
        case displaySync(videoRate: Double?, audioRate: Double?, audioError: Double?, refreshesPerFrame: Int?)
        case resetView
        case arrival(frame: Int, pts: Int64, playing: Bool)
        case renderBegin(arrival: Int, refresh: Int?)
        case drawableWait(startedAt: Double, acquired: Bool, onMainThread: Bool)
        case drawable(render: Int, wait: Int? = nil)
        case renderFailed(render: Int, stage: String)
        case submit(render: Int, metalFX: Bool?, requestsPresentation: Bool)
        case scheduled(render: Int)
        case gpu(render: Int, start: Double, end: Double, completed: Bool)
        case present(render: Int, displayedAt: Double)
    }

    private struct Record: Encodable {
        let id: Int
        let at: Double
        let event: Event
    }

    public static let shared: PlaybackFrameTrace? = {
#if FRAMESCRUB_NO_DIAGNOSTICS
        return nil
#else
        guard let path = ProcessInfo.processInfo.environment["FRAMESCRUB_FRAME_TRACE"],
              path.hasPrefix("/") else { return nil }
        return PlaybackFrameTrace(destination: URL(fileURLWithPath: path))
#endif
    }()

    private let destination: URL
    private let capacity: Int
    private let lock = NSLock()
    private let writer = DispatchQueue(label: "framescrub.frame-trace", qos: .utility)
    private var records: [Record] = []
    private var dropped = 0
    private var sealed = false

    // At 60 Hz a drawn refresh uses about ten records, plus about 100 audio samples/s.
    // This holds a 90-second 6K capture with room for redraws, while remaining bounded at higher rates.
    init(destination: URL, capacity: Int = 120_000) {
        self.destination = destination
        self.capacity = capacity
        records.reserveCapacity(capacity)
    }

    @discardableResult
    public func record(_ event: Event, at time: Double = CACurrentMediaTime()) -> Int? {
        lock.withLock {
            guard !sealed else { return nil }
            guard records.count < capacity else {
                dropped += 1
                return nil
            }
            let id = records.count
            records.append(Record(id: id, at: time, event: event))
            return id
        }
    }

    public func flush(completion: @escaping @Sendable () -> Void) {
        writer.async { [self] in
            defer { completion() }
            struct Report: Encodable {
                let schema = 1
                let dropped: Int
                let records: [Record]
            }
            let report = lock.withLock {
                sealed = true
                return Report(dropped: dropped, records: records)
            }
            do {
                let data = try JSONEncoder().encode(report)
                try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: destination, options: .atomic)
            } catch {
                NSLog("Playback frame trace: cannot write report: %@", error.localizedDescription)
            }
        }
    }
}
