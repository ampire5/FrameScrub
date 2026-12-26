import FrameScrubCore
import Testing

struct PlayerKeyRoutingTests {
    @Test func forwardedPluginKeysRespectReleaseAndAutoRepeat() {
        var keys = PlayerKeyRouting()
        #expect(keys.press(.holdSpeed, key: 1, repeating: false, stillDown: false, home: false) == .ignore)
        #expect(keys.press(.holdSpeed, key: 1, repeating: false, stillDown: true, home: true) == .ignore)
        #expect(keys.press(.cyclePause, key: 2, repeating: true, stillDown: true, home: false) == .ignore)
        #expect(keys.press(.cyclePause, key: 2, repeating: false, stillDown: false, home: false)
                == .dispatch(.cyclePause, fresh: true))
        #expect(keys.press(.frameStep, key: 3, repeating: true, stillDown: true, home: false)
                == .dispatch(.frameStep, fresh: false))
    }

    @Test func keyboardAndEditingControllerHaveExclusiveHolds() {
        var keys = PlayerKeyRouting()
        #expect(keys.press(.holdSpeed, key: 1, repeating: false, stillDown: true, home: false) == .beginSpeedHold)
        #expect(keys.beginEditingControllerHold() == false)
        #expect(keys.endEditingControllerHold() == false)
        #expect(keys.release(2) == false)
        #expect(keys.release(1) == true)
        #expect(keys.release(1) == false)
        #expect(keys.beginEditingControllerHold() == true)
        #expect(keys.press(.holdSpeed, key: 1, repeating: false, stillDown: true, home: false) == .ignore)
        #expect(keys.cancelKeyboardHold() == false)
        #expect(keys.endEditingControllerHold() == true)
        #expect(keys.endEditingControllerHold() == false)
    }

    @Test func helpSwallowsRepeatsUntilKeyUpOrWindowBlur() {
        var keys = PlayerKeyRouting()
        _ = keys.press(.showKeys, key: 9, repeating: false, stillDown: true, home: true)
        #expect(keys.cancelKeyboardHold() == false)
        #expect(keys.suppressesRepeat(of: 9))
        #expect(keys.release(8) == false)
        #expect(keys.suppressesRepeat(of: 9))
        #expect(keys.release(9) == false)
        #expect(!keys.suppressesRepeat(of: 9))
        keys.changedHelp(with: 53)
        #expect(keys.cancelKeyboardHold(resigningWindow: true) == false)
        #expect(!keys.suppressesRepeat(of: 53))
    }
}
