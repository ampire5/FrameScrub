import AppKit
import FrameScrubCore

/// A visit and a pending return to the original player are mutually exclusive.
/// Only the current visit may request a program frame.
@MainActor final class ReviewCoordinator {
    typealias Landing = (frame: Int, plays: Bool)
    typealias Move = (request: VirtualCutPlayback.Request, frame: Int)
    private enum Phase {
        case idle
        case visiting(HighlightsSession)
        case returning(Landing)
    }
    private var phase: Phase = .idle

    var visit: HighlightsSession? {
        if case .visiting(let session) = phase { return session }
        return nil
    }
    var landing: Landing? {
        if case .returning(let target) = phase { return target }
        return nil
    }
    private(set) var move: Move?

    func begin(_ session: HighlightsSession) {
        guard case .idle = phase else { return }
        phase = .visiting(session)
    }

    func awaitPicture(_ request: VirtualCutPlayback.Request, frame: Int) {
        guard visit?.review?.playback.pending == request else { return }
        move = (request, frame)
    }

    func cancelMove() { move = nil }

    func returnToPlayer(frame: Int, plays: Bool) {
        move = nil
        phase = .returning((frame, plays))
    }

    func reset() {
        move = nil
        phase = .idle
    }

    // Mounted views survive navigation. Only a visible browser can request work.
    var grid: LivingGridView?
    var mosaic: CameraMosaicView?
    var atlas: SceneAtlasView?
    var conveyor: ConveyorView?
    var browsing: Bool { grid?.isHidden == false || mosaic?.isHidden == false || atlas?.isHidden == false }

    func refreshBrowser(visible: Bool, switchingCamera: Bool) {
        if let atlas, !atlas.isHidden {
            atlas.setWorkAllowed(visible)
            if visible { atlas.resumeWorkIfNeeded() }
        } else if let mosaic, !mosaic.isHidden {
            mosaic.setWorkAllowed(visible && !switchingCamera)
        } else if let grid, !grid.isHidden {
            let allowed = visible && visit?.gridMotionPaused != true
            grid.setWorkAllowed(allowed)
            if allowed { grid.resumeWorkIfNeeded() }
        }
    }

    func resignFocus() {
        refreshBrowser(visible: false, switchingCamera: false)
        conveyor?.setWorkAllowed(false)
    }
}
