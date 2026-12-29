import AppKit
import FrameScrubCore

@MainActor protocol MarkEditing: AnyObject {
    var isEditingControllerEditing: Bool { get }
    func perform(_ command: Command)
    func undo()
    func redo()
    func beginTimelineDrag(_ handle: MarkEdgeHandle) -> Bool
    func moveTimelineDrag(seconds: Double)
    func finishTimelineDrag(commit: Bool)
    func scrubMouse(_ edge: MarkEdge, by frames: Int, button: MouseButton, fresh: Bool)
    func releaseMouseButton(_ button: MouseButton)
    func scrubEditingController(_ edge: MarkEdge, by frames: Int)
    func finishEditingControllerEdit(commit: Bool)
    func cancel(suppressingMouse: Bool)
    func resetMouse()
}

@MainActor protocol MarkEditingHost: AnyObject {
    var core: PlayerCore { get }
    var seekBar: SeekBarView { get }
    var canDragTimelineMarks: Bool { get }
    func prepareMarkPositionChange()
    func cancelDeviceInputForMarkEdit()
}

@MainActor enum MarkEditingRegistration {
#if FRAMESCRUB_NO_MARK_EDITING
    static let make: ((any MarkEditingHost) -> any MarkEditing)? = nil
#else
    static let make: ((any MarkEditingHost) -> any MarkEditing)? = { MarkEditingPlugin(host: $0) }
#endif
}
