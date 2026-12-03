import FrameScrubCore
import SwiftUI

/// Gesture bindings: one row per device, axis and modifier set, in a card of the settings window.
struct GestureTableView: View {
    @ObservedObject var model: GestureTableModel

    enum Kind: String, CaseIterable, Identifiable {
        case scrub = "Scrub frames", scrubFast = "Scrub frames fast", seek = "Seek", volume = "Volume",
             speed = "Speed (factor)", speedStep = "Speed (step)", playlist = "Previous / next video", ignore = "Nothing", zoom = "Zoom"
        var id: String { rawValue }
    }

    private static func kind(of action: GestureActionKind) -> Kind {
        switch action {
        case .scrub: return .scrub
        case .scrubFast: return .scrubFast
        case .seek: return .seek
        case .volume: return .volume
        case .speed: return .speed
        case .speedStep: return .speedStep
        case .playlist: return .playlist
        case .ignore: return .ignore
        case .zoom, .zoomContinuous: return .zoom
        }
    }

    static func action(for kind: Kind, device: GestureDevice, keeping old: GestureActionKind) -> GestureActionKind {
        switch kind {
        case .scrub: return .scrub
        case .scrubFast: return .scrubFast
        case .seek: if case .seek = old { return old }; return .seek(5, .byConfig)
        case .volume: if case .volume = old { return old }; return .volume(2)
        case .speed: if case .speed = old { return old }; return .speed(1.1)
        case .speedStep: return .speedStep
        case .playlist: return .playlist
        case .ignore: return .ignore
        case .zoom:
            if case .zoom = old { return old }
            return device == .pinch ? .zoomContinuous : .zoom(0.25)
        }
    }

    static func parameter(of action: GestureActionKind) -> (value: Double, unit: String, spokenUnit: String)? {
        switch action {
        case let .seek(value, _): (value, "s", "seconds")
        case let .volume(value): (value, "%", "percentage points")
        case let .speed(value): (value, "×", "multiplier")
        case let .zoom(value): (value, "stops", "stops")
        default: nil
        }
    }

    private static func with(parameter value: Double, _ action: GestureActionKind) -> GestureActionKind {
        switch action {
        case let .seek(_, precision): return .seek(max(0.001, value), precision)
        case .volume: return .volume(max(0.1, value))
        case .speed: return .speed(max(1.001, value))
        case .zoom: return .zoom(max(0.001, value))
        default: return action
        }
    }

    /// The action's name in the pop-up.
    static func actionTitle(of action: GestureActionKind) -> String { kind(of: action).rawValue }

    /// "⇧ Trackpad ↑↓", "RMB + Mouse wheel ←→".
    static func title(of row: GestureBinding) -> String {
        var parts: [String] = []
        if row.modifiers.contains(.ctrl) { parts.append("⌃") }
        if row.modifiers.contains(.alt) { parts.append("⌥") }
        if row.modifiers.contains(.shift) { parts.append("⇧") }
        if row.modifiers.contains(.meta) { parts.append("⌘") }
        let device = row.device == .trackpad ? "Trackpad" : row.device == .wheel ? "Mouse wheel" : "Pinch"
        let axis = row.device == .pinch ? "" : (row.axis == .horizontal ? " ←→" : " ↑↓")
        let held = row.modifiers.contains(.rightButton) ? "RMB + " : ""    // the right mouse button is held
        return held + parts.joined() + (parts.isEmpty ? "" : " ") + device + axis
    }

    static func spokenTitle(of row: GestureBinding) -> String {
        let modifiers: [(Modifiers, String)] = [
            (.rightButton, "Right mouse button"), (.ctrl, "Control"), (.alt, "Option"),
            (.shift, "Shift"), (.meta, "Command"),
        ]
        var parts = modifiers.compactMap { row.modifiers.contains($0.0) ? $0.1 : nil }
        switch row.device {
        case .trackpad, .wheel:
            parts.append(row.device == .wheel ? "Mouse wheel" : "Trackpad")
            parts.append(row.axis == .horizontal ? "horizontal" : "vertical")
        case .pinch: parts.append("Pinch")
        }
        return parts.joined(separator: " ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Plain rows, not a Form or a List: the card is the background, and a List fills its rows only once it is
            // on screen.
            VStack(alignment: .leading, spacing: 6) {
                ForEach(model.rows, id: \.idString) { row in rowView(row) }
            }
            HStack {
                Menu("Add binding") {
                    ForEach([GestureDevice.trackpad, .wheel], id: \.rawValue) { device in
                        ForEach([GestureAxis.horizontal, .vertical], id: \.rawValue) { axis in
                            Menu("\(device == .trackpad ? "Trackpad" : "Mouse wheel") \(axis == .horizontal ? "←→" : "↑↓")") {
                                modifierItem(device, axis, [.shift], "⇧")
                                modifierItem(device, axis, [.alt], "⌥")
                                modifierItem(device, axis, [.shift, .alt], "⇧⌥")
                                modifierItem(device, axis, [.ctrl], "⌃")
                                modifierItem(device, axis, [.rightButton], "Right button")
                            }
                        }
                    }
                }.frame(width: 130)
                .accessibilityLabel("Add gesture binding")
                Spacer()
                Button("Reset to defaults") { model.reset() }
                    .accessibilityLabel("Reset gesture bindings to defaults")
            }
            if let message = model.errorMessage { Text(message).foregroundColor(.red).font(.callout) }
        }.padding(12)
    }

    /// The row as the model holds it now (same gesture), so an edit never builds on a stale captured copy.
    private func current(of row: GestureBinding) -> GestureBinding {
        model.rows.first { $0.sameGesture(as: row) } ?? row
    }

    private func rowView(_ row: GestureBinding) -> some View {
        let gesture = Self.spokenTitle(of: row)
        let action = Self.actionTitle(of: row.action)
        return HStack(spacing: 6) {
            Text(Self.title(of: row)).lineLimit(1).truncationMode(.tail).help(Self.title(of: row))
                .frame(width: 145, alignment: .leading)
                .accessibilityHidden(true)
            Picker("", selection: Binding(get: { Self.kind(of: row.action) }, set: { kind in
                var new = current(of: row)
                new.action = Self.action(for: kind, device: row.device, keeping: new.action)
                model.update(current(of: row), new)
            })) {
                ForEach(Kind.allCases) { Text($0.rawValue).tag($0) }
            }.labelsHidden().frame(width: 160)
                .accessibilityLabel("\(gesture) action")
            // Fixed columns, empty where a row has no such setting, so the Invert boxes line up.
            Group {
                if let parameter = Self.parameter(of: row.action) {
                    HStack(spacing: 3) {
                        TextField("", value: Binding(get: { parameter.value }, set: { number in
                            var new = current(of: row)
                            new.action = Self.with(parameter: number, new.action)
                            model.update(current(of: row), new)
                        }), formatter: Self.numberFormatter)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("\(gesture), \(action), \(parameter.spokenUnit)")
                        Text(parameter.unit).font(.caption).foregroundStyle(.secondary)
                            .fixedSize().accessibilityHidden(true)
                    }
                } else {
                    Color.clear
                }
            }
            .frame(width: 78, height: 20)
            if row.action != .ignore && row.action != .zoomContinuous {
                Toggle("Invert", isOn: Binding(get: { row.invert }, set: { value in
                    var new = current(of: row)
                    new.invert = value
                    model.update(current(of: row), new)
                }))
                .toggleStyle(.checkbox)
                .accessibilityLabel("Invert \(gesture), \(action)")
            }
        }
    }

    private static let numberFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 3
        return formatter
    }()

    /// New rows start as "Nothing" on a free modifier combination; the user then picks the action.
    /// Adding a gesture that already has a row does nothing.
    private func modifierItem(_ device: GestureDevice, _ axis: GestureAxis, _ modifiers: Modifiers, _ title: String) -> some View {
        let new = GestureBinding(device: device, axis: axis, modifiers: modifiers, action: .ignore)
        let exists = model.rows.contains { $0.sameGesture(as: new) }
        return Button(title) { if !exists { model.add(new) } }
            .disabled(exists)
            .accessibilityLabel("Add \(Self.spokenTitle(of: new)) binding")
    }
}

/// Identifies a row by its gesture only, so editing the action keeps the row's identity; unique because the
/// model holds one row per (device, axis, modifiers) and a pinch row always has the horizontal axis.
private extension GestureBinding {
    var idString: String { "\(device.rawValue)/\(axis.rawValue)/\(modifiers.rawValue)" }
}
