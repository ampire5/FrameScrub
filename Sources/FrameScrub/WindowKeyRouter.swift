import AppKit
import FrameScrubCore
import SettingsKit

/// One monitor and one key state for the window, including keys forwarded by a plugin.
@MainActor final class WindowKeyRouter {
    var onFlags: ((NSEvent) -> Void)?
    var onRelease: ((NSEvent) -> Void)?
    private var monitor: Any?
    private var routing = PlayerKeyRouting()
    private var endSpeed: (() -> Void)?

    func install(in window: NSWindow, video: VideoView, handleWindow: @escaping (NSEvent) -> Bool,
                 handleVideo: @escaping (NSEvent) -> Void, endSpeed: @escaping () -> Void) {
        stop()
        self.endSpeed = endSpeed
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self, weak window] event in
            guard let self, let window, event.window === window else { return event }
            if event.type == .flagsChanged { onFlags?(event); return event }
            if event.type == .keyUp {
                onRelease?(event)
                release(event)
                return event
            }
            return handleWindow(event) ? nil : event
        }
        video.onKeyDown = handleVideo
        video.onKeyUp = { [weak self] in self?.release($0) }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        cancelKeyboardHold(resigningWindow: true)
        endEditingControllerHold()
        endSpeed = nil
        routing = PlayerKeyRouting()
    }

    func release(_ event: NSEvent) {
        if routing.release(event.keyCode) { endSpeed?() }
    }

    func cancelKeyboardHold(resigningWindow: Bool = false) {
        if routing.cancelKeyboardHold(resigningWindow: resigningWindow) { endSpeed?() }
    }

    func beginEditingControllerHold() -> Bool { routing.beginEditingControllerHold() }
    func endEditingControllerHold() {
        if routing.endEditingControllerHold() { endSpeed?() }
    }

    func command(for event: NSEvent, map: InputMap) -> Command? {
        let chord = KeyChord.fromKeyEvent(keyCode: event.keyCode, characters: KeyboardLayout.characters(for: event),
                                         modifiers: Modifiers(event.modifierFlags))
        return chord.flatMap { map.command(for: $0) }
    }

    func action(for event: NSEvent, command: Command, stillDown: Bool, home: Bool) -> PlayerKeyRouting.Action {
        routing.press(command, key: event.keyCode, repeating: event.isARepeat, stillDown: stillDown, home: home)
    }

    /// nil continues through the player. A false result hands the key to the help search field.
    func handleHelp(_ event: NSEvent, help: CheatSheetView, close: () -> Void) -> Bool? {
        if event.isARepeat, routing.suppressesRepeat(of: event.keyCode) { return true }
        guard help.isOpen else { return nil }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if modifiers.isEmpty {
            switch event.keyCode {
            case 53:
                routing.changedHelp(with: event.keyCode)
                close()
                return true
            case 116, 121:
                help.scrollPage(down: event.keyCode == 121)
                return true
            default: break
            }
        }
        if modifiers == .command, KeyboardLayout.characters(for: event)?.lowercased() == "f" {
            help.focusSearch()
            return true
        }
        return false
    }

    func handleControls(_ event: NSEvent, in window: NSWindow, video: VideoView, seekBar: SeekBarView,
                        map: InputMap, reveal: () -> Void, forward: () -> Void) -> Bool {
        guard window.attachedSheet == nil, let responder = window.firstResponder as? NSView else { return false }
        let inControls = seekBar.containsKeyboardFocus(responder)
        guard responder === video || inControls else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if event.keyCode == 48, modifiers.isEmpty || modifiers == .shift, command(for: event, map: map) == nil {
            reveal()
            let next = seekBar.nextKeyboardControl(after: responder, reverse: modifiers == .shift)
            window.makeFirstResponder(next ?? video)
            return true
        }
        guard inControls else { return false }
        if modifiers.isEmpty, event.keyCode == 53 {
            window.makeFirstResponder(video)
            return true
        }
        if modifiers.isEmpty, seekBar.handleKeyboardControl(event, responder: responder) { return true }
        guard let command = command(for: event, map: map),
              !modifiers.contains(.command) || command.isVRCommand || command == .zoomReset else { return false }
        forward()
        return true
    }
}
