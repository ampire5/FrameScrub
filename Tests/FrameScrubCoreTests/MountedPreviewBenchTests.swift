import Foundation
import Testing
@testable import FrameScrubCore

/// Opt-in benchmark. Supply a UTF-8 list of video paths, one per mounted share.
struct MountedPreviewBenchTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["FRAMESCRUB_SMB_BENCH_LIST"] != nil))
    @MainActor func coldHoverAcrossMountedShares() async throws {
        let list = try #require(ProcessInfo.processInfo.environment["FRAMESCRUB_SMB_BENCH_LIST"])
        let paths = try String(contentsOfFile: list, encoding: .utf8).split(separator: "\n")
        for (i, path) in paths.enumerated() {
            let url = URL(filePath: String(path))
            for (round, mode) in [NetworkMode.yes, .auto, .auto, .yes].enumerated() {
                var config = Config()
                config.networkMode = mode
                let player = PlayerCore(config: config, enableAudio: false)
                let prepare = player.preparation(for: url)
                let session = try await Task.detached { try prepare() }.value
                defer { session.discard() }
                let source = session.source
                let cache = try #require(session.readCache)
                let provider = PreviewProvider(url: url, index: source.approximateIndex(),
                                               rotationClockwise: source.rotationClockwise, widthPixels: 160,
                                               readCache: cache, policy: session.policy)
                defer { provider.stop() }
                var delivered = 0
                provider.onImage = { _ in delivered += 1 }
                var latencies: [Double] = []
                var intervals: [Double] = []
                for j in 0..<24 {
                    // Shift each pass into untouched regions and alternate distant positions.
                    let fraction = Double((j * 17 % 24) * 4 + round + 1) / 98
                    intervals.append(cache.previewInterval(fallback: session.policy.previewSettle))
                    let start = ProcessInfo.processInfo.systemUptime
                    provider.request(seconds: fraction * source.durationSeconds)
                    try #require(await eventually(timeout: 10) { delivered > j })
                    latencies.append(1000 * (ProcessInfo.processInfo.systemUptime - start))
                }
                print("mounted-preview share=\(i + 1) mode=\(mode.rawValue) " +
                      "p50_ms=\(Int(latencies.sorted()[11])) p95_ms=\(Int(latencies.sorted()[22])) " +
                      "accelerated=\(intervals.filter { $0 < 0.25 }.count)/24")
            }
        }
    }
}
