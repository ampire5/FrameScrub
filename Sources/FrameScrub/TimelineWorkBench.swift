#if DEBUG
import Foundation
import FrameScrubCore

/// One measurement window on the real seek bar. The controller attaches it only during a benchmark phase.
@MainActor final class TimelineWorkBench {
    let startFrame: Int
    let startCPU = StartupTrace.threadCPU()
    let started = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
    var markMapping: [Double] = []
    var updateCPU: [Double] = []
    var cacheWait: [Double] = []
    var cacheHits: [Double] = []
    var cacheRebuilds: [Double] = []
    var surfacePaint: [Double] = []
    var picturePaint: [Double] = []
    var residentPeak = 0

    init(startFrame: Int) { self.startFrame = startFrame }

    func recordCache(wait: Double, work: Double, rebuilt: Bool, residentFrames: Int) {
        cacheWait.append(wait)
        if rebuilt { cacheRebuilds.append(work) } else { cacheHits.append(work) }
        residentPeak = max(residentPeak, residentFrames)
    }

    func lines(marks: Int, phase: String, visible: Bool, endFrame: Int) -> [String] {
        let cpu = StartupTrace.threadCPU() - startCPU
        let wall = Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - started) / 1e6
        let label = "marks=\(marks) phase=\(phase) timeline=\(visible ? "visible" : "hidden")"
        let summary = String(format: "%@ start=%d end=%d phase_wall_ms=%.2f main_cpu_ms=%.2f peak_resident_frames=%d peak_rss_mib=%d",
                             label, startFrame, endFrame, wall, cpu, residentPeak, WindowLifecycleBench.rssMiB())
        let series = [
            ("update_cpu", updateCPU), ("mark_mapping_cpu", markMapping),
            ("cache_wait_wall", cacheWait), ("cache_hit_wall", cacheHits), ("cache_rebuild_wall", cacheRebuilds),
            ("surface_paint_cpu", surfacePaint), ("picture_paint_cpu", picturePaint),
        ]
        return [summary] + series.map { metric, values in
            let sorted = values.sorted()
            func percentile(_ fraction: Double) -> Double {
                guard !sorted.isEmpty else { return 0 }
                return sorted[Int(ceil(Double(sorted.count) * fraction)) - 1]
            }
            return String(format: "%@ %@ n=%d p95_ms=%.4f p99_ms=%.4f",
                          label, metric, sorted.count, percentile(0.95), percentile(0.99))
        }
    }
}
#endif
