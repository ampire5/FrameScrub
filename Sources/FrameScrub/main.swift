import AppKit
import FrameScrubCore

StartupTrace.mark("main")

#if DEBUG
if CommandLine.arguments.contains("--bench-plugin-startup") { MainActor.assumeIsolated { PluginStartupBench.run() } }
if CommandLine.arguments.contains("--verify-sequential-scrub-coordinator") {
    MainActor.assumeIsolated { SequentialScrubCoordinator.verify() }
    exit(EXIT_SUCCESS)
}
#endif

if CommandLine.arguments.contains("--bench-cache-scrub") { MainActor.assumeIsolated { CacheScrubBench.launch() } }

if CommandLine.arguments.contains("--verify-open-failure") { MainActor.assumeIsolated { OpenFailureBench.run() } }
if CommandLine.arguments.contains("--bench-clip-sheet") { MainActor.assumeIsolated { ClipSheetBench.run() } }
if CommandLine.arguments.contains("--verify-playlist-search") { MainActor.assumeIsolated { PlaylistSearchBench.run() } }
if CommandLine.arguments.contains("--bench-timeline") { MainActor.assumeIsolated { SeekBarBench.run() } }
if CommandLine.arguments.contains("--bench-transport-layout") { MainActor.assumeIsolated { TransportLayoutBench.run() } }
if CommandLine.arguments.contains("--bench-home-updates") { MainActor.assumeIsolated { HomeUpdatesBench.run() } }
if CommandLine.arguments.contains("--bench-highlights") {
    MainActor.assumeIsolated { PlayerWindowController.runHighlightsBench() }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
if CommandLine.arguments.contains("--bench-close-window") { MainActor.assumeIsolated { WindowCloseBench.install() } }
app.run()
