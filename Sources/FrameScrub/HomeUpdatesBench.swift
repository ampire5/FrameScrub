import AppKit
import FrameScrubCore
import HomeScreenKit
import HomeScreenModel

/// A fresh video learns its duration after its card appears. That update must not put the card back in the pool.
@MainActor enum HomeUpdatesBench {
    static func run() -> Never {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 30) {
            FileHandle.standardError.write(Data("home-updates: benchmark did not finish within 30 seconds\n".utf8))
            exit(1)
        }
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = temporary.appendingPathComponent("folder")
        let checkCover = CommandLine.arguments.contains("--verify-cover")
        let videos = (0..<(checkCover ? 28 : 5)).map { folder.appendingPathComponent("video-\($0).mp4") }
        let damaged = folder.appendingPathComponent("z-damaged.mp4")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for video in videos {
                try FileManager.default.copyItem(at: URL(fileURLWithPath: "Tests/Fixtures/withaudio_gop25.mp4"), to: video)
            }
            if checkCover {
                try FileManager.default.copyItem(at: folder, to: temporary.appendingPathComponent("other"))
            } else { try Data().write(to: damaged) }
        } catch {
            FileHandle.standardError.write(Data("home-updates: cannot prepare fixture: \(error)\n".utf8))
            exit(2)
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        app.finishLaunching()
        let store = ThumbnailStore(directory: temporary.appendingPathComponent("recent"))
        let unreadable = UnreadableFiles()
        let source = FrameScrubHomeSource(folderSorts: FolderSorts(url: nil), defaultSort: { .standard },
                                         recentURLs: { videos }, resumeStore: ResumeStore(url: temporary.appendingPathComponent("resume.json")),
                                         thumbnails: store, thumbnailer: RecentThumbnailer(store: store),
                                         stashPage: { nil }, hasStash: { false }, unreadable: unreadable)
        let home = HomeView(source: source)
        source.view = home.browser
        source.configureStartPage(in: home)
        home.browser.useGridToolbar()
        home.usesPreviewTabs = true
        home.fileTabsEnabled = true
        home.browser.setVideoDetailsMenu(NSMenu())
        home.browser.configureVideoCards(MediaPresentation.allCases.map { ($0.symbol, $0.rawValue, $0.tip) },
                                         selected: 0, choose: { _ in })
        home.browser.files = .videos
        home.browser.names = .below
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 1000, height: 700),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.autorecalculatesKeyViewLoop = true
        window.contentView = home
        window.setContentSize(NSSize(width: 1000, height: 700))
        window.toolbar = home.browser.nsToolbar
        home.browser.show(.folder(temporary), selecting: nil)
        window.makeKeyAndOrderFront(nil)
        app.activate()
        Task { @MainActor in
            if checkCover {
                window.level = .floating
                window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
                window.orderFrontRegardless()
                try? await Task.sleep(for: .milliseconds(200))
                let boards = HomeStoryboards()
                let browser = home.browser
                browser.usesMetalPosters = true
                boards.install(browser, source: source)
                boards.choose(.cover, persist: false)
                browser.cardSize = 232
                window.setContentSize(NSSize(width: 1540, height: 1020))
                let a = FileTabSession.Tab(id: UUID(), folder: folder, selection: nil, anchor: nil)
                let other = temporary.appendingPathComponent("other")
                let b = FileTabSession.Tab(id: UUID(), folder: other, selection: nil, anchor: nil)
                home.restoreFileTabSession(FileTabSession(tabs: [a, b], selectedID: a.id))
                await verifyCover(home, boards, a.id, b.id)
            }
            let cpu = StartupTrace.threadCPU()
            // Navigate while the parent's folder-cover work and listing cancellation can still be finishing.
            try? await Task.sleep(for: .milliseconds(100))
            home.browser.show(.folder(folder), selecting: nil)
            @MainActor func firstCard(_ view: NSView) -> NSView? {
                if String(describing: type(of: view)) == "PhotoCard", !view.isHidden { return view }
                return view.subviews.lazy.compactMap(firstCard).first
            }
            window.layoutIfNeeded()
            let controls = home.browser.subviews.filter { !$0.isHidden && $0.identifier?.rawValue.hasPrefix("home.") == true }
            guard ["history", "aspect", "previews", "sort", "zoom"].allSatisfy({ name in
                controls.contains { $0.identifier?.rawValue == "home." + name && !$0.visibleRect.isEmpty }
            }), let scroll = home.browser.subviews.compactMap({ $0 as? NSScrollView }).first,
                  controls.allSatisfy({ $0.frame.minY >= scroll.frame.maxY - 1 }),
                  window.toolbar?.items.contains(where: { $0.view is NSPathControl }) == true else {
                FileHandle.standardError.write(Data("home-updates: grid toolbar placement failed \(controls.map { ($0.identifier, $0.frame) })\n".utf8))
                exit(1)
            }
            var card: NSView?
            for _ in 0..<100 {
                card = firstCard(home)
                if card != nil { break }
                try? await Task.sleep(for: .milliseconds(20))
            }
            guard let card else {
                FileHandle.standardError.write(Data("home-updates: card never appeared\n".utf8))
                exit(1)
            }
            var hides = 0
            let observation = card.observe(\.isHidden, options: [.new]) { _, change in
                if change.newValue == true { MainActor.assumeIsolated { hides += 1 } }
            }
            try? await Task.sleep(for: .seconds(2))
            let facts = await Task.detached(priority: .utility) {
                FileFactsStore.shared.facts(for: videos)
            }.value
            observation.invalidate()
            @MainActor func cardCount(_ view: NSView) -> Int {
                (String(describing: type(of: view)) == "PhotoCard" && !view.isHidden ? 1 : 0)
                    + view.subviews.reduce(0) { $0 + cardCount($1) }
            }
            let skippedDamaged = unreadable.contains(damaged, date: nil, size: 0) && cardCount(home) == 5
            source.pauseThumbs(true, in: .folder(folder))
            let pausedFile = folder.appendingPathComponent("paused.mp4")
            try? FileManager.default.copyItem(at: videos[0], to: pausedFile)
            try? await Task.sleep(for: .seconds(1))
            let pausedFacts = await Task.detached(priority: .utility) { FileFactsStore.shared.facts(for: [pausedFile]) }.value
            let stayedPaused = pausedFacts.isEmpty && cardCount(home) == 6
            source.pauseThumbs(false, in: .folder(folder))
            try? await Task.sleep(for: .seconds(1))
            let resumedFacts = await Task.detached(priority: .utility) { FileFactsStore.shared.facts(for: [pausedFile]) }.value
            let resumed = !resumedFacts.isEmpty
            try? FileManager.default.removeItem(at: pausedFile)
            try? await Task.sleep(for: .seconds(1))
            source.pauseThumbs(true, in: .folder(folder))
            let nested = folder.appendingPathComponent("nested")
            let coverVideo = nested.appendingPathComponent("video.mp4")
            try? FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
            try? FileManager.default.copyItem(at: videos[0], to: coverVideo)
            try? await Task.sleep(for: .seconds(1))
            let coverFacts = await Task.detached(priority: .utility) { FileFactsStore.shared.facts(for: [coverVideo]) }.value
            let coverPaused = coverFacts.isEmpty
            source.pauseThumbs(false, in: .folder(folder))
            try? await Task.sleep(for: .seconds(1))
            let coverResumed = await Task.detached(priority: .utility) {
                ThumbnailStore(directory: ThumbnailStore.defaultDirectory.appendingPathComponent("posters"), limit: 2000,
                               maxSide: ThumbnailStore.configuredSide(poster: true)).has(coverVideo)
            }.value
            try? FileManager.default.removeItem(at: nested)
            try? await Task.sleep(for: .seconds(1))
            let automatic = folder.appendingPathComponent("automatic.mp4")
            try? FileManager.default.copyItem(at: videos[0], to: automatic)
            try? await Task.sleep(for: .seconds(1))
            let addedAutomatically = cardCount(home) == 6
            try? FileManager.default.removeItem(at: automatic)
            try? await Task.sleep(for: .seconds(1))
            let removedAutomatically = cardCount(home) == 5
            try? FileManager.default.removeItem(at: damaged)
            try? FileManager.default.copyItem(at: videos[0], to: damaged)
            try? await Task.sleep(for: .seconds(1))
            let repairedVisible = cardCount(home) == 6
            try? FileManager.default.removeItem(at: damaged)
            try? await Task.sleep(for: .seconds(1))
            // Refresh still works with event delivery paused (the keyboard's source action).
            source.setWatchingVisible(false)
            try? FileManager.default.copyItem(at: videos[0], to: automatic)
            source.refresh()
            try? await Task.sleep(for: .seconds(1))
            let refreshed = cardCount(home) == 6
            source.setWatchingVisible(true)
            home.isHidden = true
            home.isParked = true
            source.stopImages()
            let added = folder.appendingPathComponent("video-added.mp4")
            do { try FileManager.default.copyItem(at: videos[0], to: added) }
            catch { exit(2) }
            try? await Task.sleep(for: .milliseconds(100))
            home.isParked = false
            home.isHidden = false
            home.browser.show(.folder(folder), selecting: videos[0].path)
            try? await Task.sleep(for: .seconds(1))
            let returnedCount = cardCount(home)
            @MainActor func buttons(_ view: NSView) -> [NSButton] {
                if let button = view as? NSButton { return [button] }
                return view.subviews.flatMap { buttons($0) }
            }
            guard let original = home.selectedFileTabID,
                  let add = buttons(home).first(where: { $0.toolTip == "New Tab" }) else { exit(1) }
            let startCPU = StartupTrace.threadCPU()
            add.performClick(nil)
            window.layoutIfNeeded()
            print(String(format: "home-updates: first start %.2f ms CPU", StartupTrace.threadCPU() - startCPU))
            guard let newID = home.selectedFileTabID, original != newID,
                  let start = home.browser.subviews.compactMap({ $0 as? HomeStartPage }).first,
                  home.browser.location == HomeStartPage.location, !start.isHidden else { exit(1) }
            try? await Task.sleep(for: .milliseconds(350))
            guard let tabs = home.browser.subviews.compactMap({ $0 as? MissionTabStrip }).first,
                  abs(tabs.frame.minY - start.frame.maxY) < 1 else {
                FileHandle.standardError.write(Data("home-updates: stale grid space above start page\n".utf8))
                exit(1)
            }
            if let path = ProcessInfo.processInfo.environment["FRAME_START_SHOT"] {
                let capture = Process()
                capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                capture.arguments = ["-x", "-o", "-l", String(window.windowNumber), path]
                try? capture.run()
                while capture.isRunning { try? await Task.sleep(for: .milliseconds(20)) }
            }
            let actions = buttons(start)
            guard let recent = actions.first(where: { $0.title == "Recent" }),
                  let files = actions.first(where: { $0.title == "Files" }),
                  let continueVideo = actions.first(where: { $0.toolTip == videos.first?.path }) else { exit(1) }
            var played: URL?
            source.onOpen = { url, _, _ in played = url }
            continueVideo.performClick(nil)
            guard played == videos.first else { exit(1) }
            recent.performClick(nil)
            guard home.browser.location == .source(HomeRecent.source), home.selectedFileTabID == newID else { exit(1) }
            home.browser.goBack()
            guard home.browser.location == HomeStartPage.location else { exit(1) }
            files.performClick(nil)
            guard home.browser.location == .places, home.selectFileTab(original), home.browser.location == .folder(folder),
                  home.selectFileTab(newID), home.browser.location == .places else { exit(1) }
            home.browser.goBack()
            guard home.browser.location == HomeStartPage.location else { exit(1) }
            for round in 1...3 {
                let opening = StartupTrace.threadCPU()
                recent.performClick(nil)
                window.layoutIfNeeded()
                let returning = StartupTrace.threadCPU()
                home.browser.goBack()
                window.layoutIfNeeded()
                let end = StartupTrace.threadCPU()
                guard home.browser.location == HomeStartPage.location, !start.isHidden else { exit(1) }
                print(String(format: "home-updates: round %d recent %.2f start %.2f ms CPU", round, returning - opening, end - returning))
            }
            print("home-updates: new tab, continue, recent, files, back and tab restore PASS")
            source.stopImages()
            try? FileManager.default.removeItem(at: temporary)
            let complete = facts.count == videos.count && facts.values.allSatisfy { $0.duration != nil }
            print("home-updates: durations learned=\(facts.count)/\(videos.count), card hidden=\(hides)")
            print("home-updates: empty skipped=\(skippedDamaged), auto add=\(addedAutomatically), auto remove=\(removedAutomatically), refresh=\(refreshed)")
            print("home-updates: pause respected=\(stayedPaused), resumed=\(resumed), repaired visible=\(repairedVisible)")
            print("home-updates: folder cover paused=\(coverPaused), folder cover resumed=\(coverResumed)")
            print("home-updates: cards after return=\(returnedCount), expected=7")
            print(String(format: "home-updates: %.1f ms main-thread CPU", StartupTrace.threadCPU() - cpu))
            exit(complete && hides == 0 && skippedDamaged && stayedPaused && resumed && coverPaused && coverResumed && repairedVisible
                 && addedAutomatically && removedAutomatically && refreshed && returnedCount == 7 ? 0 : 1)
        }
        app.run()
        exit(2)
    }

    private static func verifyCover(_ home: HomeView, _ boards: HomeStoryboards, _ a: UUID, _ b: UUID) async -> Never {
        let browser = home.browser
        // A covered window suspends delivery. Drive the same viewport explicitly in that case.
        let covered = home.window?.occlusionState.contains(.visible) != true
        if covered { browser.onPreviewViewport = nil }
        func viewport() -> [String] {
            let ids = browser.visibleIDs
            if covered { boards.update(ids.compactMap { browser.pilotEntry($0) }) }
            return ids
        }
        func ready() async -> [String: CGRect] {
            for _ in 0..<300 {
                try? await Task.sleep(for: .milliseconds(20))
                let ids = viewport()
                let covers = boards.benchCovers
                if ids.count > 16, ids.allSatisfy({ covers[$0] != nil && browser.previewPicture($0) != nil }) {
                    return Dictionary(uniqueKeysWithValues: ids.map { ($0, browser.previewRect($0)!) })
                }
            }
            print("Cover grid did not settle")
            exit(1)
        }
        let first = await ready()
        home.selectFileTab(b)
        let second = await ready()
        for id in browser.visibleIDs.suffix(10) {
            let before = boards.benchCovers
            browser.onPreviewPointer?(id, 0.1)
            browser.onPreviewPointer?(id, 0.6)
            try? await Task.sleep(for: .milliseconds(300))
            let after = boards.benchCovers
            guard before[id] != nil, after[id] == nil,
                  before.allSatisfy({ $0.key == id || after[$0.key] === $0.value }) else {
                print("Cover skim failed or changed a neighbour")
                exit(1)
            }
            browser.onPreviewPointer?(id, nil)
        }
        for (tab, expected) in [(a, first), (b, second), (a, first)] {
            let start = StartupTrace.threadCPU()
            home.selectFileTab(tab)
            print("Cover tab switch CPU \(StartupTrace.threadCPU() - start)")
            for _ in 0..<15 {
                try? await Task.sleep(for: .milliseconds(16))
                let ids = viewport()
                let covers = boards.benchCovers
                guard ids.count == expected.count, ids.allSatisfy({
                    covers[$0]?.superlayer != nil && browser.previewPicture($0) != nil && browser.previewRect($0) == expected[$0]
                }) else {
                    print("Cover changed on tab return: \(covers.count) of \(expected.count)")
                    exit(1)
                }
            }
        }
        print("Cover: \(first.count) + \(second.count) cards, 10 skims, 3 returns passed (covered=\(covered))")
        exit(0)
    }
}
