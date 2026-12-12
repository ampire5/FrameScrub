#if !FRAMESCRUB_NO_DIAGNOSTICS
import AppKit

/// Explicit command-line experiments only. Keep the production launch path
/// independent of individual bench entry points.
@MainActor enum ExperimentalToolsPlugin {
    static func launchIfRequested(_ arguments: [String]) {
        guard arguments.contains(where: { $0.hasPrefix("--bench-") || $0.hasPrefix("--verify-") }) else { return }
#if DEBUG
        if arguments.contains("--bench-plugin-startup") { PluginStartupBench.run() }
        if arguments.contains("--verify-sequential-scrub-coordinator") {
            SequentialScrubCoordinator.verify()
            exit(EXIT_SUCCESS)
        }
#endif

        if arguments.contains("--bench-cache-scrub") { CacheScrubBench.launch() }

        if arguments.contains("--verify-open-failure") { OpenFailureBench.run() }
        if arguments.contains("--bench-clip-sheet") { ClipSheetBench.run() }
        if arguments.contains("--verify-playlist-search") { PlaylistSearchBench.run() }
        if arguments.contains("--bench-timeline") { SeekBarBench.run() }
        if arguments.contains("--bench-transport-layout") { TransportLayoutBench.run() }
        if arguments.contains("--bench-home-updates") { HomeUpdatesBench.run() }
        if arguments.contains("--bench-highlights") {
            PlayerWindowController.runHighlightsBench()
        }
    }

    static func didOpen(_ controller: PlayerWindowController) {
        if CommandLine.arguments.contains("--bench-virtual-cut"),
           let card = ProcessInfo.processInfo.environment["FRAMESCRUB_VIRTUAL_CUT_BENCH_CARD"] {
            controller.runVirtualCutBench(card: card)
        }
        if CommandLine.arguments.contains("--bench-key-help") {
            RunLoop.main.perform { MainActor.assumeIsolated { controller.runShortcutHelpBench() } }
        }
    }
}
#endif
