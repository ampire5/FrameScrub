import Testing
@testable import FrameScrubCore

@Test func mouseMotionScrubUsesOptInAutoActivationAndIndependentSensitivity() {
    let defaults = Config()
    #expect(defaults.text(forKey: "mouse-scrub-auto") == "no")
    #expect(defaults.text(forKey: "mouse-scrub-sensitivity") == "0.25")

    let (config, warnings) = Config.parse("mouse-scrub-auto=yes\nmouse-scrub-sensitivity=2.5")
    #expect(warnings.isEmpty)
    #expect(config.text(forKey: "mouse-scrub-auto") == "yes")
    #expect(config.text(forKey: "mouse-scrub-sensitivity") == "2.5")
    #expect(config.scrub == defaults.scrub)
}

@Test(arguments: [KeyLayout.classic, .leftHand])
func mouseMotionScrubShortcutsAreDistinctAndDoNotRepeat(layout: KeyLayout) throws {
    let map = InputMap(layout: layout)
    let toggleKey = try #require(KeyChord.parse("Ctrl+Alt+s"))
    let rememberKey = try #require(KeyChord.parse("Ctrl+Alt+Shift+s"))
    let toggle = try #require(map.command(for: toggleKey))
    let remember = try #require(map.command(for: rememberKey))
    #expect(toggle.configText == "toggle-mouse-scrub")
    #expect(remember.configText == "toggle-mouse-scrub remember")
    #expect(!toggle.repeatsWhenHeld)
    #expect(!remember.repeatsWhenHeld)
}
