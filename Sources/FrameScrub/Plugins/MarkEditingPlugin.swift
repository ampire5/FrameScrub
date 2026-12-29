#if !FRAMESCRUB_NO_MARK_EDITING
import AppKit
import FrameScrubCore

/// Owns the editable timeline and device interactions. PlayerCore keeps the stored marks and their playback behavior.
@MainActor final class MarkEditingPlugin: MarkEditing {
    private unowned let host: any MarkEditingHost
    private var core: PlayerCore { host.core }
    private var seekBar: SeekBarView { host.seekBar }
    private var mouseOwner: MouseButton?
    private var suppressedButton: MouseButton?
    private(set) var isEditingControllerEditing = false
    private var referenceGeneration = 0

    private struct ReferenceRequest: Sendable {
        let frame: DecodedFrame
        let rotation: Int
        let generation: Int
    }
    private lazy var referenceWorker = LatestOnlyWorker<ReferenceRequest>(label: "framescrub.mark-reference", qos: .utility) { [weak self] request in
        guard let image = FrameImageRenderer().thumbnail(for: request.frame, rotationClockwise: request.rotation, width: 224)
        else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, referenceGeneration == request.generation else { return }
            seekBar.setMarkDragReference(image)
        }
    }

    init(host: any MarkEditingHost) { self.host = host }

    func perform(_ command: Command) { core.perform(command) }
    func undo() { core.undoMarks() }
    func redo() { core.redoMarks() }

    func beginTimelineDrag(_ handle: MarkEdgeHandle) -> Bool {
        guard host.canDragTimelineMarks else { return false }
        if isEditingControllerEditing { host.cancelDeviceInputForMarkEdit() }
        core.cancelEdgeDrag()
        suppressedButton = mouseOwner
        mouseOwner = nil
        host.prepareMarkPositionChange()
        guard core.beginMarkEdgeDrag(handle) else { return false }
        referenceGeneration += 1
        if let frame = core.cache.frame(handle.frame), let info = core.info {
            referenceWorker.submit(.init(frame: frame, rotation: info.rotationClockwise, generation: referenceGeneration))
        }
        return true
    }

    func moveTimelineDrag(seconds: Double) {
        guard let index = core.index else { return }
        core.moveMarkEdge(toFrame: index.frameNumber(forSeconds: seconds))
    }

    func finishTimelineDrag(commit: Bool) {
        referenceGeneration += 1
        if commit { core.endEdgeDrag() } else { core.cancelEdgeDrag() }
    }

    func scrubMouse(_ edge: MarkEdge, by frames: Int, button: MouseButton, fresh: Bool) {
        if isEditingControllerEditing { host.cancelDeviceInputForMarkEdit() }
        guard button != suppressedButton else { return }
        seekBar.cancelMarkDrag()
        host.prepareMarkPositionChange()
        core.inputIsFresh = fresh
        if core.edgeDrag != nil, mouseOwner != button { core.endEdgeDrag() }
        mouseOwner = button
        core.scrubEdge(edge, by: frames)
    }

    func releaseMouseButton(_ button: MouseButton) {
        if suppressedButton == button { suppressedButton = nil }
        guard mouseOwner == button else { return }
        mouseOwner = nil
        core.inputIsFresh = true
        core.endEdgeDrag()
    }

    func scrubEditingController(_ edge: MarkEdge, by frames: Int) {
        seekBar.cancelMarkDrag()
        if !isEditingControllerEditing {
            core.cancelEdgeDrag()
            resetMouse()
            isEditingControllerEditing = true
        }
        host.prepareMarkPositionChange()
        core.inputIsFresh = true
        core.scrubEdge(edge, by: frames)
    }

    func finishEditingControllerEdit(commit: Bool) {
        guard isEditingControllerEditing else { return }
        isEditingControllerEditing = false
        if commit { core.endEdgeDrag() } else { core.cancelEdgeDrag() }
    }

    func cancel(suppressingMouse: Bool) {
        if suppressingMouse { suppressedButton = mouseOwner }
        seekBar.cancelMarkDrag()
        finishEditingControllerEdit(commit: false)
        core.cancelEdgeDrag()
        mouseOwner = nil
    }

    func resetMouse() {
        mouseOwner = nil
        suppressedButton = nil
    }
}
#endif
