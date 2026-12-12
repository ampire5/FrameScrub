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

extension PlayerWindowController {
    /// Run with a configured provider and a short cut containing at least two different sources.
    func runVirtualCutBench(card: String) {
        Task { @MainActor [weak self] in
            guard let self else { exit(1) }
            @MainActor func wait(timeout: TimeInterval = 20, _ condition: @MainActor () -> Bool) async -> Bool {
                let deadline = ProcessInfo.processInfo.systemUptime + timeout
                while ProcessInfo.processInfo.systemUptime < deadline {
                    if condition() { return true }
                    try? await Task.sleep(for: .milliseconds(25))
                }
                return false
            }
            func fail(_ message: String) -> Never {
                print("virtual-cut: \(message)")
                exit(1)
            }
            @MainActor func clickAnalysisMarker(at time: Double, id: String? = nil) {
                guard let window, let view = seekBar.superview, let point = seekBar.analysisMarkerPoint(at: time, id: id),
                      seekBar.hitTest(view.convert(point, from: nil)) === seekBar,
                      let click = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                          context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else {
                    fail("analysis marker missing")
                }
                seekBar.mouseDown(with: click)
            }
            windowBench.isVirtualCutBench = true
            window?.orderFrontRegardless()
            if ProcessInfo.processInfo.environment["FRAMESCRUB_CUT_CACHE_BENCH"] == "whole-cut" {
                NSApp.activate()
                window?.makeKeyAndOrderFront(nil)
            }
            if ProcessInfo.processInfo.environment["FRAMESCRUB_CUT_CACHE_BENCH"] == "analysis-provider" {
                guard await wait(timeout: 150, {
                    seekBar.analysisTimeline?.fragments.contains(where: { !$0.refined }) == true
                }), let timeline = seekBar.analysisTimeline,
                   let first = timeline.fragments.first(where: { !$0.refined && $0.range.lowerBound < core.durationSeconds }) else {
                    fail("provider did not publish a provisional marker")
                }
                revealSeekBar()
                guard await wait({ seekBar.alphaValue > 0.01 }) else { fail("analysis timeline did not become visible") }
                window?.layoutIfNeeded()
                let end = min(first.range.upperBound, core.durationSeconds)
                clickAnalysisMarker(at: first.range.lowerBound + (end - first.range.lowerBound) / 2, id: first.id)
                guard await wait({
                    core.isPaused && abs(core.currentSeconds - first.range.lowerBound) < 0.15 &&
                    core.displayedFrame == core.position
                }) else { fail("provider provisional marker did not land on the displayed source frame") }
                print("analysis-provider: provisional marker landed at \(core.currentSeconds)")
                guard await wait(timeout: 150, {
                    guard let current = seekBar.analysisTimeline, current.jobID == timeline.jobID,
                          !current.fragments.isEmpty else { return false }
                    return current.fragments.allSatisfy(\.refined)
                }) else { fail("provider did not replace the provisional results with refined markers") }
                print("analysis-provider: refined publication reached the real timeline")
                exit(0)
            }
            if ProcessInfo.processInfo.environment["FRAMESCRUB_CUT_CACHE_BENCH"] == "analysis-timeline" {
                guard await wait({ pluginAnalysisSourceID != nil && slots.pages.contains { $0.pageSource == .settings } }),
                      let sourceID = pluginAnalysisSourceID, let page = slots.pages.first(where: { $0.pageSource == .settings }),
                      let url = page.url, let origin = PluginOrigin(url: url), let window, core.durationSeconds >= 5 else {
                    fail("analysis benchmark requires a configured plugin and a local video at least five seconds long")
                }
                @MainActor func publish(_ id: String, snapshot: [String: Any]?, from publisher: PluginOrigin? = nil) {
                    let message = PluginMessage(json: ["cmd": "analysisTimeline", "sourceID": id,
                                                       "snapshot": snapshot as Any? ?? NSNull()])!
                    pluginMessage(PluginRequest(page: page.token, message: message), from: publisher ?? origin)
                }
                let snapshot: [String: Any] = [
                    "jobID": "benchmark", "covered": [[0, 1.5], [2.5, 4.5]],
                    "fragments": [["id": "first", "start": 1, "end": 2, "refined": false],
                                  ["id": "second", "start": 3, "end": 4, "refined": true]],
                ]
                revealSeekBar()
                publish("old-source", snapshot: snapshot)
                publish(sourceID, snapshot: snapshot, from: PluginOrigin(string: "https://unconfigured.invalid")!)
                guard seekBar.analysisMarkerPoint(at: 1.5) == nil else { fail("stale analysis was shown") }
                for id in 1...2 {
                    let request = PluginRequest(id: id, page: page.token, message: .analysisSourceVersion(sourceID: sourceID))
                    pluginMessage(request, from: origin)
                }
                guard pluginAnalysisVersionInFlight, benchAnalysisWaiterCount == 2,
                      await wait({ pluginAnalysisVersion != nil }),
                      pluginAnalysisVersion?.utf8.count == 16, benchAnalysisWaiterCount == 0 else {
                    fail("analysis version requests did not share a successful read")
                }
                let oldSegments = core.segmentsSeconds
                let originalCallback = seekBar.onAnalysisFragment
                var clicked: [String] = []
                seekBar.onAnalysisFragment = { fragment in
                    clicked.append(fragment.id)
                    originalCallback?(fragment)
                }
                for round in 1...3 {
                    seekBar.setFilmRevealed(round != 1, force: true)
                    let cpu = StartupTrace.threadCPU()
                    publish(sourceID, snapshot: snapshot)
                    window.layoutIfNeeded()
                    window.displayIfNeeded()
                    print("analysis-timeline: publish round \(round) CPU \(StartupTrace.threadCPU() - cpu) ms")
                    for time in [1.5, 3.5] { clickAnalysisMarker(at: time) }
                    guard clicked.suffix(2).elementsEqual(["first", "second"]), core.segmentsSeconds == oldSegments else {
                        fail("analysis marker click or segment independence failed")
                    }
                    clicked.removeAll()
                    publish(sourceID, snapshot: nil)
                    guard seekBar.analysisMarkerPoint(at: 1.5) == nil else { fail("clearing analysis left a marker") }
                }
                publish(sourceID, snapshot: snapshot)
                page.onPageReplaced?()
                guard seekBar.analysisMarkerPoint(at: 1.5) == nil else { fail("replacing the owning page left its analysis visible") }
                let step = core.durationSeconds / 2_000
                let starts = (0..<2_000).map { Double($0) * step }
                let denseSnapshot: [String: Any] = [
                    "jobID": "benchmark", "covered": starts.map { [$0, $0 + step / 2] },
                    "fragments": starts.enumerated().map { ["id": "\($0.offset)", "start": $0.element,
                                                           "end": $0.element + step / 2, "refined": $0.offset.isMultiple(of: 2)] },
                ]
                let cpu = StartupTrace.threadCPU()
                publish(sourceID, snapshot: denseSnapshot)
                window.layoutIfNeeded()
                window.displayIfNeeded()
                print("analysis-timeline: publish 2,000 intervals and markers CPU \(StartupTrace.threadCPU() - cpu) ms")
                closeCore()
                guard pluginAnalysisSourceID == nil, seekBar.analysisMarkerPoint(at: 1.5) == nil else {
                    fail("closing the source left its analysis active")
                }
                print("analysis-timeline: source and origin scope, version coalescing, both marker clicks, clear, page replacement and close passed")
                exit(0)
            }
            guard await wait({ !pluginCatalogs.isEmpty }), let catalog = pluginCatalogs.values.first,
                  let browser = home?.browser else { fail("catalog not registered") }
            let location = BrowserLocation.source(catalog.locationID)
            if ProcessInfo.processInfo.environment["FRAMESCRUB_CUT_CACHE_BENCH"] == "catalog" {
                browser.show(location, selecting: nil)
                guard await wait({ (catalog.lastListing?.entries.count ?? 0) >= 100 }),
                      let entries = catalog.lastListing?.entries else { fail("catalog needs 100 cards") }
                hideHome()
                catalog.stop()
                let ids = entries.map(\.id)
                for offset in [0, 32, 64] {
                    // End the previous batch's subscription while preserving the cached images.
                    catalog.stop()
                    let batch = Array(ids.dropFirst(offset).prefix(32))
                    var delivered = Set<String>()
                    let start = ProcessInfo.processInfo.systemUptime
                    catalog.want(batch) { id, _ in delivered.insert(id) }
                    let warm = delivered.count
                    guard await wait({ delivered.count == batch.count }) else {
                        fail("preview batch \(offset) incomplete (\(delivered.count)/\(batch.count))")
                    }
                    print("virtual-cut: previews batch=\(offset) hits=\(warm)/\(batch.count) ms=\((ProcessInfo.processInfo.systemUptime - start) * 1000)")
                }
                // Immediate responses are decoded images already in the Mac cache. Do not
                // let a refill alter the cache between the two probes.
                for offset in [0, 64] {
                    catalog.stop()
                    var warm = Set<String>()
                    catalog.want(Array(ids.dropFirst(offset).prefix(32))) { id, _ in warm.insert(id) }
                    catalog.stop()
                    print("virtual-cut: revisit previews batch=\(offset) immediate hits=\(warm.count)/32")
                }
                exit(0)
            }
            for round in 1...3 {
                browser.show(.source(HomeRecent.source), selecting: nil)
                let cpu = StartupTrace.threadCPU()
                browser.show(location, selecting: card)
                window?.layoutIfNeeded()
                window?.displayIfNeeded()
                let elapsed = StartupTrace.threadCPU() - cpu
                print("virtual-cut: File View round \(round) CPU \(elapsed) ms")
                guard await wait({ catalog.lastListing?.entries.contains(where: { $0.id == card }) == true }) else {
                    fail("card not listed")
                }
            }
            let measureCache = ProcessInfo.processInfo.environment["FRAMESCRUB_CUT_CACHE_BENCH"] == "playback"
            let toggleCatalogs = ProcessInfo.processInfo.environment["FRAMESCRUB_CUT_CACHE_BENCH"] == "catalog-toggle"
            let checkPresentation = ProcessInfo.processInfo.environment["FRAMESCRUB_CUT_CACHE_BENCH"] == "presentation"
            let checkWholeCut = ProcessInfo.processInfo.environment["FRAMESCRUB_CUT_CACHE_BENCH"] == "whole-cut"
            let originalWindowFrame = window?.frame
            let began = ProcessInfo.processInfo.systemUptime
            chooseCatalogCut(catalog, id: card, edit: false)
            if checkPresentation {
                guard await wait({ virtualCut != nil }), showsHome else {
                    fail("catalog disappeared before the cut had a picture")
                }
            }
            guard await wait({ virtualCut?.playback.activeSpan == 0 || virtualCut?.playback.failure != nil }),
                  let cut = virtualCut, cut.playback.failure == nil else { fail("first source did not open") }
            print("virtual-cut: first source wall \((ProcessInfo.processInfo.systemUptime - began) * 1_000) ms")
            guard cut.playback.timeline.spans.count > 1 else { fail("benchmark needs multiple spans") }
            let benchMode = ProcessInfo.processInfo.environment["FRAMESCRUB_CUT_CACHE_BENCH"]
            if benchMode == "film-join" {
                guard await wait({ !showsHome }), let window else { fail("cut did not open") }
                cut.playback.wantsPlayback = false
                core.pause()
                let join = cut.playback.timeline.spans[1].cutStart
                let from = join - 0.7
                let to = join + 0.7
                _ = seekVirtualCut(to: from)
                guard await wait({ cut.playback.activeSpan == 0 && cut.playback.pending == nil }),
                      abs(cut.playback.position - from) < 0.12 else { fail("could not prepare film drag") }
                seekBar.setFilmRevealed(true, force: true)
                revealSeekBar()
                window.layoutIfNeeded()
                guard let (start, end) = seekBar.cutFilmDragPoints(from: from, to: to) else {
                    fail("cut film could not project drag")
                }
                let timestamp = ProcessInfo.processInfo.systemUptime
                @MainActor func pointer(_ type: NSEvent.EventType, _ point: NSPoint, _ elapsed: Double) -> NSEvent {
                    NSEvent.mouseEvent(with: type, location: point, modifierFlags: [.option],
                        timestamp: timestamp + elapsed, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                }
                seekBar.mouseDown(with: pointer(.leftMouseDown, start, 0))
                seekBar.mouseDragged(with: pointer(.leftMouseDragged, end, 0.016))
                guard seekBar.isContinuousSeek, cut.deferredScrub?.location.spanIndex == 1 else {
                    fail("film drag did not queue the cross-source target")
                }
                seekBar.mouseUp(with: pointer(.leftMouseUp, end, 0.032))
                guard !seekBar.isContinuousSeek, cut.deferredScrub == nil,
                      await wait({ cut.playback.activeSpan == 1 && cut.playback.pending == nil &&
                                   core.displayedFrame == core.position }),
                      abs(cut.playback.position - to) < 0.12 else {
                    fail("film drag did not display the target source after release")
                }
                print("virtual-cut: film drag coalesced and flushed across a source join")
                exit(0)
            }
            if benchMode == "fragment-context" || benchMode == "fragment-edge" {
                guard await wait({ !showsHome }) else { fail("cut did not open") }
                guard let window, let point = seekBar.cutMarkerPoint(for: 1),
                      let click = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                          context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else {
                    fail("second fragment has no visible marker")
                }
                seekBar.mouseDown(with: click)
                guard await wait({
                    virtualCut == nil && benchReturnRangeID == "range-1" &&
                    openingURL == nil && core.virtualPlaybackBounds == nil && core.url != nil
                }), abs(core.currentSeconds - 2) < 0.12, core.isPaused else {
                    fail("editor did not open the selected source on the expected frame")
                }
                if benchMode == "fragment-edge" {
                    guard await wait({ seekBar.cutEdgePoint(for: .start) != nil }) else {
                        fail("original context did not expose the selected boundary")
                    }
                    @MainActor func edgeMouse(_ type: NSEvent.EventType, _ point: NSPoint) -> NSEvent {
                        NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                            context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                    }
                    for cancel in [true, false] {
                        guard let handle = seekBar.cutEdgePoint(for: .start) else { fail("boundary disappeared") }
                        let target = NSPoint(x: handle.x + (cancel ? 28 : 56), y: handle.y)
                        seekBar.mouseDown(with: edgeMouse(.leftMouseDown, handle))
                        seekBar.mouseDragged(with: edgeMouse(.leftMouseDragged, target))
                        guard core.currentSeconds > 2.02 else { fail("drag did not preview a later source frame") }
                        if cancel, !seekBar.cancelCutEdgeGesture() { fail("edge could not be cancelled") }
                        seekBar.mouseUp(with: edgeMouse(.leftMouseUp, target))
                    }
                }
                guard await wait({
                    virtualCut?.cut.revision == "second" && virtualCut?.playback.activeSpan == 0 &&
                    virtualCut?.playback.pending == nil && core.displayedFrame == core.position
                }), let returned = virtualCut,
                      abs(returned.playback.position - (benchMode == "fragment-edge" ? 0 : 0.75)) < 0.12,
                      core.isPaused else {
                    fail("return did not load the revised cut at the same source frame")
                }
                print("virtual-cut: fragment context opened and revision returned to the same source frame")
                exit(0)
            }
            if ProcessInfo.processInfo.environment["FRAMESCRUB_CUT_CACHE_BENCH"] == "fragment-info" {
                guard await wait({ !showsHome }) else { fail("cut did not open") }
                hover(0.1)
                guard await wait({ !previewView.isHidden }) else { fail("no fragment information over the cut timeline") }
                hover(nil)
                guard previewView.isHidden else { fail("fragment information did not close") }
                print("virtual-cut: fragment information appears and closes")
                exit(0)
            }
            if checkWholeCut {
                for span in cut.playback.timeline.spans.indices {
                    guard await wait({
                        cut.playback.failure != nil ||
                        windowBench.cutBenchDecodedSpans.contains(span)
                    }), cut.playback.failure == nil else {
                        print("virtual-cut: stalled span=\(String(describing: cut.playback.activeSpan)) target=\(cut.playback.position) core=\(core.positionSeconds) paused=\(core.isPaused) index=\(core.indexStatus.text)")
                        fail("did not present span \(span + 1)")
                    }
                }
                guard await wait({ !cut.playback.wantsPlayback }), cut.playback.failure == nil,
                      cut.playback.activeSpan == cut.playback.timeline.spans.indices.last,
                      windowBench.cutBenchOutsideFrames == 0 else {
                    print("virtual-cut: end time=\(cut.playback.position) playing=\(cut.playback.wantsPlayback) outside=\(windowBench.cutBenchOutsideFrames) early posters=\(windowBench.cutBenchEarlyPosters.count)")
                    fail("cut did not finish cleanly")
                }
                print("virtual-cut: all \(cut.playback.timeline.spans.count) spans reached the renderer and playback stopped; early posters=\(windowBench.cutBenchEarlyPosters.count) landing hits=\(windowBench.cutBenchLandingHits)")
                exit(0)
            }
            if checkPresentation {
                guard await wait({ windowBench.cutBenchPresented >= 1 }), !showsHome else { fail("first cut picture not presented") }
                let timeline = NSAccessibility.unignoredChildren(from: [seekBar]).compactMap { $0 as? NSView }
                    .first { $0.accessibilityRole() == .slider }
                guard timeline?.accessibilityLabel() == "Virtual cut timeline" else { fail("cut timeline is not identified") }
            }
            let livePageTokens = toggleCatalogs ? Set(slots.pages.map(\.token)) : []
            if measureCache || toggleCatalogs {
                guard await wait({ windowBench.cutBenchPresented >= 1 }) else { fail("first source not presented") }
                if toggleCatalogs {
                    var config = globalConfig
                    config.externalCatalogs = false
                    applyConfig(config)
                    guard pluginCatalogs.isEmpty, homeSource?.catalogs.isEmpty == true,
                          catalog.lastListing == nil,
                          Set(slots.pages.map(\.token)) == livePageTokens else {
                        fail("disabling catalogs retained sources or replaced pages")
                    }
                } else {
                    removePluginCatalog(catalog.page)
                }
            }
            let crossing = ProcessInfo.processInfo.systemUptime
            guard await wait({ cut.playback.activeSpan == 1 || cut.playback.failure != nil }),
                  cut.playback.failure == nil else { fail("playback did not cross the join") }
            print("virtual-cut: crossed join after \((ProcessInfo.processInfo.systemUptime - crossing) * 1_000) ms")
            if let boundary = windowBench.virtualCutBenchBoundary {
                print("virtual-cut: boundary to source ready \((ProcessInfo.processInfo.systemUptime - boundary) * 1_000) ms")
            }
            if checkPresentation {
                guard await wait({ windowBench.cutBenchPresented >= 2 }), window?.frame == originalWindowFrame else {
                    fail("second cut picture not presented in the original window frame")
                }
                guard videoView.zoomPan.isAtFit else { fail("cut picture is zoomed") }
                guard await wait({ seekBar.hasCutPoster(0) && seekBar.hasCutPoster(1) }) else {
                    fail("filmstrip lost a source's thumbnail at the join")
                }
                print("virtual-cut: both fragments have thumbnails in the same window")
                if cut.playback.wantsPlayback {
                    _ = seekVirtualCut(to: cut.playback.timeline.duration - 0.25)
                    guard await wait({ !cut.playback.wantsPlayback }) else { fail("cut did not stop at its end") }
                }
                guard windowBench.cutBenchOutsideFrames == 0, cut.playback.activeSpan == 1 else {
                    fail("played frames outside the saved spans or looped without being asked")
                }
            }
            if measureCache {
                guard await wait({ windowBench.cutBenchPresented == windowBench.cutBenchRequest }),
                      pluginCatalogs[catalog.page] == nil else { fail("join did not play without the catalog") }
                print("virtual-cut: native join played while plugin catalog was unregistered")
            }
            if toggleCatalogs {
                guard virtualCut === cut, pluginCatalogs.isEmpty else { fail("disabled catalog affected the open cut") }
                var config = globalConfig
                config.externalCatalogs = true
                applyConfig(config)
                guard let restored = pluginCatalogs[catalog.page], restored !== catalog,
                      restored.locationID == catalog.locationID,
                      Set(slots.pages.map(\.token)) == livePageTokens else {
                    fail("catalog did not return from its live page's registration")
                }
                showHome()
                guard browser.location == location,
                      await wait({ restored.lastListing?.entries.contains(where: { $0.id == card }) == true }) else {
                    fail("restored catalog did not list its cards")
                }
                config.externalCatalogs = false
                applyConfig(config)
                slots.page(withToken: catalog.page)?.onPageReplaced?()
                config.externalCatalogs = true
                applyConfig(config)
                guard pluginCatalogs[catalog.page] == nil else { fail("re-enabled a catalog from a replaced page") }
                print("virtual-cut: live catalog toggle, retained playback and page replacement passed")
                exit(0)
            }
            cut.playback.wantsPlayback = false
            core.pause()
            _ = seekVirtualCut(to: 0.25)
            guard await wait({ cut.playback.activeSpan == 0 && cut.playback.pending == nil }),
                  cut.playback.failure == nil else { fail("seek back across join failed") }
            if measureCache {
                let join = cut.playback.timeline.spans[1].cutStart
                guard await wait({ windowBench.cutBenchPresented == windowBench.cutBenchRequest }) else { fail("A return was not presented") }
                for time in [join + 0.2, 0.25, join + 0.3, 0.35] {
                    _ = seekVirtualCut(to: time)
                    let request = windowBench.cutBenchRequest
                    guard await wait({ windowBench.cutBenchPresented == request || cut.playback.failure != nil }),
                          cut.playback.failure == nil else { fail("settled seek was not presented") }
                }
                let beforeBurst = windowBench.cutBenchOpenStarts
                for n in 0..<20 {
                    _ = seekVirtualCut(to: (n.isMultiple(of: 2) ? join : 0) + 0.4 + Double(n) * 0.03, continuous: true)
                    try? await Task.sleep(for: .milliseconds(12))
                }
                let request = windowBench.cutBenchRequest
                guard await wait({ windowBench.cutBenchPresented == request || cut.playback.failure != nil }),
                      cut.playback.activeSpan == 0, cut.playback.failure == nil else { fail("latest rapid seek did not win") }
                print("virtual-cut: 20 rapid seeks settled, burst opens=\(windowBench.cutBenchOpenStarts - beforeBurst), total opens=\(windowBench.cutBenchOpenStarts), superseded opens=\(windowBench.cutBenchSuperseded), warm reused=\(windowBench.cutBenchWarmReused)/\(windowBench.cutBenchWarmStarts)")
                let beforeCross = windowBench.cutBenchOpenStarts
                for n in 0..<21 {
                    _ = seekVirtualCut(to: (n.isMultiple(of: 2) ? join : 0) + 0.2 + Double(n) * 0.025, continuous: true)
                    try? await Task.sleep(for: .milliseconds(12))
                }
                flushVirtualScrubOpen()  // pointer-up
                let finalRequest = windowBench.cutBenchRequest
                guard await wait({ windowBench.cutBenchPresented == finalRequest || cut.playback.failure != nil }),
                      cut.playback.activeSpan == 1, cut.playback.failure == nil else { fail("cross-source release did not win") }
                print("virtual-cut: 21 rapid seeks and release, burst opens=\(windowBench.cutBenchOpenStarts - beforeCross)")
                restoreBenchCatalog(catalog)
            }
            showHome()
            guard browser.location == location else { fail("did not return to File View catalog") }
            print("virtual-cut: passed")
            exit(0)
        }
    }
}
