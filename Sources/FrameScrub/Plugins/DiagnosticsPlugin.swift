import AppKit
import FrameScrubCore

/// One process-wide capture. It follows window presentation at launch and
/// user-state persistence at shutdown, including trace-only sessions.
@MainActor final class DiagnosticsPlugin {
    static let shared: DiagnosticsPlugin? = PlaybackDiagnostics.enabled || PlaybackFrameTrace.shared != nil
        ? DiagnosticsPlugin() : nil

    private var termination: DispatchWorkItem?

    func begin(window: NSWindow?) {
        let environment = ProcessInfo.processInfo.environment
        if let seconds = environment["FRAMESCRUB_DIAGNOSTIC_SECONDS"].flatMap(Double.init),
           seconds.isFinite, seconds >= 5, seconds <= 3600 {
            let work = DispatchWorkItem {
                // Async persistence needs the main executor during nested AppKit termination.
                RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { NSApp.terminate(nil) } }
            }
            termination?.cancel()
            termination = work
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
        }
        if environment["FRAMESCRUB_DIAGNOSTIC_FOREGROUND"] == "1" {
            window?.makeKeyAndOrderFront(nil)
            window?.orderFrontRegardless()
        }
    }

    func finish() async {
        termination?.cancel()
        termination = nil
        if PlaybackDiagnostics.enabled {
            await withCheckedContinuation { continuation in
                PlaybackDiagnostics.shared.flush { continuation.resume() }
            }
        }
        if let trace = PlaybackFrameTrace.shared {
            await withCheckedContinuation { continuation in trace.flush { continuation.resume() } }
        }
    }
}
