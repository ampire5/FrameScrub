import Foundation

/// One window's scene commands. Keep the decoder and its verified keyframes for
/// the open file, but give each burst of presses its own progress and lifetime.
@MainActor
package final class SceneNavigation {
    package enum Event {
        case searching(direction: Int, count: Int)
        case finished(direction: Int, result: SceneSearch.Result)
    }

    private struct Request {
        let direction: Int
        let count: Int
        var retries = 0
    }

    private let player: PlayerCore
    private let report: (Event) -> Void
    private var search: SceneSearch?
    private var pending: Request?
    private var generation = 0
    private var progressDelay: DispatchWorkItem?

    package init(player: PlayerCore, report: @escaping (Event) -> Void) {
        self.player = player
        self.report = report
    }

    isolated deinit {
        progressDelay?.cancel()
        search?.close()
    }

    package var statusText: String? { search?.statusText }

    package func updateIndex(_ index: FrameIndex) { search?.updateIndex(index) }

    package func apply(_ config: Config) {
        search?.threshold = config.sceneThreshold
        search?.lookahead = config.sceneLookahead
        search?.checkTime = config.sceneCheckTime
        search?.searchTime = config.sceneSearchTime
    }

    package func step(_ direction: Int) {
        guard let search = currentSearch() else { return }
        if let pending, pending.direction != direction { cancel() }
        let continuing = pending != nil
        let request = Request(direction: direction, count: (pending?.count ?? 0) + 1)
        find(request, using: search)
        if !continuing {
            // Repeated presses and retries share the original deadline.
            let work = DispatchWorkItem { [weak self] in
                self?.progressDelay = nil
                self?.showProgress()
            }
            progressDelay = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
        } else if progressDelay == nil {
            showProgress()
        }
    }

    /// A competing seek cancels pending presses but leaves the file's looks reusable.
    package func cancel() {
        guard let pending else { return }
        search?.cancel()
        finish(pending, result: .cancelled)
    }

    /// Only wait when a permanent file delete must follow immediately.
    package func close(waitForTheDecoder: Bool = false) {
        cancel()
        search?.close(wait: waitForTheDecoder)
        search = nil
    }

    private func currentSearch() -> SceneSearch? {
        if let search { return search }
        guard let index = player.index, let info = player.info else { return nil }
        let config = player.config
        let search = SceneSearch(url: info.url, index: index, rotationClockwise: info.rotationClockwise,
                                 readCache: player.readCache, threshold: config.sceneThreshold,
                                 lookahead: config.sceneLookahead, checkTime: config.sceneCheckTime,
                                 searchTime: config.sceneSearchTime, preferHardware: config.hwdec.prefersHardware)
        self.search = search
        return search
    }

    private func showProgress() {
        guard let pending else { return }
        report(.searching(direction: pending.direction, count: pending.count))
    }

    private func find(_ request: Request, using search: SceneSearch) {
        pending = request
        generation += 1
        let token = generation
        search.find(from: player.position, direction: request.direction, scenes: request.count) { [weak self] result in
            MainActor.assumeIsolated { self?.receive(result, token: token) }
        }
    }

    private func receive(_ result: SceneSearch.Result, token: Int) {
        guard token == generation, var request = pending, let search else { return }
        if case let .found(frame) = result {
            // Playback may have passed the target. Retry the entire burst from the new position.
            switch SceneJumpPolicy.decide(found: frame, direction: request.direction,
                                          currentPosition: player.position, retries: request.retries) {
            case .jump: break
            case .searchAgain:
                request.retries += 1
                find(request, using: search)
                return
            case .noScene:
                finish(request, result: .none)
                return
            }
        }
        finish(request, result: result)
    }

    private func finish(_ request: Request, result: SceneSearch.Result) {
        pending = nil
        progressDelay?.cancel()
        progressDelay = nil
        report(.finished(direction: request.direction, result: result))
    }
}
