import AppKit
import FrameScrubCore

StartupTrace.mark("main")

#if !FRAMESCRUB_NO_DIAGNOSTICS
MainActor.assumeIsolated { ExperimentalToolsPlugin.launchIfRequested(CommandLine.arguments) }
#endif

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
#if !FRAMESCRUB_NO_DIAGNOSTICS
if CommandLine.arguments.contains("--bench-close-window") { MainActor.assumeIsolated { WindowCloseBench.install() } }
#endif
app.run()
