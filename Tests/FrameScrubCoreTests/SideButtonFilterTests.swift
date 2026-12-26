import MouseContract
import Testing
import Foundation
import HomeScreenModel
@testable import FrameScrubCore

/// Ported from Loupe's `SideButtonsTests` (the `AppKitButtonFilter` cases): when AppKit's events of a side button are
/// dropped because the mouse's own events already bring it, and when the mouse's press is AppKit's again.
@Suite struct SideButtonFilterTests {
    @Test func appKitEventOfAHeardButtonIsDropped() {
        let heard: Set<PointerControl> = [.back, .forward]
        #expect(SideButtonFilter.drops(.back, heard: heard))
        #expect(SideButtonFilter.drops(.forward, heard: heard))
        #expect(!SideButtonFilter.drops(.mid, heard: heard))
        #expect(!SideButtonFilter.drops(.back, heard: []))
        #expect(!SideButtonFilter.drops(.back, heard: [.forward]))
        #expect(SideButtonFilter.drops(.forward, heard: [.forward]))
    }

    @Test func filterPassesPressesWhileNothingIsHeard() {
        var f = SideButtonFilter()
        #expect(f.down(.back, heard: [], at: 0) == true)
        #expect(f.up(.back, heard: []) == true)
        #expect(f.down(.mid, heard: [.back, .forward], at: 0) == true)
        #expect(f.up(.mid, heard: [.back, .forward]) == true)
    }

    @Test func filterDropsBothEventsOfAHeardButton() {
        var f = SideButtonFilter()
        #expect(f.down(.forward, heard: [.forward], at: 0) == false)
        #expect(f.up(.forward, heard: [.forward]) == false)
        // Heard at the press, not any more at the release: still dropped, the press never reached the recogniser.
        #expect(f.down(.back, heard: [.back], at: 0) == false)
        #expect(f.up(.back, heard: []) == false)
    }

    @Test func releaseOfAPassedPressPassesEvenOnceTheButtonIsHeard() {
        var f = SideButtonFilter()
        #expect(f.down(.back, heard: [], at: 0) == true)     // before the mouse confirmed the watch
        #expect(f.up(.back, heard: [.back]) == true)          // the recogniser holds that press: it gets its release
        #expect(f.up(.back, heard: [.back]) == false)         // a second release is the mouse's again
    }

    @Test func resetForgetsPassedPresses() {
        var f = SideButtonFilter()
        #expect(f.down(.back, heard: [], at: 0) == true)
        f.reset()
        #expect(f.up(.back, heard: [.back]) == false)
    }

    // MARK: Presses from the mouse's own events

    @Test func mousePressRightAfterAPassedAppKitPressIsADuplicate() {
        var f = SideButtonFilter()
        #expect(SideButtonFilter.duplicateWindow == 0.1)
        #expect(f.down(.back, heard: [], at: 10) == true)    // before the watch was confirmed: AppKit's tap
        #expect(f.up(.back, heard: []) == true)
        #expect(f.mousePress(.back, at: 10.05, watched: true, overOwnWindow: true) == false)
        #expect(f.mouseRelease(.back) == false)              // its release goes with it
        #expect(f.mousePress(.back, at: 10.15, watched: true, overOwnWindow: true) == true)   // a new press
        #expect(f.mouseRelease(.back) == true)
    }

    @Test func mousePressLongAfterTheAppKitPressIsKept() {
        var f = SideButtonFilter()
        #expect(f.down(.forward, heard: [], at: 10) == true)
        #expect(f.up(.forward, heard: []) == true)
        #expect(f.mousePress(.forward, at: 10.15, watched: true, overOwnWindow: true) == true)
        #expect(f.mouseRelease(.forward) == true)
    }

    @Test func mousePressWhileTheAppKitPressIsHeldIsADuplicate() {
        var f = SideButtonFilter()
        #expect(f.down(.back, heard: [], at: 10) == true)
        #expect(f.mousePress(.back, at: 10.5, watched: true, overOwnWindow: true) == false)   // a long hold
        #expect(f.up(.back, heard: [.back]) == true)          // AppKit's release ends AppKit's press
        #expect(f.mouseRelease(.back) == false)
    }

    @Test func aDroppedAppKitPressIsNoReasonToDropTheMousePress() {
        var f = SideButtonFilter()
        #expect(f.down(.back, heard: [.back], at: 10) == false)
        #expect(f.mousePress(.back, at: 10.01, watched: true, overOwnWindow: true) == true)
        #expect(f.mouseRelease(.back) == true)               // the mouse's release came first
        #expect(f.up(.back, heard: [.back]) == false)         // AppKit's then has nothing to release
    }

    @Test func appKitUpReleasesAMousePressWhoseReleaseNeverComes() {
        var f = SideButtonFilter()
        #expect(f.down(.back, heard: [.back], at: 10) == false)
        #expect(f.mousePress(.back, at: 10.01, watched: true, overOwnWindow: true) == true)
        // The watch died mid-press: no release from the mouse; AppKit's up (no longer heard) is that press's release.
        #expect(f.up(.back, heard: []) == true)
        #expect(f.mouseRelease(.back) == false)              // a late release from the mouse, if it comes, is dropped
        #expect(f.mouseRelease(.back) == true)               // only that one: a stray release passes as before
    }

    @Test func appKitUpFirstThenTheMouseReleaseCountsOnce() {
        var f = SideButtonFilter()
        #expect(f.down(.forward, heard: [.forward], at: 10) == false)
        #expect(f.mousePress(.forward, at: 10.01, watched: true, overOwnWindow: true) == true)
        #expect(f.up(.forward, heard: [.forward]) == true)
        #expect(f.mouseRelease(.forward) == false)
        // The next press is a fresh one: its own release passes.
        #expect(f.down(.forward, heard: [.forward], at: 11) == false)
        #expect(f.mousePress(.forward, at: 11.01, watched: true, overOwnWindow: true) == true)
        #expect(f.mouseRelease(.forward) == true)
        #expect(f.up(.forward, heard: [.forward]) == false)
    }

    @Test func aMouseReleaseThatNeverCameDoesNotSwallowTheNextPressRelease() {
        var f = SideButtonFilter()
        #expect(f.mousePress(.back, at: 1, watched: true, overOwnWindow: true) == true)
        #expect(f.up(.back, heard: []) == true)              // released by AppKit; the mouse's release is lost
        #expect(f.mousePress(.back, at: 2, watched: true, overOwnWindow: true) == true)
        #expect(f.mouseRelease(.back) == true)
    }

    @Test func aTakenButtonHasNoAppKitUpAndKeepsItsMouseRelease() {
        var f = SideButtonFilter()
        #expect(f.mousePress(.back, at: 1, watched: false, overOwnWindow: false) == true)
        #expect(f.mouseRelease(.back) == true)
        #expect(f.mousePress(.panel, at: 2, watched: false, overOwnWindow: true) == true)
        #expect(f.up(.panel, heard: []) == true)             // not a side button: AppKit's own (no MX_* comes that way)
        #expect(f.mouseRelease(.panel) == true)
    }

    @Test func resetForgetsMouseHeldPresses() {
        var f = SideButtonFilter()
        #expect(f.mousePress(.back, at: 1, watched: true, overOwnWindow: true) == true)
        f.reset()
        #expect(f.up(.back, heard: [.back]) == false)
        #expect(f.mouseRelease(.back) == true)
    }

    // MARK: Home

    /// The web page handles the system's synthesized swipe, so its watched HID copy is dropped.
    @Test func watchedBackAndForwardAreLeftToTheWebPage() {
        #expect(SideButtonFilter.homePress(.back, mode: .watch, stashPageShown: true) == .drop)
        #expect(SideButtonFilter.homePress(.forward, mode: .watch, stashPageShown: true) == .drop)
    }

    /// MouseService can consume AppKit's buttons to synthesize page swipes. The watched HID copy must
    /// still reach folder history; a web page receives the synthesized swipe itself.
    @Test func watchedButtonsNavigateFolderHistoryWithoutAppKit() {
        var history = BrowserHistory(start: .places)
        history.go(to: .folder(URL(fileURLWithPath: "/example")))
        switch SideButtonFilter.homePress(.back, mode: .watch, stashPageShown: false) {
        case .browserBack: _ = history.back()
        default: break
        }
        #expect(history.current == .places)
        switch SideButtonFilter.homePress(.forward, mode: .watch, stashPageShown: false) {
        case .browserForward: _ = history.forward()
        default: break
        }
        #expect(history.current == .folder(URL(fileURLWithPath: "/example")))
    }

    /// Taken: AppKit never sees them, so they go through the browser's history, or the Stash page's while it shows.
    @Test func takenBackAndForwardNavigateHome() {
        #expect(SideButtonFilter.homePress(.back, mode: .take, stashPageShown: false) == .browserBack)
        #expect(SideButtonFilter.homePress(.forward, mode: .take, stashPageShown: false) == .browserForward)
        #expect(SideButtonFilter.homePress(.back, mode: .take, stashPageShown: true) == .pageBack)
        #expect(SideButtonFilter.homePress(.forward, mode: .take, stashPageShown: true) == .pageForward)
    }

    @Test func otherButtonsPassOnHome() {
        for b in [MouseButton.mid, .panel, .gesture, .shift] {
            #expect(SideButtonFilter.homePress(b, mode: .take, stashPageShown: true) == .pass, "\(b)")
            #expect(SideButtonFilter.homePress(b, mode: .watch, stashPageShown: false) == .pass, "\(b)")
        }
    }

    @Test func watchedPressCountsOnlyOverOwnWindows() {
        var f = SideButtonFilter()
        #expect(f.mousePress(.back, at: 1, watched: true, overOwnWindow: false) == false)
        #expect(f.mouseRelease(.back) == false)
        // Taken (`take`): the system never gets it, wherever the pointer is.
        #expect(f.mousePress(.back, at: 2, watched: false, overOwnWindow: false) == true)
        #expect(f.mouseRelease(.back) == true)
    }

    @Test func divertedMXButtonsAlwaysPass() {
        var f = SideButtonFilter()
        for b in [MouseButton.panel, .gesture, .shift] {
            #expect(f.mousePress(b, at: 1, watched: false, overOwnWindow: false) == true, "\(b)")
            #expect(f.mouseRelease(b) == true, "\(b)")
        }
    }

    @Test func resetForgetsDroppedMousePresses() {
        var f = SideButtonFilter()
        #expect(f.mousePress(.back, at: 1, watched: true, overOwnWindow: false) == false)
        f.reset()
        #expect(f.mouseRelease(.back) == true)
    }

    @Test func overAPluginPageBackAndForwardAreThePagesHistory() {
        // taken: only the mouse's events bring them, so they navigate here
        #expect(SideButtonFilter.pluginPagePress(.back, mode: .take) == .pageBack)
        #expect(SideButtonFilter.pluginPagePress(.forward, mode: .take) == .pageForward)
        // watched or the system's: AppKit brings them to the page itself; the player's binding must not run as well
        for mode in [SideButtonsMode.watch, .system] {
            #expect(SideButtonFilter.pluginPagePress(.back, mode: mode) == .drop, "\(mode)")
            #expect(SideButtonFilter.pluginPagePress(.forward, mode: mode) == .drop, "\(mode)")
        }
        #expect(SideButtonFilter.pluginPagePress(.mid, mode: .take) == .pass)
    }
}
