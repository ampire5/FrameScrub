import AppKit
import GameController

/// Parks and hides the cursor while Game Controller delivers unaccelerated mouse movement.
@MainActor
final class MouseMotionInput {
    private var inputs: [GCMouseInput] = []
    private var observers: [NSObjectProtocol] = []
    private var generation = 0
    private var onMove: ((Double, Double) -> Void)?
    private var onDisconnect: (() -> Void)?

    var isActive: Bool { onMove != nil }

    func start(onMove: @escaping (Double, Double) -> Void, onDisconnect: @escaping () -> Void) -> Bool {
        let mice = GCMouse.mice().compactMap(\.mouseInput)
        guard !mice.isEmpty, CGAssociateMouseAndMouseCursorPosition(0) == .success else { return false }
        NSCursor.hide()
        self.onMove = onMove
        self.onDisconnect = onDisconnect
        updateInputs(mice)
        let center = NotificationCenter.default
        for name in [Notification.Name.GCMouseDidConnect, .GCMouseDidDisconnect] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.devicesChanged() }
            })
        }
        return true
    }

    func stop() {
        guard isActive else { return }
        onMove = nil
        onDisconnect = nil
        updateInputs([])
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        CGAssociateMouseAndMouseCursorPosition(1)
        NSCursor.unhide()
    }

    private func devicesChanged() {
        let mice = GCMouse.mice().compactMap(\.mouseInput)
        if mice.isEmpty {
            let notify = onDisconnect
            stop()
            notify?()
        } else {
            updateInputs(mice)
        }
    }

    private func updateInputs(_ mice: [GCMouseInput]) {
        generation += 1
        let generation = generation
        for input in inputs { input.mouseMovedHandler = nil }
        inputs = mice
        for input in inputs {
            input.mouseMovedHandler = { [weak self] _, dx, _ in
                guard dx.isFinite, dx != 0 else { return }
                let time = ProcessInfo.processInfo.systemUptime
                MainActor.assumeIsolated {
                    guard let self, self.generation == generation else { return }
                    self.onMove?(Double(dx), time)
                }
            }
        }
    }
}
