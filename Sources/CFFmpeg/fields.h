#ifndef FRAMESCRUB_FIELDS_H
#define FRAMESCRUB_FIELDS_H
#include <libavutil/hwcontext_videotoolbox.h>

// One graph per continuous run. The source wraps immutable CoreVideo buffers without
// mapping either plane. FFmpeg owns references while its temporal window advances.
typedef struct {
    AVFilterGraph *graph;
    AVFilterContext *source, *sink;
    AVBufferRef *frames;
    int width, height;
    enum AVColorRange range;
} CFFFields;

static inline void cff_fields_free(CFFFields *s) {
    if (!s) return;
    avfilter_graph_free(&s->graph);
    av_buffer_unref(&s->frames);
    av_free(s);
}

static inline CFFFields *cff_fields_create(int width, int height, int ten, int full, int top, int method, int strict) {
    const AVFilter *filter = avfilter_get_by_name(method == 2 ? "yadif_videotoolbox" :
                                                   method == 1 ? "bwdecomb_videotoolbox" : "bwdif_videotoolbox");
    if (!filter) return NULL;
    CFFFields *s = av_mallocz(sizeof(*s));
    if (!s) return NULL;
    AVBufferRef *device = NULL;
    AVFilterContext *node = NULL;
    AVBufferSrcParameters *parameters = NULL;
    if (av_hwdevice_ctx_create(&device, AV_HWDEVICE_TYPE_VIDEOTOOLBOX, NULL, NULL, 0) < 0) goto fail;
    s->frames = av_hwframe_ctx_alloc(device);
    av_buffer_unref(&device);
    if (!s->frames) goto fail;
    AVHWFramesContext *frames = (AVHWFramesContext *)s->frames->data;
    frames->width = s->width = width;
    frames->height = s->height = height;
    frames->format = AV_PIX_FMT_VIDEOTOOLBOX;
    frames->sw_format = ten ? AV_PIX_FMT_P010 : AV_PIX_FMT_NV12;
    s->range = full ? AVCOL_RANGE_JPEG : AVCOL_RANGE_MPEG;
    ((AVVTFramesContext *)frames->hwctx)->color_range = s->range;
    if (av_hwframe_ctx_init(s->frames) < 0) goto fail;
    s->graph = avfilter_graph_alloc();
    if (!s->graph) goto fail;
    s->graph->nb_threads = 1;
    s->source = avfilter_graph_alloc_filter(s->graph, avfilter_get_by_name("buffer"), "input");
    parameters = av_buffersrc_parameters_alloc();
    if (!s->source || !parameters) goto fail;
    parameters->format = frames->format;
    parameters->width = width;
    parameters->height = height;
    // Frame numbers are the graph's private clock. The player keeps the source PTS.
    parameters->time_base = (AVRational){1, 30};
    parameters->frame_rate = (AVRational){30, 1};
    parameters->sample_aspect_ratio = (AVRational){1, 1};
    parameters->color_range = s->range;
    parameters->hw_frames_ctx = s->frames;
    if (av_buffersrc_parameters_set(s->source, parameters) < 0 ||
        avfilter_init_str(s->source, NULL) < 0 ||
        avfilter_graph_create_filter(&node, filter, "fields",
            strict && method != 2 ? (top ? "mode=send_frame:parity=tff:strict_still=1" : "mode=send_frame:parity=bff:strict_still=1")
                   : (top ? "mode=send_frame:parity=tff" : "mode=send_frame:parity=bff"), NULL, s->graph) < 0 ||
        avfilter_graph_create_filter(&s->sink, avfilter_get_by_name("buffersink"), "output", NULL, NULL, s->graph) < 0 ||
        avfilter_link(s->source, 0, node, 0) < 0 || avfilter_link(node, 0, s->sink, 0) < 0 ||
        avfilter_graph_config(s->graph, NULL) < 0) goto fail;
    av_free(parameters);
    return s;
fail:
    av_free(parameters);
    cff_fields_free(s);
    return NULL;
}

static inline void cff_fields_release(void *opaque, uint8_t *data) {
    CVPixelBufferRelease((CVPixelBufferRef)data);
}

// Returns EAGAIN only while priming. Caller takes ownership of the retained output.
static inline int cff_fields_push(CFFFields *s, void *pixel, int64_t number, void **result) {
    AVFrame *f = av_frame_alloc();
    if (!f) return AVERROR(ENOMEM);
    f->format = AV_PIX_FMT_VIDEOTOOLBOX;
    f->width = s->width;
    f->height = s->height;
    f->color_range = s->range;
    f->pts = number;
    f->duration = 1;
    f->sample_aspect_ratio = (AVRational){1, 1};
    f->hw_frames_ctx = av_buffer_ref(s->frames);
    f->buf[0] = av_buffer_create(pixel, 1, cff_fields_release, NULL, AV_BUFFER_FLAG_READONLY);
    if (f->buf[0]) CVPixelBufferRetain((CVPixelBufferRef)pixel);
    f->data[3] = pixel;
    int status = f->hw_frames_ctx && f->buf[0] ? av_buffersrc_add_frame(s->source, f) : AVERROR(ENOMEM);
    if (status >= 0) {
        av_frame_unref(f);
        status = av_buffersink_get_frame(s->sink, f);
        if (status >= 0) {
            if (!f->data[3] || f->pts != 2 * (number - 1)) status = AVERROR_INVALIDDATA;
            else *result = CVPixelBufferRetain((CVPixelBufferRef)f->data[3]);
        }
    }
    av_frame_free(&f);
    return status;
}
#endif
