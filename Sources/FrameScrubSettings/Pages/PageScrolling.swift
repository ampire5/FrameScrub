import MouseContract
import FrameScrubCore
import SettingsKit

extension SettingsPanel {
    /// Scrubbing with the trackpad and the wheel, and the Logitech wheel's modes.
    static var scrolling: SettingsPage {
        let distanceRange = ScrubSettings.trackpadMomentumDistanceRange
        let distanceMarks = stride(from: distanceRange.lowerBound, through: distanceRange.upperBound, by: 0.1).map {
            (value: $0, title: "\(SettingsRow.sliderText($0))×")
        }
        return SettingsPage("scrolling", "Scrolling", symbol: "scroll", sections: [
            SettingsSection("Mouse movement", rows: [
                .toggle("mouse-scrub-auto", "Enable mouse scrub when opening a video", symbol: "cursorarrow.motionlines",
                        description: "Default off."),
                .number(LegacyPointingPreferences.motionSeconds, "Fallback · Seconds per stroke", unit: "s", step: 0.1, symbol: "timer",
                        description: "Default 1 s. MouseService profiles take precedence. Set to 0 to use general sensitivity when no profile is available."),
                .number(LegacyPointingPreferences.motionUnits, "Fallback · Calibrated stroke", unit: "units", step: 1, symbol: "ruler",
                        description: "Measured horizontal input travel at your current DPI (240–24000). The default of 0 uses general mouse sensitivity."),
                .toggle(LegacyPointingPreferences.motionAcceleration, "Fallback · Accelerate fast movement", symbol: "speedometer",
                        description: "Off by default for linear travel. Enable after calibrating your stroke."),
                .number(LegacyPointingPreferences.motionThreshold, "Fallback · Acceleration threshold", unit: "units/s", step: 500, symbol: "gauge.with.dots.needle.33percent",
                        description: "Horizontal input speed. Raise to keep more movement linear. Range 100–200000, default 12000 units/s."),
                .number(LegacyPointingPreferences.motionGain, "Fallback · Maximum gain", unit: "×", step: 0.1, symbol: "speedometer",
                        description: "1–2.5×, default 2.5×. Gain rises gradually up to three times the threshold speed."),
                .toggle(LegacyPointingPreferences.timedWheelAcceleration, "Fallback · Accelerate timed wheel steps", symbol: "dial.medium",
                        description: "On by default. One frame per slow step. MouseService profile preferences take precedence."),
                .number("mouse-scrub-sensitivity", "Mouse scrub sensitivity", unit: "×", step: 0.001, symbol: "ruler",
                        description: "0.001–10, default 0.25. Try 0.02× for fine control. Use ↑/↓ for 0.001× steps. Independent of cursor and trackpad speed.")
            ]),
            SettingsSection("Ring shuttle", rows: [
                .choice("ring-shuttle-step", "Speed step below 1×",
                        RingShuttle.Step.allCases.map { (word: $0.rawValue, title: $0.rawValue + "×") },
                        symbol: "dial.medium", description: "Each click changes speed in either direction. Default 0.05×. With 0.02× steps, playback starts at 0.04× to support audio."),
                .toggle("ring-shuttle-keep-playing", "Keep playing on release", symbol: "play.circle",
                        description: "Default off. While holding the shuttle button, click the right mouse button to change this choice for one release. The centre always pauses.")
            ]),
            SettingsSection("Trackpad and wheel", rows: [
                .number("scrub-px-per-frame", "Points per frame", unit: "pt", step: 0.5, symbol: "ruler",
                        description: "How far a scroll goes for one frame. 0.5–500, default 8."),
                .toggle("scrub-accel", "Accelerate: faster movement takes bigger steps", symbol: "speedometer",
                        description: "Default on.",
                        nested: [
                            .number("scrub-accel-from", "Acceleration starts at", unit: "fps", step: 5,
                                    description: "5–120, default 20."),
                            .number("scrub-accel-max", "Fastest accelerated scrub", unit: "fps", step: 10,
                                    description: "30–2000, default 240."),
                        ]),
                .toggle("scrub-sequential", "Prefer frame-by-frame scrubbing", symbol: "film",
                        description: "Show ready frames in order and skip ahead when the cache or display falls behind. Default off."),
                .number("scrub-fast-multiplier", "Fast scrub", unit: "×", step: 1, symbol: "forward",
                        description: "How many times faster the fast scrub binding goes. 1–100, default 10."),
                .toggle("scrub-invert", "Invert scrub direction", symbol: "arrow.left.arrow.right",
                        description: "Default off."),
                .toggle("scrub-trackpad-momentum", "Trackpad Scrub Momentum", symbol: "hand.draw",
                        description: "Continue stepping frames after a horizontal two-finger swipe over the video. Default off.",
                        nested: [
                            .slider("scrub-trackpad-momentum-distance", "Momentum Distance", range: distanceRange,
                                    marks: distanceMarks, description: "Scale the distance traveled after release. Default 1×."),
                        ]),
            ]),
            SettingsSection("Logitech wheel", rows: [
                .toggle("wheel-precision", "Free spin and Precision Scroll in the player", symbol: "dial.medium",
                        description: "FrameScrub sets the MX Master's wheel while the player is in front. Default off.",
                        nested: [
                            .choice(FrameScrubSettingsStore.wheelFreeSpinKey, "Wheel in the player", [
                                (word: "yes", title: "Free spin + Precision Scroll"), (word: "no", title: "Ratchet"),
                            ], description: "The SmartShift button switches it too, and it is remembered. Default "
                                + "Free spin."),
                            .choice("wheel-precision-mode", "Precision Scroll speed", [
                                (word: "frames", title: "Frames a notch"), (word: "fps", title: "Video time a notch"),
                            ], description: "Video time: a notch covers the same time whatever the frame rate. "
                                + "Default Frames a notch."),
                            .number("wheel-precision-frames", "Frames a notch", step: 0.5,
                                    description: "With Frames a notch. 0.5–6, default 6."),
                            .number("wheel-precision-time", "Video time a notch", unit: "ms", step: 10,
                                    description: "With Video time a notch. 20–250, default 100."),
                        ]),
            ]),
        ])
    }
}
