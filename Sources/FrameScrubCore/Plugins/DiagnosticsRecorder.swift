#if !FRAMESCRUB_NO_DIAGNOSTICS
import Foundation
import QuartzCore

/// Created only for an explicit pipeline report. The writer serializes snapshots
/// away from rendering, playback and the main actor.
final class DiagnosticsRecorder: DiagnosticRecording, @unchecked Sendable {
    private let destination: URL
    private let lock = NSLock()
    private let writer = DispatchQueue(label: "framescrub.diagnostics", qos: .utility)
    private var groups: [String: [String: DiagnosticSamples]] = [:]
    private var order: [String] = [], scheduled = false
    private let started = CACurrentMediaTime()
    init(destination: URL) { self.destination = destination }

    func record(_ metric: String, _ value: Double, group: String) {
        guard value.isFinite, value >= 0 else { return }
        let start = lock.withLock { () -> Bool in
            if groups[group] == nil {
                if order.count == 16 { groups.removeValue(forKey: order.removeFirst()) }
                order.append(group); groups[group] = [:]
            }
            // Instrumentation calls use a finite metric vocabulary; cap defensively as well.
            if groups[group]![metric] != nil || groups[group]!.count < 32 {
                groups[group]![metric, default: DiagnosticSamples()].add(value)
            }
            if scheduled { return false }; scheduled = true; return true
        }
        if start { writer.asyncAfter(deadline: .now() + 5) { [self] in writeSnapshot() } }
    }
    func flush(completion: @escaping @Sendable () -> Void = {}) {
        writer.async { [self] in writeSnapshot(); completion() }
    }
    private func writeSnapshot() {
        let snapshot = lock.withLock { () -> [String: [String: DiagnosticSamples]] in
            scheduled = false; return groups
        }
        let summaries = snapshot.mapValues { $0.mapValues { $0.summary() } }
        struct Report: Encodable {
            let schema = 1
            let elapsedSeconds: Double
            let percentileScope = "Most recent 2048 samples per metric; counts/max/over20 cover all samples in retained groups. Last 16 configuration groups."
            let groups: [String: [String: DiagnosticSamples.Summary]]
        }
        do {
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(Report(elapsedSeconds: CACurrentMediaTime() - started, groups: summaries))
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: destination, options: .atomic)
        } catch { NSLog("Playback diagnostics: cannot write report: %@", error.localizedDescription) }
    }
}
#endif
