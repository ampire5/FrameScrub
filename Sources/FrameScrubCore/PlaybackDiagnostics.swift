import Foundation
import QuartzCore

/// Bounded recent percentiles with lifetime counts. Quantiles use nearest rank.
public struct DiagnosticSamples: Sendable {
    public struct Summary: Codable, Sendable {
        public let count: Int, retained: Int, over20: Int
        public let p50: Double, p95: Double, max: Double, mean: Double
    }
    private let capacity: Int
    private var values: [Double] = []
    private var cursor = 0, count = 0, over20 = 0
    private var maximum = 0.0, sum = 0.0
    public init(capacity: Int = 2048) { self.capacity = max(1, capacity) }
    public mutating func add(_ value: Double) {
        guard value.isFinite, value >= 0 else { return }
        count += 1; sum += value; if value > 20 { over20 += 1 }; maximum = max(maximum, value)
        if values.count < capacity { values.append(value) }
        else { values[cursor] = value; cursor = (cursor + 1) % capacity }
    }
    public func summary() -> Summary {
        let sorted = values.sorted()
        func q(_ p: Double) -> Double { sorted.isEmpty ? 0 : sorted[max(0, Int(ceil(Double(sorted.count) * p)) - 1)] }
        return Summary(count: count, retained: values.count, over20: over20, p50: q(0.5), p95: q(0.95), max: maximum, mean: count > 0 ? sum / Double(count) : 0)
    }
}

/// Main-thread presentation accounting: redraws, stale callbacks and a new file are distinct from new frames.
public struct PresentationLedger: Sendable {
    public struct Ticket: Sendable {
        fileprivate let epoch: UUID, serial: Int, playbackPeriod: Int
        public let arrivedAt: Double, playing: Bool
    }
    private var epoch = UUID(), serial = 0, lastSubmitted = 0, lastPresented = 0
    private var pending: Int?
    private var playbackPeriod = 0
    public private(set) var replacedBeforeSubmission = 0, submitted = 0, presented = 0
    public init() {}
    public mutating func arrive(at time: Double, playing: Bool) -> Ticket {
        if pending != nil { replacedBeforeSubmission += 1 }
        serial += 1; pending = serial
        return Ticket(epoch: epoch, serial: serial, playbackPeriod: playbackPeriod, arrivedAt: time, playing: playing)
    }
    public mutating func advancePlaybackPeriod() { playbackPeriod += 1 }
    public func isCurrentPlaybackPeriod(_ ticket: Ticket) -> Bool {
        ticket.epoch == epoch && ticket.playbackPeriod == playbackPeriod
    }
    public mutating func submit(_ ticket: Ticket) {
        guard ticket.epoch == epoch else { return }
        if pending == ticket.serial { pending = nil }
        if ticket.serial > lastSubmitted { lastSubmitted = ticket.serial; submitted += 1 }
    }
    /// First physical presentation of this ticket; milliseconds since delivery to the view.
    public mutating func present(_ ticket: Ticket, at time: Double) -> Double? {
        guard ticket.epoch == epoch, ticket.serial > lastPresented, time >= ticket.arrivedAt else { return nil }
        lastPresented = ticket.serial; presented += 1
        return (time - ticket.arrivedAt) * 1000
    }
    public mutating func reset() { self = Self() }
}

protocol DiagnosticRecording: Sendable {
    func record(_ metric: String, _ value: Double, group: String)
    func flush(completion: @escaping @Sendable () -> Void)
}

/// Stable instrumentation API. An ordinary launch needs no recorder, locks,
/// queues, sample storage or timers. Only generated labels belong in reports.
public final class PlaybackDiagnostics: Sendable {
    public static let shared = PlaybackDiagnostics(environment: ProcessInfo.processInfo.environment)
    public static var enabled: Bool { shared.recorder != nil }
    let recorder: (any DiagnosticRecording)?

    init(environment: [String: String]) {
#if FRAMESCRUB_NO_DIAGNOSTICS
        recorder = nil
#else
        recorder = environment["FRAMESCRUB_PIPELINE_REPORT"].flatMap { path in
            guard path.hasPrefix("/") else { return nil }
            return DiagnosticsRecorder(destination: URL(fileURLWithPath: path))
        }
#endif
    }

    public static func now() -> Double { CACurrentMediaTime() }

    public func record(_ metric: String, _ value: Double, group: String) {
        recorder?.record(metric, value, group: group)
    }

    public func flush(completion: @escaping @Sendable () -> Void = {}) {
        guard let recorder else { completion(); return }
        recorder.flush(completion: completion)
    }
}
