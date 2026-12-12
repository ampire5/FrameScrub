import AppKit
import CoreImage
import FrameScrubCore
import FrameScrubSettings
import HomeChrome
import HomeScreenKit
import InfoPanelKit
import LogiHIDPP
import SettingsKit
import StashKitUI
import MouseContract

#if DEBUG
extension PlayerWindowController {
    /// Drives the real controller with a Range server and test extractor. The bench uses an isolated app bundle.
    func runWebOpenBench(origin: URL) {
        Task { @MainActor [weak self] in
            guard let self else { exit(EXIT_FAILURE) }
            func fail(_ message: String) -> Never {
                FileHandle.standardError.write(Data("web-open: \(message)\n".utf8))
                exit(EXIT_FAILURE)
            }
            @MainActor func wait(for condition: @MainActor () -> Bool) async -> Bool {
                let deadline = ContinuousClock.now + .seconds(12)
                while ContinuousClock.now < deadline {
                    if condition() { return true }
                    try? await Task.sleep(for: .milliseconds(15))
                }
                return false
            }

            let media = origin.appendingPathComponent("initial.mp4")
            var link = URLComponents()
            link.scheme = "framescrub"
            link.host = "open"
            link.queryItems = [.init(name: "url", value: media.absoluteString), .init(name: "t", value: "2")]
            guard let linkURL = link.url, let target = OpenLink.target(from: linkURL) else { fail("external link rejected") }
            (NSApp.delegate as? AppDelegate)?.application(NSApp, open: [linkURL])
            guard target.time == 2, await wait(for: { core.url == media && core.displayedFrame != nil }),
                  core.currentSeconds >= 1.9 else { fail("external link did not land") }
            core.pause()
            print("web-open: external link landed")

            let slow = origin.appendingPathComponent("slow.mp4")
            var cancellation: [OpenOutcome] = []
            benchBeginWeb(slow) { cancellation.append($0) }
            try? await Task.sleep(for: .milliseconds(150))
            guard isOpeningWeb, core.url == media, core.displayedFrame != nil,
                  benchWebStatus?.hasPrefix("Connecting") == true else { fail("preparation replaced playback or lost progress") }
            cancelWebOpen()
            guard cancellation == [.superseded], !isOpeningWeb, core.url == media, benchWebStatus == nil else { fail("cancel did not retain playback") }
            print("web-open: preparation and cancellation retained playback")

            let nonexistent = origin.appendingPathComponent("missing.mp4")
            openWebURL(nonexistent)
            guard await wait(for: { benchFailedURL == nonexistent }), core.url == media else {
                fail("an unsuccessful web request replaced playback")
            }
            print("web-open: failure retained playback and can retry")

            let page = origin.appendingPathComponent("page")
            guard let plugin = PluginOrigin(url: origin),
                  let message = PluginMessage(json: ["cmd": "open", "page": page.absoluteString, "t": 3]) else {
                fail("plugin input rejected")
            }
            pluginMessage(PluginRequest(message: message), from: plugin)
            guard await wait(for: { core.url == page && core.displayedFrame != nil }),
                  core.currentSeconds >= 2.9, core.stats?.selectedWebFormat?.videoBitrateKbps == 4200,
                  let item = RecentVideoPages.items.first(where: { $0.url == page && $0.itemID != nil }) else {
                fail("plugin page did not land with format metadata and Recent item")
            }
            openRecentVideo(item)
            guard await wait(for: { !isOpeningWeb && benchCurrentItemID == item.itemID }),
                  benchFailedURL == nil else { fail("Recent did not reopen the selected item") }
            print("web-open: plugin page and Recent use the selected video")

            core.pause()
            core.seek(toSeconds: 4)
            guard await wait(for: { core.displayedFrame == core.position }),
                  let previousStream = core.info?.url else { fail("could not prepare the reconnect position") }
            reconnectStream()
            guard await wait(for: {
                !isOpeningWeb && benchCurrentItemID == item.itemID && core.info?.url != previousStream
                    && core.displayedFrame == core.position
            }), core.isPaused, abs(core.currentSeconds - 4) < 0.1 else { fail("reconnect lost the paused frame") }
            print("web-open: reconnect refreshed the media URL and restored the paused frame")
            core.close()
            exit(EXIT_SUCCESS)
        }
    }
}
#endif
