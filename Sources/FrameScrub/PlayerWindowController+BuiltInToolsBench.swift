import AppKit
import FrameScrubCore

extension PlayerWindowController {
    func verifyBuiltInTools(in window: NSWindow, config initialConfig: Config) async {
        var config = initialConfig
        config.exportTools = false
        config.markEditing = false
        applyConfig(config)
        precondition(!hasActiveExportTools && !hasActiveMarkEditing && core.clipQueue == nil)
        runInput(.exportRange, from: .menu)
        runInput(.saveClip, from: .menu)
        runInput(.markIn, from: .menu)
        precondition(!hasActiveExportTools && !hasActiveMarkEditing && core.marks.isEmpty)
        core.seek(toFrame: 3)
        runInput(.abLoop, from: .menu)
        core.seek(toFrame: 7)
        runInput(.abLoop, from: .menu)
        precondition(core.loopA == 3 && core.loopB == 7)
        runInput(.abLoop, from: .menu)

        config.markEditing = true
        applyConfig(config)
#if FRAMESCRUB_NO_MARK_EDITING
        precondition(!isPluginCommandAvailable(.markIn))
#else
        precondition(!hasActiveMarkEditing)
        core.seek(toFrame: 10)
        runInput(.markIn, from: .menu)
        core.seek(toFrame: 20)
        runInput(.markOut, from: .menu)
        precondition(hasActiveMarkEditing && !hasActiveExportTools && core.clipQueue == nil)
        let saved = core.marks
        precondition(saved.segments == [CutSegment(start: 10, end: 20)])

        let handle = MarkEdgeHandle.segment(frame: 10, edge: .start)
        precondition(seekBar.onMarkDragBegin?(handle) == true)
        seekBar.onMarkDragMove?(core.index!.seconds(forFrame: 8))
        precondition(core.marks != saved && core.edgeDrag != nil)
        config.markEditing = false
        applyConfig(config)
        precondition(core.marks == saved && core.edgeDrag == nil && !hasActiveMarkEditing)
        precondition(seekBar.onMarkDragBegin == nil && !core.canUndoMarks)
        core.seek(toFrame: 0)
        runInput(.markNext, from: .menu)
        precondition(core.position == 10)
        runInput(.playMarks, from: .menu)
        precondition(core.playMarksOnly)
        runInput(.playMarks, from: .menu)
        runInput(.markClear, from: .menu)
        precondition(core.marks == saved)
        core.seek(toFrame: 10)
        perform([.scrubEdge(.start, frames: 2)], from: .menu, fresh: true)
        precondition(core.position == 12 && core.marks == saved && !hasActiveMarkEditing)
        config.markEditing = true
        applyConfig(config)
        precondition(!hasActiveMarkEditing && core.canUndoMarks)
        config.markEditing = false
        applyConfig(config)
#endif

        config.exportTools = true
        applyConfig(config)
#if FRAMESCRUB_NO_EXPORT_TOOLS
        precondition(!isPluginCommandAvailable(.exportRange))
#else
        precondition(!hasActiveExportTools)
        runInput(.exportRange, from: .menu)
        precondition(hasActiveExportTools && exportPromptFrame != nil && core.clipQueue == nil)
        config.exportTools = false
        applyConfig(config)
        precondition(!hasActiveExportTools && !hasActiveMarkEditing && exportPromptFrame == nil)

        config.exportTools = true
        applyConfig(config)
        runInput(.abLoop, from: .menu)
        core.seek(toFrame: 25)
        runInput(.abLoop, from: .menu)
        runInput(.exportRange, from: .menu)
        precondition(hasActiveExportTools && window.attachedSheet != nil)
        config.exportTools = false
        applyConfig(config)
        let deadline = ContinuousClock.now + .seconds(2)
        while window.attachedSheet != nil, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        precondition(!hasActiveExportTools && window.attachedSheet == nil && !core.isExporting)
#endif
    }
}
