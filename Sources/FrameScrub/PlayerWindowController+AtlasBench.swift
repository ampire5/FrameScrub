import AppKit
import FrameScrubCore

extension PlayerWindowController {
    func measureSceneAtlas(window: NSWindow) async {
        @MainActor func press(_ code: UInt16, _ characters: String) {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) else { exit(EXIT_FAILURE) }
            window.sendEvent(event)
        }
        focusVideo()
        var original: SceneAtlasView?
        for round in 1...3 {
            let start = HighlightsBench.now
            let cpu = StartupTrace.threadCPU()
            pressHighlightsShortcut("A", keyCode: 0, in: window)
            window.contentView?.layoutSubtreeIfNeeded()
            let openCPU = StartupTrace.threadCPU() - cpu
            guard let atlas = sceneAtlas else { HighlightsBench.require(false, "atlas did not open"); return }
            if let original { HighlightsBench.require(original === atlas, "atlas rebuilt") }
            original = atlas
            let first = await HighlightsBench.wait(12) { atlas.sampleCount > 0 }
            HighlightsBench.require(first, atlas.benchState)
            let firstMS = (HighlightsBench.now - start) * 1000
            let loaded = await HighlightsBench.wait(15) { !atlas.loading }
            HighlightsBench.require(loaded && atlas.sampleCount <= SceneAtlas.batchSize, atlas.benchState)
            print(String(format: "atlas round=%d open_cpu_ms=%.3f first_ms=%.1f batch_ms=%.1f ",
                         round, openCPU, firstMS, (HighlightsBench.now - start) * 1000) + atlas.benchState)
            if round == 1 {
                await HighlightsBench.screenshot("scene-atlas", window: window)
                atlas.sampleMore()
                atlas.setWorkAllowed(false)
                let held = atlas.sampleCount
                try? await Task.sleep(for: .milliseconds(100))
                HighlightsBench.require(atlas.sampleCount == held, "atlas changed while suspended")
                atlas.setWorkAllowed(true)
                let expanded = await HighlightsBench.wait(15) { !atlas.loading }
                HighlightsBench.require(expanded && atlas.sampleCount <= 2 * SceneAtlas.batchSize, atlas.benchState)
                print("expanded " + atlas.benchState)
                let size = window.contentRect(forFrameRect: window.frame).size
                window.setContentSize(NSSize(width: 520, height: 380))
                window.contentView?.layoutSubtreeIfNeeded()
                await HighlightsBench.screenshot("scene-atlas-small", window: window)
                window.setContentSize(size)
                window.contentView?.layoutSubtreeIfNeeded()
            }
            if round == 2 { press(124, "\u{F703}") }
            let drill = StartupTrace.threadCPU()
            press(36, "\r")
            window.contentView?.layoutSubtreeIfNeeded()
            let drillCPU = StartupTrace.threadCPU() - drill
            if round == 2 { HighlightsBench.require(atlas.activeGroup == min(1, atlas.groupCount - 1), "atlas keyboard navigation") }
            guard let sample = atlas.selectedSample else { HighlightsBench.require(false, atlas.benchState); return }
            if round == 1 { await HighlightsBench.screenshot("scene-atlas-group", window: window) }
            if round == 3 {
                press(36, "\r")
                let landed = await HighlightsBench.wait(12) {
                    self.sceneAtlas == nil && self.highlightsLanding == nil && self.highlights == nil && self.lastFrame?.pts == sample.pts
                }
                HighlightsBench.require(landed, "atlas did not land on the pictured PTS")
                print(String(format: "atlas drill_cpu_ms=%.3f", drillCPU))
            } else {
                let back = StartupTrace.threadCPU()
                press(53, "\u{1B}")
                window.contentView?.layoutSubtreeIfNeeded()
                print(String(format: "atlas drill_cpu_ms=%.3f back_cpu_ms=%.3f", drillCPU, StartupTrace.threadCPU() - back))
                HighlightsBench.require(atlas.activeGroup == nil, "atlas back")
                press(53, "\u{1B}")
                let closed = await HighlightsBench.wait { self.highlightsLanding == nil && self.highlights == nil }
                HighlightsBench.require(closed && sceneAtlas == nil, "atlas cancel")
            }
            HighlightsBench.require(atlas.retainedBytes == 0, "atlas retained frames")
        }
    }
}
