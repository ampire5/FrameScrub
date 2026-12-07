import Foundation
import Testing
@testable import FrameScrubCore
@testable import FrameScrubSettings

/// The gesture table's model: edits go through `InputPreferences` (the player hears them), and the window's search
/// finds the table by its rows.
@MainActor @Suite struct GestureTableModelTests {
    private func preferences() -> InputPreferences {
        InputPreferences(url: makeTemporaryDirectory().appendingPathComponent("input.conf"), layout: .classic)
    }

    @Test func editsGoThroughInputPreferences() throws {
        let prefs = preferences()
        let model = GestureTableModel(preferences: prefs)
        let row = try #require(model.rows.first { $0.device == .trackpad && $0.axis == .vertical && $0.modifiers.isEmpty })
        var new = row
        new.action = .volume(3)
        model.update(row, new)
        #expect(prefs.bindings.contains { $0.sameGesture(as: row) && $0.action == .volume(3) })
        #expect(model.rows.contains { $0.sameGesture(as: row) && $0.action == .volume(3) })
        #expect(model.errorMessage == nil)
    }

    @Test func zoomCanBeRestoredForEachDevice() throws {
        let prefs = preferences()
        let model = GestureTableModel(preferences: prefs)
        for device in GestureDevice.allCases {
            let row = try #require(model.rows.first { $0.device == device })
            var edited = row
            edited.action = .ignore
            model.update(row, edited)
            edited.action = GestureTableView.action(for: .zoom, device: device, keeping: edited.action)
            model.update(row, edited)
            let saved = InputPreferences(url: prefs.url)
            let restored = try #require(saved.bindings.first { $0.sameGesture(as: row) })
            #expect(restored.action == (device == .pinch ? .zoomContinuous : .zoom(0.25)))
        }
    }

    @Test func gestureControlsDescribeDirectionModifiersAndUnits() {
        let row = GestureBinding(device: .wheel, axis: .vertical, modifiers: [.rightButton, .meta], action: .zoom(0.5))
        #expect(GestureTableView.spokenTitle(of: row) == "Right mouse button Command Mouse wheel vertical")
        #expect(GestureTableView.parameter(of: row.action)?.spokenUnit == "stops")
        #expect(GestureTableView.parameter(of: .zoomContinuous) == nil)
        #expect(GestureTableView.parameter(of: .seek(5, .exact))?.unit == "s")
        #expect(GestureTableView.parameter(of: .volume(3))?.unit == "%")
        #expect(GestureTableView.parameter(of: .speed(1.1))?.unit == "×")
    }

    @Test func searchTextsNameDevicesAndActions() {
        let texts = GestureTableModel.searchTexts(preferences().bindings)
        #expect(texts.contains { $0.hasPrefix("Trackpad") })
        #expect(texts.contains { $0.hasPrefix("Mouse wheel") })
        #expect(texts.contains("Scrub frames"))
    }
}
