import AppKit
import FrameScrubCore

@MainActor final class VRMenu: NSMenu, NSMenuDelegate {
    private let currentPlayer: () -> PlayerWindowController?

    init(player: @escaping () -> PlayerWindowController?) {
        currentPlayer = player
        super.init(title: "VR")
        delegate = self
        autoenablesItems = false
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func menuNeedsUpdate(_ menu: NSMenu) {
        removeAllItems()
        guard let player = currentPlayer(), !player.showsHome, player.vrViewing.isOpen else {
            let item = NSMenuItem(title: "Open a video to choose a VR view", action: nil, keyEquivalent: "")
            item.isEnabled = false
            addItem(item)
            return
        }
        let session = player.vrViewing
        let state = session.state
        let source = session.source
        let format = source?.format
        let map = player.currentInputMap
        func command(_ title: String, _ command: Command, checked: Bool = false) {
            add(title, .command(command), checked: checked, hint: KeyHelp.menuHint(for: command, in: map))
        }

        let autoTitle: String
        if state.mode == .automatic {
            autoTitle = source.map { "Auto: \(Self.formatLabel($0))" } ?? "Auto: Ordinary View"
        } else {
            autoTitle = "Auto-Detect Format"
        }
        command(autoTitle, .vrAuto, checked: state.mode == .automatic)
        command("Ordinary View (2D)", .vrOrdinary, checked: state.mode == .ordinary)
        addItem(.separator())
        for (projection, title, shortcut) in [
            (VRProjection.equirectangular180, "180° Equirectangular", Command.vr180),
            (.equirectangular360, "360° Equirectangular", .vr360),
        ] {
            let selected: Bool
            if case .manual(let manual) = state.mode { selected = manual.projection == projection }
            else { selected = false }
            command(title, shortcut, checked: selected)
        }

        if let format, format.projection != .mesh {
            let title = "Stereo Layout: \(Self.layoutLabel(format))"
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: "Stereo Layout")
            submenu.autoenablesItems = false
            item.submenu = submenu
            addItem(item)
            for (layout, reversed) in [(VRStereoLayout.mono, false), (.sideBySide, false), (.sideBySide, true),
                                       (.topBottom, false), (.topBottom, true)] {
                let option = VRFormat(projection: format.projection, stereoLayout: layout, reversedEyes: reversed)
                add(Self.layoutLabel(option), .mode(.manual(option)), checked: option == format, to: submenu)
            }
        }

        guard let format else { return }
        if format.stereoLayout != .mono || format.projection == .mesh {
            addItem(.separator())
        }
        if format.stereoLayout != .mono {
            let switchEye = KeyHelp.menuHint(for: .vrNextEye, in: map)
            add("Left Eye", .eye(.left), checked: state.eye == .left, hint: state.eye == .right ? switchEye : nil)
            add("Right Eye", .eye(.right), checked: state.eye == .right, hint: state.eye == .left ? switchEye : nil)
        }
        if format.projection == .mesh {
            add("Stabilize Camera Motion", .command(.vrStabilization),
                checked: session.hasStabilization && state.stabilized, enabled: session.hasStabilization,
                hint: KeyHelp.menuHint(for: .vrStabilization, in: map))
        }

        addItem(.separator())
        command("Zoom In", .zoom(0.25))
        command("Zoom Out", .zoom(-0.25))
        command("Tilt Left", .vrTiltLeft)
        command("Tilt Right", .vrTiltRight)
        command("Level Horizon", .vrLevelView)

        let height = state.viewpoint.viewerHeight
        let percent = Int((height * 100).rounded())
        let value = percent > 0 ? "+\(percent)%" : "\(percent)%"
        let heightItem = NSMenuItem(title: "Viewer Height (\(value))", action: nil, keyEquivalent: "")
        let heightMenu = NSMenu(title: "Viewer Height")
        heightMenu.autoenablesItems = false
        heightItem.submenu = heightMenu
        addItem(heightItem)
        add("Raise Viewer", .command(.vrRaiseViewer), enabled: height < VRViewpoint.heightLimit,
            hint: KeyHelp.menuHint(for: .vrRaiseViewer, in: map), to: heightMenu)
        add("Lower Viewer", .command(.vrLowerViewer), enabled: height > -VRViewpoint.heightLimit,
            hint: KeyHelp.menuHint(for: .vrLowerViewer, in: map), to: heightMenu)
        heightMenu.addItem(.separator())
        add("Reset Height", .resetHeight, enabled: height != 0, to: heightMenu)
        command("Reset View", .zoomReset)
    }

    private enum Choice {
        case command(Command), mode(VRResumeState.Mode), eye(VREye), resetHeight
    }

    private func add(_ title: String, _ choice: Choice, checked: Bool = false, enabled: Bool = true,
                     hint: String? = nil, to menu: NSMenu? = nil) {
        let item = NSMenuItem(title: title, action: #selector(choose(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = choice
        item.isEnabled = enabled
        item.state = checked ? .on : .off
        AppDelegate.showInputKeyHint(on: item, title: title, hint: hint)
        (menu ?? self).addItem(item)
    }

    @objc private func choose(_ item: NSMenuItem) {
        guard let player = currentPlayer(), !player.showsHome, player.vrViewing.isOpen,
              let choice = item.representedObject as? Choice else { return }
        switch choice {
        case .command(let command): player.runCommand(command)
        case .mode(let mode): player.vrViewing.choose(mode)
        case .eye(let eye): player.vrViewing.chooseEye(eye)
        case .resetHeight: player.vrViewing.resetHeight()
        }
    }

    private static func formatLabel(_ source: VRSource) -> String {
        if source.format.projection == .mesh { return "Mesh · \(layoutLabel(source.format))" }
        let coverage = Int((source.bounds.width * 360).rounded())
        return "\(coverage)° · \(layoutLabel(source.format))"
    }

    private static func layoutLabel(_ format: VRFormat) -> String {
        switch format.stereoLayout {
        case .mono: "Mono"
        case .sideBySide: format.reversedEyes ? "Side by Side (Right First)" : "Side by Side"
        case .topBottom: format.reversedEyes ? "Top and Bottom (Bottom First)" : "Top and Bottom"
        }
    }
}
