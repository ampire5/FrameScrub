import AppKit

/// Instrumentation belongs to one window. The player never shares counters across runs.
@MainActor
final class WindowBenchState {
    var virtualCutBenchBoundary: Double?
    var cutBenchOutsideFrames = 0
    var cutBenchDecodedSpans = Set<Int>()
    var cutBenchEarlyPosters = Set<Int>()
    var cutBenchLandingHits = 0
    var isVirtualCutBench = false
    var onBenchFrameCopy: ((Data, Int) -> Void)?
    var cutBenchRequest = 0
    var cutBenchPresented = 0
    var cutBenchStarted = 0.0
    var cutBenchOpenStarts = 0
    var cutBenchSuperseded = 0
    var cutBenchWarmStarts = 0
    var cutBenchWarmReused = 0
#if DEBUG
    var benchRecentURLs: [URL] = []
    var benchRecentPicture: ((String, CGImage) -> Void)?
    var benchPreviewCallback: ((Double) -> Void)?
    var benchPreviewReady: ((Double) -> Void)?
    // The simulated cursor bench supplies a foreground window, position and button state. View hit testing and
    // window event dispatch still run against the actual player. The physical bench leaves this nil.
    var benchPointer: (point: NSPoint, buttons: Int)?
    var benchDidHideViewingCursor: (() -> Void)?
    var onBenchSequentialScrubPresented: ((Int) -> Void)?
#endif
}
