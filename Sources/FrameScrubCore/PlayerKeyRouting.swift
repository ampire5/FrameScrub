/// A window gets the same release through the event monitor, the video and sometimes
/// a plugin. Only the device which began a temporary speed change may end it.
public struct PlayerKeyRouting: Sendable {
    public enum Action: Equatable, Sendable {
        case ignore
        case beginSpeedHold
        case dispatch(Command, fresh: Bool)
    }

    private enum Hold: Equatable, Sendable { case keyboard(UInt16), editingController }
    private var hold: Hold?
    private var helpTransition: UInt16?

    public init() {}

    /// Plugin replies may arrive after key-up. Discrete commands still count, holds do not.
    public mutating func press(_ command: Command, key: UInt16, repeating: Bool,
                               stillDown: Bool, home: Bool) -> Action {
        guard !repeating || command.repeatsWhenHeld else { return .ignore }
        if command == .holdSpeed {
            guard hold == nil, stillDown, !home else { return .ignore }
            hold = .keyboard(key)
            return .beginSpeedHold
        }
        if command == .showKeys, stillDown { changedHelp(with: key) }
        return .dispatch(command, fresh: !repeating)
    }

    public mutating func changedHelp(with key: UInt16) { helpTransition = key }
    public func suppressesRepeat(of key: UInt16) -> Bool { helpTransition == key }

    /// True if the caller needs to restore playback speed.
    public mutating func release(_ key: UInt16) -> Bool {
        if helpTransition == key { helpTransition = nil }
        guard hold == .keyboard(key) else { return false }
        hold = nil
        return true
    }

    public mutating func cancelKeyboardHold(resigningWindow: Bool = false) -> Bool {
        if resigningWindow { helpTransition = nil }
        guard case .keyboard = hold else { return false }
        hold = nil
        return true
    }

    public mutating func beginEditingControllerHold() -> Bool {
        guard hold == nil else { return false }
        hold = .editingController
        return true
    }

    public mutating func endEditingControllerHold() -> Bool {
        guard hold == .editingController else { return false }
        hold = nil
        return true
    }
}
