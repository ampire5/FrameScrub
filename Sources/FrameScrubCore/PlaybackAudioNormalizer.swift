import AVFoundation
import CFFmpeg

/// One FFmpeg filter graph per continuous playback run. Its lookahead lives on the audio feed queue.
/// Both ends use the decoder's stereo Float32 format and sample clock.
final class PlaybackAudioNormalizer {
    private let format: AVAudioFormat
    private var graph: UnsafeMutablePointer<AVFilterGraph>?
    private var input: UnsafeMutablePointer<AVFilterContext>?
    private var output: UnsafeMutablePointer<AVFilterContext>?
    private var inputEnded = false

    init(format: AVAudioFormat) throws {
        self.format = format
        graph = avfilter_graph_alloc()
        guard let graph else { throw FFmpegError(-1, "allocate audio filter graph") }
        graph.pointee.nb_threads = 1
        let rate = Int(format.sampleRate)
        try check(avfilter_graph_create_filter(&input, avfilter_get_by_name("abuffer"), "input",
                                               "time_base=1/\(rate):sample_rate=\(rate):sample_fmt=fltp:channel_layout=stereo",
                                               nil, graph), "create audio filter input")
        var normalizer: UnsafeMutablePointer<AVFilterContext>?
        // Target RMS 0.15 (~−16.5 dBFS), up to 20 dB of gain and a peak ceiling of 0.95.
        // Short frames and smoothing keep lookahead bounded for interactive seeks; couple stereo channels.
        // M4 Max, 48 kHz stereo in 1024-sample blocks: first output after 0.619 s of source audio.
        try check(avfilter_graph_create_filter(&normalizer, avfilter_get_by_name("dynaudnorm"), "normalize",
                                               "f=100:g=5:r=0.15:m=10:p=0.95:t=0.005:b=1", nil, graph),
                  "create dynamic audio normalizer")
        var pcm: UnsafeMutablePointer<AVFilterContext>?
        try check(avfilter_graph_create_filter(&pcm, avfilter_get_by_name("aformat"), "pcm",
                                               "sample_fmts=fltp:sample_rates=\(rate):channel_layouts=stereo",
                                               nil, graph), "create audio filter output format")
        try check(avfilter_graph_create_filter(&output, avfilter_get_by_name("abuffersink"), "output", nil,
                                               nil, graph), "create audio filter sink")
        try check(avfilter_link(input, 0, normalizer, 0), "connect normalizer input")
        try check(avfilter_link(normalizer, 0, pcm, 0), "connect normalizer format")
        try check(avfilter_link(pcm, 0, output, 0), "connect normalizer output")
        try check(avfilter_graph_config(graph, nil), "configure audio normalizer")
    }

    deinit { avfilter_graph_free(&graph) }

    typealias Chunk = (buffer: AVAudioPCMBuffer, startSeconds: Double)

    /// Pull before feeding to keep buffering bounded. The source's EOF flushes the filter's delayed tail.
    func nextBuffer(read: () throws -> Chunk?, isCurrent: () -> Bool) throws -> Chunk? {
        while isCurrent() {
            var allocated = av_frame_alloc()
            guard let frame = allocated else { throw FFmpegError(-1, "allocate normalized audio frame") }
            defer { av_frame_free(&allocated) }
            let result = av_buffersink_get_frame(output, frame)
            if result == cff_error_eof() { return nil }
            if result == cff_error_eagain(), !inputEnded {
                if let chunk = try read() {
                    try push(chunk, into: frame)
                } else {
                    try check(av_buffersrc_add_frame_flags(input, nil, 0), "finish audio normalizer")
                    inputEnded = true
                }
                continue
            }
            try check(result, "read normalized audio")
            let count = AVAudioFrameCount(frame.pointee.nb_samples)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count),
                  let channels = buffer.floatChannelData else { throw FFmpegError(-1, "allocate normalized PCM") }
            buffer.frameLength = count
            for channel in 0..<2 {
                memcpy(channels[channel], frame.pointee.extended_data[channel], Int(count) * MemoryLayout<Float>.stride)
            }
            return (buffer, Double(frame.pointee.pts) * av_q2d(av_buffersink_get_time_base(output)))
        }
        return nil
    }

    private func push(_ chunk: Chunk, into frame: UnsafeMutablePointer<AVFrame>) throws {
        let count = Int32(chunk.buffer.frameLength)
        guard count > 0, let channels = chunk.buffer.floatChannelData else { return }
        frame.pointee.format = Int32(AV_SAMPLE_FMT_FLTP.rawValue)
        frame.pointee.sample_rate = Int32(format.sampleRate)
        frame.pointee.nb_samples = count
        frame.pointee.pts = Int64((chunk.startSeconds * format.sampleRate).rounded())
        av_channel_layout_default(&frame.pointee.ch_layout, 2)
        try check(av_frame_get_buffer(frame, 0), "allocate audio filter input samples")
        for channel in 0..<2 {
            memcpy(frame.pointee.extended_data[channel], channels[channel], Int(count) * MemoryLayout<Float>.stride)
        }
        try check(av_buffersrc_add_frame_flags(input, frame, 0), "feed audio normalizer")
    }
}
