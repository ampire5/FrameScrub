public enum VideoSyncMode: String, Sendable {
    case audio
    case displayResample = "display-resample"
}

/// The current refresh and the next predicted refresh, in host time.
public struct PlaybackRefresh: Sendable {
    public let timestamp: Double
    public let targetTimestamp: Double

    public init(timestamp: Double, targetTimestamp: Double) {
        self.timestamp = timestamp
        self.targetTimestamp = targetTimestamp
    }
}

/// Assigns whole source frames to display slots. Audio follows that timeline with a small tempo correction.
struct DisplayPlaybackSync {
    struct Timing {
        let frame: Int
        let seconds: Double
        let videoRate: Double
        let audioRate: Double
        let refreshesPerFrame: Int
        let audioError: Double?
    }

    private struct Timeline {
        let firstFrame: Int
        let firstMediaTime: Double
        let frameDuration: Double
        var refreshTime: Double
        var slots = 0
        var audioCorrection = 0.0
        var nextAudioCheck: Double
    }

    private var period = 0.0
    private var stableSamples = 0
    private var timeline: Timeline?

    mutating func reset() { self = Self() }

    mutating func update(refresh: PlaybackRefresh, frameDuration: Double, mediaTime: Double, frame: Int,
                         audioTime: Double?) -> Timing? {
        let target = refresh.targetTimestamp
        let interval = target - refresh.timestamp
        guard interval.isFinite, interval > 0 else { reset(); return nil }
        // A 0.05% window distinguishes 59.94 from 60 while accepting the display link's timestamp rounding.
        if abs(interval - period) > interval * 0.0005 {
            reset()
            period = interval
        }
        // Require a short run of stable refreshes before changing either clock.
        if stableSamples < 8 { stableSamples += 1 }
        guard stableSamples == 8 else { return nil }

        // Match a whole number of refreshes per frame within mpv's default 1% speed allowance.
        let ratio = frameDuration / period
        guard (0.99...5.05).contains(ratio) else { timeline = nil; return nil }
        let refreshesPerFrame = Int(ratio.rounded())
        let videoRate = ratio / Double(refreshesPerFrame)
        guard abs(videoRate - 1) <= 0.01 else { timeline = nil; return nil }

        let existing = timeline.flatMap { previous in
            previous.frameDuration == frameDuration && abs(target - previous.refreshTime) <= 0.5 ? previous : nil
        }
        var state = existing ?? Timeline(firstFrame: frame, firstMediaTime: mediaTime, frameDuration: frameDuration,
                                         refreshTime: target, nextAudioCheck: target + 0.25)
        let elapsed = target - state.refreshTime
        let steps = max(0, Int((elapsed / period).rounded()))
        state.slots += steps
        state.refreshTime += Double(steps) * period
        // Follow slow changes in display phase while ignoring individual late callbacks.
        let phaseError = target - state.refreshTime
        if steps > 0, abs(phaseError) < period / 4 { state.refreshTime += phaseError / 8 }

        let seconds = state.firstMediaTime + Double(state.slots) * frameDuration / Double(refreshesPerFrame)
        var audioError: Double?
        if target >= state.nextAudioCheck {
            state.nextAudioCheck = target + 0.25
            if let audioTime {
                let error = seconds - audioTime
                audioError = error
                // A 1 ms dead band and a five-second correction horizon damp audio timestamp jitter.
                // The additional rate correction is bounded to mpv's default 0.125%.
                let correction = abs(error) <= 0.001 ? 0 : min(max(error / 5, -0.00125), 0.00125)
                state.audioCorrection += (correction - state.audioCorrection) / 4
            } else {
                state.audioCorrection = 0
            }
        }
        timeline = state
        return Timing(frame: state.firstFrame + state.slots / refreshesPerFrame, seconds: seconds,
                      videoRate: videoRate, audioRate: videoRate * (1 + state.audioCorrection),
                      refreshesPerFrame: refreshesPerFrame, audioError: audioError)
    }
}
