import CFFmpeg
import Foundation

struct PlaybackTrack: Equatable, Sendable {
    let index: Int32
    let language: String
    let codec: String

    static func list(_ source: MediaSource, kind: AVMediaType) -> [Self] {
        let context = source.formatContext.pointee
        return (0..<min(128, Int(context.nb_streams))).compactMap { i in
            guard let stream = context.streams[i]?.pointee, let par = stream.codecpar?.pointee,
                  par.codec_type == kind, let name = avcodec_get_name(par.codec_id) else { return nil }
            let codec = String(cString: name)
            if kind == AVMEDIA_TYPE_SUBTITLE {
                guard ["subrip", "text", "mov_text", "webvtt", "ass", "ssa"].contains(codec) else { return nil }
            } else if avcodec_find_decoder(par.codec_id) == nil { return nil }
            let raw = av_dict_get(stream.metadata, "language", nil, 0)?.pointee.value
            let language = raw.map { String(decoding: UnsafeRawBufferPointer(start: $0, count: strnlen($0, 3)), as: UTF8.self) } ?? ""
            return Self(index: Int32(i), language: language != "und" && language.utf8.allSatisfy({ (97...122).contains($0) })
                        ? language.uppercased() : "", codec: codec)
        }
    }

    static func label(_ tracks: [Self], selected: Int32?) -> String {
        guard !tracks.isEmpty else { return "—" }
        guard let i = tracks.firstIndex(where: { $0.index == selected }) else { return "OFF" }
        let lang = tracks[i].language
        return lang.isEmpty ? "\(i + 1)/\(tracks.count)" : "\(i + 1) \(lang)"
    }
}

struct SubtitleCue: Sendable {
    let interval: Range<Double>
    let text: String

    static func plainText(_ bytes: UnsafeBufferPointer<UInt8>, codec: String) -> String {
        var data = bytes[...]
        if codec == "mov_text" {
            guard bytes.count >= 2 else { return "" }
            data = bytes.dropFirst(2).prefix(Int(bytes[0]) * 256 + Int(bytes[1]))
        }
        var text = String(decoding: data, as: UTF8.self)
        if codec == "ass" || codec == "ssa" {
            let fields = text.split(separator: ",", maxSplits: 8, omittingEmptySubsequences: false)
            guard fields.count == 9 else { return "" }
            text = String(fields[8]).replacingOccurrences(of: "\\N", with: "\n")
                .replacingOccurrences(of: #"\{\\[^}]*\}"#, with: "", options: .regularExpression)
        }
        return text.replacingOccurrences(of: #"</?[A-Za-z][^>]*>"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // A short seekable window keeps a long movie out of memory. Only text packets are accepted.
    static func read(_ track: PlaybackTrack, url: URL, cache: ReadCache, start: Double, end: Double,
                     cancelled: CancellationFlag) throws -> [Self] {
        guard !cancelled.isCancelled else { return [] }
        let source = try MediaSource(url: url, readCache: cache, readAhead: false)
        guard PlaybackTrack.list(source, kind: AVMEDIA_TYPE_SUBTITLE).contains(track) else {
            throw FFmpegError(-1, "subtitle stream changed")
        }
        source.selectStreams(video: false, audio: false)
        let stream = source.formatContext.pointee.streams[Int(track.index)]!
        stream.pointee.discard = AVDISCARD_DEFAULT
        let base = av_q2d(stream.pointee.time_base)
        let zero = Double(source.startPTS) * source.timeBase
        guard base.isFinite, base > 0, let pts = Int64(exactly: ((start + zero) / base).rounded(.down)),
              let packet = av_packet_alloc() else { throw FFmpegError(-1, "subtitle time base") }
        defer { var p: UnsafeMutablePointer<AVPacket>? = packet; av_packet_free(&p) }
        if start > 0 { try check(source.seek(stream: track.index, toPTS: pts), "seek subtitles") }
        var cues: [Self] = []
        while !cancelled.isCancelled, cues.count < 256, source.read(into: packet) >= 0 {
            defer { av_packet_unref(packet) }
            let p = packet.pointee
            guard p.stream_index == track.index, p.pts != cff_nopts() else { continue }
            let time = Double(p.pts) * base - zero
            if time >= end { break }
            let until = time + (p.duration > 0 ? Double(p.duration) * base : 3)
            guard until > start, p.size > 0, p.size <= 8192, let data = p.data else { continue }
            let text = plainText(UnsafeBufferPointer(start: data, count: Int(p.size)), codec: track.codec)
            if !text.isEmpty { cues.append(Self(interval: time..<until, text: text)) }
        }
        return cues
    }
}

@MainActor
final class SubtitlePlayback {
    private let queue = DispatchQueue(label: "framescrub.captions", qos: .utility)
    private var current: PlaybackTrack?
    private var window: Range<Double> = 0..<0
    private var cues: [SubtitleCue] = []
    private var loading: CancellationFlag?
    private var target = 0.0
    private weak var owner: MediaSource?
    private var text = ""
    var changed: ((String) -> Void)?
    var selected: Int32? { current?.index }

    func select(_ track: PlaybackTrack?) {
        loading?.cancel()
        current = track
        window = 0..<0
        cues = []
        show("")
    }

    private func show(_ next: String) {
        if text != next { text = next; changed?(next) }
    }

    func display(_ time: Double, source: MediaSource) {
        guard let track = current, let cache = source.readCache, time.isFinite else { return }
        guard time >= 0 else { show(""); return }
        owner = source
        target = time
        if window.contains(time) {
            show(cues.first { $0.interval.contains(time) }?.text ?? "")
            return
        }
        show("")
        guard loading == nil else { return }
        let flag = CancellationFlag()
        loading = flag
        let range = max(time - 8, 0)..<(max(0, time) + 24)
        let url = source.url
        queue.async { [weak self] in
            let result = try? SubtitleCue.read(track, url: url, cache: cache, start: range.lowerBound,
                                               end: range.upperBound, cancelled: flag)
            DispatchQueue.main.async {
                guard let self else { return }
                self.loading = nil
                if !flag.isCancelled {
                    guard let result else { self.select(nil); return }
                    self.cues = result
                    self.window = range
                }
                if let owner = self.owner { self.display(self.target, source: owner) }
            }
        }
    }
}
