import AppKit
import FrameScrubCore

/// One reversible visit. The original frame belongs to the player and is retained only for this visit.
@MainActor
final class HighlightsSession {
    let source: MediaFileIdentity
    let picture: DecodedFrame
    let seconds: Double
    let transport: PlayerCore.ReviewTransport
    weak var responder: NSResponder?
    var review: Review?
    var gridMotionPaused = false
    var previousCameraMode: CameraDecisionPolicy.Mode?

    final class Review {
        let plan: HighlightPlan
        let range: Range<Double>
        var playback: VirtualCutPlayback
        var presentation: HighlightsControls.Presentation
        var finished = false
        var lastPictureTime: Double
        var conveyor: ConveyorState?

        init(plan: HighlightPlan, range: Range<Double>, presentation: HighlightsControls.Presentation) {
            self.plan = plan
            self.range = range
            self.presentation = presentation
            playback = VirtualCutPlayback(timeline: plan.timeline)
            lastPictureTime = plan.spans[0].start
        }
    }

    init(source: MediaFileIdentity, picture: DecodedFrame, seconds: Double,
         transport: PlayerCore.ReviewTransport, responder: NSResponder?) {
        self.source = source
        self.picture = picture
        self.seconds = seconds
        self.transport = transport
        self.responder = responder
    }
}
