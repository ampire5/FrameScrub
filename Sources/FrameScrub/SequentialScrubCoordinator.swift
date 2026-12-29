import FrameScrubCore

/// One window's pending device input. The window applies decisions; VideoView identifies its own replies.
@MainActor
struct SequentialScrubCoordinator {
    struct Input {
        let source: MouseHaptics.Source
        let ticks: Bool
        var fresh: Bool
    }

    enum Move {
        case present(Int, Input)
        case jump(Int, Input)
    }

    private var distance = SequentialScrub()
    private var input: Input?

    mutating func offer(_ frames: Int, limit: Int, input: Input, ready: (Int) -> Bool) -> Move? {
        var input = input
        input.fresh = input.fresh || self.input?.fresh == true
        if let frames = distance.offer(frames, limit: limit) {
            cancel()
            return .jump(frames, input)
        }
        self.input = input
        return next(ready: ready)
    }

    mutating func complete(_ result: VideoView.ScrubPresentationResult, ready: (Int) -> Bool) -> Move? {
        guard distance.waitingForPresentation, let input else { return nil }
        switch result {
        case .cancelled:
            cancel()
            return nil
        case .failed:
            let remaining = distance.finishFailedStep()
            cancel()
            return remaining != 0 ? .jump(remaining, input) : nil
        case .presented:
            distance.finishStep()
            return next(ready: ready)
        }
    }

    @discardableResult
    mutating func cancel() -> Bool {
        guard input != nil else { return false }
        distance = SequentialScrub()
        input = nil
        return true
    }

    private mutating func next(ready: (Int) -> Bool) -> Move? {
        guard !distance.waitingForPresentation, let input else { return nil }
        switch distance.beginStep(nextFrameReady: ready) {
        case nil:
            self.input = nil
            return nil
        case let .jump(frames):
            cancel()
            return .jump(frames, input)
        case let .present(direction):
            self.input?.fresh = false
            return .present(direction, input)
        }
    }
}

#if DEBUG
extension SequentialScrubCoordinator {
    static func verify() {
        var scrub = SequentialScrubCoordinator()
        let mouse = Input(source: .mouse, ticks: true, fresh: true)
        let ready: (Int) -> Bool = { _ in true }
        guard case let .present(1, first)? = scrub.offer(3, limit: 3, input: mouse, ready: ready), first.fresh,
              case let .jump(2, rest)? = scrub.complete(.failed, ready: ready), rest.ticks, !rest.fresh,
              scrub.complete(.failed, ready: ready) == nil else {
            preconditionFailure("A rejected frame must spend its distance and freshness only once")
        }
        _ = scrub.offer(3, limit: 3, input: mouse, ready: ready)
        scrub.cancel()
        precondition(scrub.complete(.failed, ready: ready) == nil, "A cancelled burst must ignore a late reply")
        guard case .present(-1, _)? = scrub.offer(-1, limit: 3, input: mouse, ready: ready),
              scrub.complete(.cancelled, ready: ready) == nil,
              scrub.complete(.presented, ready: ready) == nil else {
            preconditionFailure("A new burst must start independently and stop on view cancellation")
        }
        print("sequential scrub coordinator: rejected, cancelled and late replies passed")
    }
}
#endif
