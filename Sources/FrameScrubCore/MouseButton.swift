import MouseContract
import Foundation

/// A mouse button that has input names of its own: the AppKit side buttons (`MBTN_*`) and the Logitech
/// buttons the HID++ link reports (`MX_*`). Taps, holds and double taps add `_LONG` / `_DBL` to the name.
public enum MouseButton: String, CaseIterable, Sendable {
    case mid = "MBTN_MID", back = "MBTN_BACK", forward = "MBTN_FORWARD"
    case panel = "MX_PANEL", gesture = "MX_GESTURE", shift = "MX_SHIFT"

    /// The modifier that stands for the button held down; nil for buttons that cannot be held with other input.
    public var modifier: Modifiers? {
        switch self {
        case .back: .backButton
        case .forward: .forwardButton
        case .panel: .panelButton
        case .gesture: .gestureButton
        case .mid: .midButton
        case .shift: nil
        }
    }

    /// The control ID of a button that is diverted to FrameScrub while it is bound.
    public var control: PointerControl? {
        switch self {
        case .panel: .panel
        case .gesture: .gesture
        case .shift: .shift
        case .mid, .back, .forward: nil
        }
    }

    /// The control ID of a side button that is watched, or taken over (`mx-side-buttons`), over HID++.
    public var sideControl: PointerControl? {
        switch self {
        case .back: .back
        case .forward: .forward
        case .mid, .panel, .gesture, .shift: nil
        }
    }

    public init?(control: PointerControl) {
        guard let button = Self.allCases.first(where: { $0.control == control || $0.sideControl == control }) else { return nil }
        self = button
    }

    /// `NSEvent.buttonNumber` of the other buttons: 2 middle, 3 back, 4 forward.
    public init?(appKitButtonNumber number: Int) {
        switch number {
        case 2: self = .mid
        case 3: self = .back
        case 4: self = .forward
        default: return nil
        }
    }
}

public enum MarkEdge: Sendable { case start, end }
