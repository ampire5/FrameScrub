import Foundation
import Testing
@testable import FrameScrubCore

struct NetworkPolicyTests {
    @Test func theModeDecidesWhenItIsNotAuto() {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
        #expect(NetworkPolicy.resolve(.yes, url: url) == .network)
        #expect(NetworkPolicy.resolve(.no, url: URL(string: "https://example.com/a.mp4")!) == .local)
    }

    @Test func autoLooksAtTheVolume() {
        #expect(!NetworkPolicy.isOnNetworkVolume(URL(fileURLWithPath: NSTemporaryDirectory())))
        #expect(NetworkPolicy.isOnNetworkVolume(URL(string: "https://example.com/a.mp4")!))
        #expect(NetworkPolicy.resolve(.auto, url: URL(fileURLWithPath: "/nonexistent/a.mp4")) == .local)
    }

    @Test func theNetworkPolicyReadsGently() {
        let n = NetworkPolicy.network, l = NetworkPolicy.local
        #expect(n.readAheadSeconds > l.readAheadSeconds)
        #expect(!n.sideReadAhead && l.sideReadAhead)
        #expect(n.barSamples < l.barSamples && n.barsDelay > 0 && n.previewSettle > 0)
        #expect(n.frameAheadSeconds != nil && l.frameAheadSeconds == nil)
    }
}

extension NetworkPolicyTests {
    @Test func adaptationRequiresRecentSequentialAndSeekEvidenceAndPlaybackHeadroom() {
        let timing = MountedReadTiming()
        func interval(_ now: Double = 5, bitrate: Double = 5_000_000) -> Double {
            timing.interval(mediaBytesPerSecond: bitrate, now: now)
        }
        for i in 0..<3 {
            timing.record(sequential: true, seconds: 0.013, now: Double(i))
            timing.record(sequential: false, seconds: 0.0002, now: Double(i))
        }
        #expect(interval() == 0.25)
        for i in 0..<3 { timing.record(sequential: false, seconds: 0.018, now: Double(i)) }
        #expect(interval() == 0.0625)
        #expect(interval(bitrate: 100_000_000) == 0.25)
        timing.record(sequential: false, seconds: 0.035, now: 5)
        #expect(interval() == 0.125)
        timing.record(sequential: true, seconds: 0.120, now: 5)
        #expect(interval() == 0.25)
        for i in 6...20 { timing.record(sequential: true, seconds: 0.013, now: Double(i)) }
        #expect(interval(20) == 0.125)
        #expect(interval(67) == 0.25)
    }
}
