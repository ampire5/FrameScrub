import CFFmpeg
import Foundation
import Testing
@testable import FrameScrubCore

@Suite struct PlaybackTracksTests {
    @Test func decodeTextPackets() {
        func decode(_ bytes: [UInt8], _ codec: String) -> String {
            bytes.withUnsafeBufferPointer { SubtitleCue.plainText($0, codec: codec) }
        }
        #expect(decode([0, 3, 97, 98, 99, 100], "mov_text") == "abc")
        #expect(decode([0], "mov_text").isEmpty)
        #expect(decode(Array(#"0,0,Default,,0,0,0,,{\i1}Hi\Nworld!"#.utf8), "ass") == "Hi\nworld!")
        #expect(decode(Array("<b>Hello</b>".utf8), "subrip") == "Hello")
    }

    @Test func trackLabels() {
        let tracks = [PlaybackTrack(index: 5, language: "ENG", codec: "aac"),
                      PlaybackTrack(index: 8, language: "", codec: "aac")]
        #expect(PlaybackTrack.label([], selected: nil) == "—")
        #expect(PlaybackTrack.label(tracks, selected: nil) == "OFF")
        #expect(PlaybackTrack.label(tracks, selected: 5) == "1 ENG")
        #expect(PlaybackTrack.label(tracks, selected: 8) == "2/2")
    }

    /// Optional local fixture: two AAC tracks (44.1/48 kHz) and a timed mov_text track.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TRACKS_FIXTURE"] != nil))
    func embeddedTracks() throws {
        let url = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["TRACKS_FIXTURE"]))
        let cache = try ReadCache(url: url, budgetBytes: 2 << 20)
        defer { cache.close() }
        let source = try MediaSource(url: url, readCache: cache)
        let audio = PlaybackTrack.list(source, kind: AVMEDIA_TYPE_AUDIO)
        try #require(audio.count == 2)
        for (track, rate) in zip(audio, [44100.0, 48000.0]) {
            let decoder = try AudioDecoder(url: url, zeroSeconds: 0, readCache: cache, hlsSession: nil,
                                           preferredAudio: track.index)
            #expect(decoder.sampleRate == rate)
            try decoder.seek(toSeconds: 1)
            #expect(try decoder.nextBuffer() != nil)
        }
        let sub = try #require(PlaybackTrack.list(source, kind: AVMEDIA_TYPE_SUBTITLE).first)
        let flag = CancellationFlag()
        let cues = try SubtitleCue.read(sub, url: url, cache: cache, start: 0, end: 6, cancelled: flag)
        #expect(cues.map(\.text) == ["Example", "Last"])
        #expect(cues.first?.interval == 0.5..<2.5)
        let after = try SubtitleCue.read(sub, url: url, cache: cache, start: 4.3, end: 6, cancelled: flag)
        #expect(after.map(\.text) == ["Last"])
        flag.cancel()
        #expect(try SubtitleCue.read(sub, url: url, cache: cache, start: 0, end: 6, cancelled: flag).isEmpty)
    }
}
