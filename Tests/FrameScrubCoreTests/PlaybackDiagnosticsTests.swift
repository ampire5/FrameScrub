import Foundation
import Testing
@testable import FrameScrubCore

@Suite struct PlaybackDiagnosticsTests {
    @Test func disabledAndRelativePathsNeverCreateARecorder() async {
        for environment in [[:], ["FRAMESCRUB_PIPELINE_REPORT": "relative.json"]] {
            let diagnostics = PlaybackDiagnostics(environment: environment)
            #expect(diagnostics.recorder == nil)
            diagnostics.record("test", 1, group: "test")
            await withCheckedContinuation { continuation in diagnostics.flush { continuation.resume() } }
        }
    }

#if !FRAMESCRUB_NO_DIAGNOSTICS
    @Test func explicitReportCreatesOneBoundedRecorderAndFlushes() async throws {
        let file = makeTemporaryDirectory().appendingPathComponent("pipeline.json")
        let diagnostics = PlaybackDiagnostics(environment: ["FRAMESCRUB_PIPELINE_REPORT": file.path])
        for i in 0..<18 { diagnostics.record("latency", Double(i), group: "group-\(i)") }
        await withCheckedContinuation { continuation in diagnostics.flush { continuation.resume() } }
        let json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let groups = try #require(json["groups"] as? [String: Any])
        #expect(groups.count == 16)
        #expect(groups["group-1"] == nil)
        #expect(groups["group-17"] != nil)
    }
#endif

    @Test func frameTraceKeepsJoinableStagesAndReportsOverflow() async throws {
        let destination = makeTemporaryDirectory().appendingPathComponent("trace.json")
        let trace = PlaybackFrameTrace(destination: destination, capacity: 4)
        let refresh = try #require(trace.record(.refresh(timestamp: 1, target: 1.016, width: 6144, height: 3172,
                                                            visible: true), at: 1.001))
        let arrival = try #require(trace.record(.arrival(frame: 42, pts: 1001, playing: true), at: 1.002))
        let render = try #require(trace.record(.renderBegin(arrival: arrival, refresh: refresh), at: 1.003))
        trace.record(.present(render: render, displayedAt: 0), at: 1.04)
        #expect(trace.record(.resetView, at: 1.05) == nil)

        await withCheckedContinuation { continuation in trace.flush { continuation.resume() } }
        let report = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: destination)) as? [String: Any])
        let records = try #require(report["records"] as? [[String: Any]])
        #expect(report["dropped"] as? Int == 1)
        #expect(records.compactMap { $0["id"] as? Int } == [refresh, arrival, render, render + 1])
        let event = try #require(records.last?["event"] as? [String: [String: Any]])
        #expect(event["present"]?["render"] as? Int == render)
        #expect(event["present"]?["displayedAt"] as? Double == 0)
    }

    @Test func boundedSamplesKeepLifetimeCountsAndRecentPercentiles() {
        var samples = DiagnosticSamples(capacity: 3)
        for x in [1.0, 2, 3, 40, 50] { samples.add(x) }
        samples.add(.nan)
        let s = samples.summary()
        #expect(s.count == 5)
        #expect(s.retained == 3)
        #expect(s.over20 == 2)
        #expect(s.p50 == 40)
        #expect(s.p95 == 50)
    }

    @Test func frameTraceSeparatesSchedulingAndActualPresentation() async throws {
        let destination = makeTemporaryDirectory().appendingPathComponent("trace.json")
        let trace = PlaybackFrameTrace(destination: destination)
        let arrival = try #require(trace.record(.arrival(frame: 42, pts: 1001, playing: true), at: 1.0))
        let render = try #require(trace.record(.renderBegin(arrival: arrival, refresh: nil), at: 1.001))
        trace.record(.submit(render: render, metalFX: true, requestsPresentation: true), at: 1.002)
        let scheduling = try #require(trace.record(.scheduled(render: render), at: 1.004))
        trace.record(.present(render: render, displayedAt: 1.033), at: 1.034)
        await withCheckedContinuation { continuation in trace.flush { continuation.resume() } }
        let report = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: destination)) as? [String: Any])
        let records = try #require(report["records"] as? [[String: Any]])
        let scheduled = try #require(records.first { $0["id"] as? Int == scheduling })
        let schedulingEvent = try #require(scheduled["event"] as? [String: [String: Any]])
        let present = try #require(records.last?["event"] as? [String: [String: Any]])
        #expect(schedulingEvent["scheduled"]?["render"] as? Int == render)
        #expect(scheduled["at"] as? Double == 1.004)
        #expect(present["present"]?["render"] as? Int == render)
        #expect(present["present"]?["displayedAt"] as? Double == 1.033)
    }

    @Test func frameTraceLinksOffMainDrawableWaitToTheRenderedFrame() async throws {
        let destination = makeTemporaryDirectory().appendingPathComponent("trace.json")
        let trace = PlaybackFrameTrace(destination: destination)
        let wait = try #require(trace.record(.drawableWait(startedAt: 1.0, acquired: true, onMainThread: false), at: 1.03))
        let arrival = try #require(trace.record(.arrival(frame: 42, pts: 1001, playing: true), at: 1.02))
        let render = try #require(trace.record(.renderBegin(arrival: arrival, refresh: nil), at: 1.031))
        trace.record(.drawable(render: render, wait: wait), at: 1.031)

        await withCheckedContinuation { continuation in trace.flush { continuation.resume() } }
        let report = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: destination)) as? [String: Any])
        let records = try #require(report["records"] as? [[String: Any]])
        let acquisition = try #require(records.first?["event"] as? [String: [String: Any]])
        #expect(acquisition["drawableWait"]?["startedAt"] as? Double == 1.0)
        #expect(acquisition["drawableWait"]?["onMainThread"] as? Bool == false)
        #expect(records.first?["at"] as? Double == 1.03)
        let rendered = try #require(records.last?["event"] as? [String: [String: Any]])
        #expect(rendered["drawable"]?["wait"] as? Int == wait)
        #expect(rendered["drawable"]?["render"] as? Int == render)
    }

    @Test func redrawsAndLateCallbacksDoNotInflatePresentedFrames() {
        var ledger = PresentationLedger()
        let a = ledger.arrive(at: 1, playing: true)
        let b = ledger.arrive(at: 1.02, playing: true)
        #expect(ledger.replacedBeforeSubmission == 1)
        ledger.submit(b)
        ledger.submit(b)
        #expect(abs(ledger.present(b, at: 1.04)! - 20) < 0.0001)
        #expect(ledger.present(b, at: 1.05) == nil)
        #expect(ledger.present(a, at: 1.06) == nil)
        #expect(ledger.presented == 1)
        #expect(ledger.submitted == 1)
    }

    @Test func resetRejectsCallbacksFromPreviousFile() {
        var ledger = PresentationLedger()
        let old = ledger.arrive(at: 1, playing: true)
        ledger.reset()
        #expect(ledger.present(old, at: 3) == nil)
        #expect(ledger.presented == 0)
        let next = ledger.arrive(at: 4, playing: false)
        #expect(ledger.present(next, at: 4.02) != nil)
        #expect(ledger.presented == 1)
    }
}

extension PlaybackDiagnosticsTests {
    @Test func latePrePauseTicketCannotSeedTheResumedPlaybackInterval() {
        var ledger = PresentationLedger()
        let old = ledger.arrive(at: 1, playing: true)
        ledger.advancePlaybackPeriod() // pause
        ledger.advancePlaybackPeriod() // resume
        #expect(!ledger.isCurrentPlaybackPeriod(old))
        let resumed = ledger.arrive(at: 4, playing: true)
        #expect(ledger.isCurrentPlaybackPeriod(resumed))
    }
}
