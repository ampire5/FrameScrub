import AppKit
import FrameScrubCore
import SwiftUI

/// Drives the production sheet against the nominal and exact summaries of a marked fixture.
@MainActor enum ClipSheetBench {
    static func run() -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        Task { @MainActor in
            let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 660, height: 500),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.makeKeyAndOrderFront(nil)
            app.activate(ignoringOtherApps: true)

            var config = Config()
            config.autoplay = false
            let core = PlayerCore(config: config, enableAudio: false)
            let fixture = URL(fileURLWithPath: "Tests/Fixtures/h264_cfr_gop250.mp4")
            try! core.open(fixture)
            for (start, end) in [(10, 20), (300, 350)] {
                core.seek(toFrame: start)
                core.perform(.markIn)
                core.seek(toFrame: end)
                core.perform(.markOut)
            }
            let initial = core.clipSummary()!
            precondition(initial.segments == 2 && initial.joinedSeconds == nil && initial.invertedSeconds == nil)
            let choice = ClipSheetView.Choice(summary: initial, selected: .inverted)
            precondition(choice.mode == .separate)
            var saves: [ClipMode] = []
            var cancels = 0
            @MainActor func present() -> NSWindow {
                let view = ClipSheetView(choice: choice, onSave: { mode in
                    saves.append(mode)
                    if let sheet = window.attachedSheet { window.endSheet(sheet) }
                }, onCancel: {
                    cancels += 1
                    if let sheet = window.attachedSheet { window.endSheet(sheet) }
                })
                let panel = NSWindow(contentViewController: NSHostingController(rootView: view))
                panel.styleMask = [.titled]
                window.beginSheet(panel)
                return panel
            }
            let sheet = present()
            core.onIndexReady = { _ in choice.update(core.clipSummary()!) }
            await until("exact index") { choice.available(.inverted) }
            await until("present first sheet") { window.attachedSheet === sheet && sheet.isVisible }
            precondition(choice.mode == .separate && choice.summary == core.clipSummary())

            @MainActor func key(_ characters: String, code: UInt16, in panel: NSWindow) async {
                let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: panel.windowNumber, context: nil, characters: characters,
                                             charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
                if !panel.performKeyEquivalent(with: event) { panel.sendEvent(event) }
                try? await Task.sleep(for: .milliseconds(60))
            }
            await key("2", code: 19, in: sheet)
            precondition(choice.mode == .joined && saves.isEmpty && window.attachedSheet === sheet, "2 selects Joined")
            await key("3", code: 20, in: sheet)
            precondition(choice.mode == .inverted && saves.isEmpty, "3 selects Inverted")
            await key("1", code: 18, in: sheet)
            precondition(choice.mode == .separate && saves.isEmpty, "1 selects Separate")
            await key("\u{f701}", code: 125, in: sheet)
            precondition(choice.mode == .joined && saves.isEmpty, "Down selects Joined")
            await key("\u{f700}", code: 126, in: sheet)
            precondition(choice.mode == .separate && saves.isEmpty, "Up selects Separate")
            await key("3", code: 20, in: sheet)
            await key("\r", code: 36, in: sheet)
            await until("dismiss sheet") { window.attachedSheet == nil }
            precondition(saves == [.inverted] && cancels == 0, "Return saves the selected mode once")

            let next = present()
            await until("present second sheet") { window.attachedSheet === next && next.isVisible }
            await key("2", code: 19, in: next)
            await key("\u{1b}", code: 53, in: next)
            await until("dismiss sheet") { window.attachedSheet == nil }
            precondition(saves == [.inverted] && cancels == 1, "Escape cancels the second sheet")
            core.onIndexReady = nil
            core.close()
            window.orderOut(nil)
            print("clip-sheet: exact summary, selection, Return and Escape passed")
            exit(EXIT_SUCCESS)
        }
        app.run()
        exit(EXIT_FAILURE)
    }

    private static func until(_ operation: String, _ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(condition(), "Timed out waiting to complete: \(operation)")
    }
}
