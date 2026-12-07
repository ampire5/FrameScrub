# Playback pipeline diagnostics (experimental)

Set `FRAMESCRUB_PIPELINE_REPORT` to an absolute JSON file path before launching the app. Diagnostics are off when
unset. A utility writer replaces the report atomically after five seconds of activity and flushes on ordinary quit.
No frame images, media names, media paths or user preset names are recorded. Source media are unchanged.

Set `FRAMESCRUB_FRAME_TRACE` to an absolute JSON path for a per-frame capture. It can run independently
of the summary report and is saved on ordinary quit. The existing diagnostic foreground and timer
options apply to both. The trace caps the capture at 120,000 events and reports overflow in `dropped`.

- `refresh` records callback host time, the display link's previous and target timestamps, drawable
  dimensions and window visibility. `selection` links to the refresh and records the media clock,
  previous frame, target PTS, cache readiness and delivered frame. For a short jump it also counts
  intervening frames that had ready pixels when the selection was made.
- `arrival`, `renderBegin`, `drawable`, `submit` and `gpu` track delivery through render completion.
  `drawableWait` measures `nextDrawable()` and identifies its thread. A consumed drawable links
  to its acquisition by ID even if the frame delivered during the wait replaced the original one.
  `scheduled` records when Metal reports the command buffer scheduled for execution.
  At fit, the submission also records whether the scaler actually used MetalFX.
  `present` preserves Metal's timestamp including zero. GPU completion establishes rendering, while
  a positive drawable timestamp establishes display. The capture records regular pictures and omits
  filmstrip preview renders.
- `audio` relates the audio render sample to host and media time. `resetView` marks picture changes
  such as replacing the source. Event IDs keep the render and presentation callbacks attributable
  even across asynchronous delivery. Exclude the open and quit boundaries when reconciling all
  source frame numbers in a continuous playback window.
  `displaySync` records the effective video and audio rates and the sampled audio phase error while
  matching the display. An empty event marks return to the ordinary clock.

Samples are bounded: the most recent 2048 values per metric in the last 16 configuration groups. Count, mean,
maximum and over20 cover all observations for each retained group; P50/P95 describe the retained recent samples.
`over20` is meaningful as a 50 FPS work-budget check only for metrics in milliseconds, not counters or frame lag.
Startup, compilation, seeks, fades and setting changes are included; use separate warmed runs for steady-state claims.

## Measurements

- `decoder.forward.hardware/ software`, `decoder.reverse.*`, `decoder.preview.*`, `decoder.other.*`:
  `next_frame_work_ms` includes demux/read/decode and any seek pre-roll inside `nextFrame`. Decoding can run ahead
  into the cache; this is not synchronous work performed for every displayed frame. Seek calls outside `nextFrame`
  are excluded (the preview's `seek_decode_ms` includes its seek).
  `seek_video_packets` counts video packets passed to the backend by the first `nextFrame` for an exact landing,
  including interrupted seeks and packets the backend can skip. Multiply the count by the mean for the total
  across a trace. It excludes sequential decoding after landing. `decoder.forward.local` reports
  `continued_gop` when exact landing starts from the existing packet cursor.
- Rendering groups identify play/pause, effect, clean-edge setting, actual mask type/width, source dimensions and
  drawable dimensions. Source 4K does not imply a 4K drawable. Groups can combine files with the same configuration.
- `mask_work_ms` is the complete mask worker operation (including optional subject selection), `mask_queue_ms`
  is queue/coalescing wait. `mask_lag_frames` is zero for the frame's own mask. A mask from a higher frame number
  is counted separately, not clamped into an apparent own-frame mask.
- `effect_graph_build_ms` measures wall time constructing lazy Core Image graphs, **not** effect execution. `render_gpu_ms`
  includes the complete GPU composition, scaling and effects; it does not isolate one filter. `render_encode_wall_ms`
  measures command encoding after drawable acquisition. Earlier reports included acquisition on the main thread.
  No extra GPU waits or intermediate renders are inserted.
- `arrival_to_present_ms` runs from delivery to `VideoView` to `MTLDrawable.presentedTime`, not command submission.
  It includes scheduling/vsync and is a latency, not a per-frame work cost. These values must not be added to decoder,
  mask and GPU times: those stages overlap. `presentation_interval_ms` counts first presentations of distinct
  delivered frames; repeated redraws and late callbacks are excluded. Pause/resume resets the interval boundary.
- `arrival_to_render_ms` measures the wait from view arrival to render work, `drawable_acquire_ms` isolates
  drawable acquisition, and `encoded_to_present_ms` runs from the end of image encoding to the drawable timestamp.
- `scrub.audio` counts demux seeks and adjacent decoder continuations. `snapshot_ms` measures copying cached
  PCM, applying gap fades and publishing it to the tape. Playback uses the separate `playback.audio` group.
- `replaced_before_submit` counts delivered frames overwritten before command submission. `source_gap_frames`
  reports gaps before the view: seeks and speed changes can cause them, so they are not automatically render drops.
  `playback.tick` reports `playback_gap_frames` for source frames bypassed during continuous 1× playback.
  Multiply its count by its mean for the total. Clock restarts and index remaps rebase the frame-number comparison.
  `host_interval_ms` measures callback spacing. `clock_step_ms` measures steps between the media times
  used for frame selection.
- Preview groups separate request queue, read throttle, decoder open, seek/decode, thumbnail render, main-queue
  delivery and UI update. `request_to_ui_ready_ms` ends at view layout, **not** physical screen presentation.

There is no automatic pass/fail for sustained 4K50. Check presentation cadence and missing frames with fixed playback
speed on a display whose refresh rate is recorded separately. A 60 Hz display has alternating 16.7/33.3 ms intervals
for 50 FPS content. A long paused/hidden interval is not a slow filter.

## Reproducible diagnostic controls

- `FRAMESCRUB_FOCUS=black|lens` enables an existing effect on the first frame; omit it for the baseline.
- `FRAMESCRUB_FOCUS_CLEAN_EDGE=0|1` overrides clean edge for this launch without changing its saved setting.
- `FRAMESCRUB_DIAGNOSTIC_SWEEP=1` starts playback and makes 100 hover requests, 50 ms apart, after the first frame.
  It exercises the real request/UI path but does not simulate window-server pointer events. It stops after the sweep.
- `FRAMESCRUB_DIAGNOSTIC_4K=1` requests a 3840×2160 backing drawable at the sweep start; verify actual output dimensions in the report.
- `FRAMESCRUB_DIAGNOSTIC_FOREGROUND=1` brings the test window forward once so an unattended terminal launch measures actual presentation rather than an occluded decoder. Use only during a dedicated GUI bench.
- `FRAMESCRUB_DIAGNOSTIC_SECONDS=15` quits after the bounded duration (5–3600 seconds), only with a report enabled.

The experimental branch uses its normal live mask resolution. This change does not switch models adaptively.

## Hover scheduling

On a network volume `previewSettle` retains its API name but now specifies a **minimum interval between cold reads**.
The first image and cache hits do not wait. A newer queued request after the interval takes the elapsed slot instead
of restarting a debounce. This keeps one worker and limits random reads while allowing images during pointer motion.

For bounded scrub-and-stop experiments, `FRAMESCRUB_FOCUS=none` with
`FRAMESCRUB_FOCUS_SCRUB=4,60` runs the existing wheel-like scrub bench without a subject effect.
`FRAMESCRUB_FOCUS_SCRUB_SECONDS=5` stops it after five seconds (validated 1–60, default 60),
allowing the final paused-frame effect to settle before the diagnostic launch exits.

## 4K source over SMB and audio clock

2026-11-09, MacBook Pro M4 Max, PC adapter negotiated at 2.5 Gb/s.
Two 18-second generated 3840×2160 files, with AAC audio, played directly
from the Windows SMB share. The measured drawable was 1920×1080 and
display presentation intervals showed 60 Hz cadence. Effects were off.
Bit rates below are measured video rates.

| Source | Configuration | Presented frames/s | P95 interval |
|---|---|---:|---:|
| H.264 25 fps, 12.18 Mb/s | SMB, audio | 24.89 | 50.00 ms |
| HEVC 10-bit 60 fps, 32.27 Mb/s | SMB, audio, before clock fix | 51.07 | 33.33 ms |
| Same HEVC source | Local copy with audio, before fix, sampled | 38.61 | 33.33 ms |
| Same HEVC video track | Local, audio removed, before fix | 59.18 | 16.67 ms |
| HEVC 10-bit 60 fps, 32.27 Mb/s | SMB, audio, after clock fix, two debug runs | 58.57–58.78 | 16.67 ms |
| Same HEVC source | SMB, audio, release build | 58.68 | 16.67 ms |
| Separate copy on the PC, first open on the Mac | SMB, audio, release build | 59.08 | 16.67 ms |

On an instrumented run before the fix the display callbacks averaged
16.66 ms. The media clock stepped 21.33 ms on 335 of 590 ticks, while
the video target was already cached. Audio render timestamps led host
time by a median of 11.72 ms. Projecting those samples back to the
current host time removed the buffer-sized jumps. The two corrected
runs still had five and nine source frame gaps over about ten seconds
each. The two release runs had six and four source frame gaps. Hardware
decode P95 was 5.86 ms in the original SMB 60 fps run. The first-open
run used a newly copied file on the share. No global OS cache was flushed.

A real virtual cut then played from the 25 fps file into the 60 fps
file, presented the first frame of the new source in 81 ms, and
accepted twenty rapid seeks across the join. The run does not measure
4K output, effects, sustained playback on Intel, or simultaneous
analysis and playback load.

## Local 4K59.94 on a 60 Hz display

2026-12-03, MacBook Pro M4 Max, macOS 27.2.1, 6144 × 3172 drawable on a
6144 × 3456 display at 60.00 Hz. Three 16-second debug runs played the same
3840 × 2160 HEVC source at 1× with audio. These runs include initial loading.

| Scaling | GPU time, mean / p95 | Presentation intervals over 20 ms |
|---|---:|---:|
| MetalFX, Apple LL SR Auto | 13.33 / 15.13 ms | 5 / 934 |
| Bilinear, Apple LL SR Auto | 4.43 / 12.85 ms | 6 / 932 |
| MetalFX, Apple LL SR Off | 12.38 / 15.14 ms | 9 / 930 |

The median and p95 presentation intervals were 16.67 ms in all three runs.
In the first run, hardware decode p95 was 3.73 ms. The view received four
single-frame gaps, while one delivery was replaced before submission at startup.
A separate sample of the same output size caught the main thread waiting for a
drawable.

Two 36-second runs with the updated counter and Apple LL SR Auto followed.

| Scaling | GPU time, mean / p95 | Presentation intervals over 20 ms | Source frames bypassed | Replaced before submit |
|---|---:|---:|---:|---:|
| MetalFX | 12.80 / 15.17 ms | 24 / 2116 | 21 | 0 |
| Bilinear | 3.55 / 12.46 ms | 20 / 2124 | 15 | 0 |

The playback tick reported zero target-cache misses in both runs. The cheaper
scaler reduced GPU time in both comparisons. The short and long runs showed
similar numbers of long intervals at either setting. A subsequent MetalFX run
changed drawable size and lost presentations for several seconds during a display
transition, so its counts are excluded from the fixed-size comparison.

All video packet PTS differences in the test file were 1001 ticks at a 1/60000 s
time base. This rate produces one extra refresh per 1000 video frames on a 60 Hz
screen, roughly every 16.7 seconds. An independent FFmpeg pass in six five-second
windows downscaled decoded luma to 256 × 144 with area sampling and compared
adjacent images. In those windows 19–48% of pairs differed by less than 0.25 of
one 8-bit luma level on average. These low-change pairs describe the source content.

### Display deadline experiment

The follow-up used the same file, machine, screen and drawable size. Both debug builds used MetalFX,
Apple LL SR Auto, 1× playback and audio. The candidate combined deadline-based frame selection and
cached Apple LL fallback. They played for 28 seconds per run in after–before–before–after order.
The warm window starts at the first diagnostics snapshot, about 5.2 seconds after launch.

| Metric | Before | After |
|---|---:|---:|
| Source frames skipped, full runs | 4 | 5 |
| Delivered frames replaced, full runs | 0 | 1 |
| Source frames skipped, warm windows | 0 | 1 |
| Presentation intervals over 20 ms, warm windows | 4 / 2736 | 6 / 2733 |
| Median / p95 presentation interval, each full run | 16.67 / 16.67 ms | 16.67 / 16.67 ms |
| Arrival-to-presentation p95, per-run range | 49.38–65.92 ms | 79.36–81.01 ms |
| Apple LL worker results, full runs | 3325 | 3 |

Both variants reported zero target-cache misses. Differences in skip counts were small and changed
direction across the exploratory runs. The fixed-size 36-second controls bypassed 1 and 27 frames.
Sampling the clock at the display deadline alone bypassed 8 in a matching-length run. In a separate
28-second series, its two warm windows bypassed 7 in total and the two control windows bypassed 4.
A temporary test with uneven callback times against regular deadlines verified frame selection for
that input. The playback clock experiment was reverted after the live comparison.

An experimental Metal display link delivered drawables without the synchronous acquisition wait.
At 6K it recorded 17 intervals over 20 ms without deadline-based selection and 11 with it.
The ordinary display link had 5 and 28 such intervals in the two 36-second controls.
The Metal display link experiment was also reverted.

### Apple LL fallback in isolation

Two later 28-second runs used only the cached Apple LL scale-only fallback. They used the same
source, debug build settings, 6K drawable geometry, MetalFX and audio as the previous controls.

| Metric | Original controls | Cached fallback |
|---|---:|---:|
| Source frames skipped, full runs | 4 | 29 |
| Source frames skipped, warm windows | 0 | 17 |
| Presentation intervals over 20 ms, warm windows | 4 / 2736 | 19 / 2720 |
| Display-link callbacks more than 20 ms apart, warm windows | 0 | 31 |
| Apple LL worker results, full runs | 3325 | 3 |

Both warmed variants had zero target-cache misses and zero replacements before draw submission.
The cached variant eliminated most Apple LL requests. The runs still exhibited callback gaps and
the benchmark did not show a reduction in playback skips. The fallback change was reverted.

### Per-frame trace of the 6K MetalFX path

2026-12-03, same local 4K59.94 HEVC source, MacBook Pro M4 Max and 60 Hz display.
The 90-second capture used a 6144 × 3172 visible drawable, MetalFX confirmed at submission,
Apple LL SR Auto and audio at 1×. A trace-only launch avoided periodic summary writes.
The analysis excludes the first eight seconds of playback and the final second before quit.

| Stage or outcome in the 80.85-second window | Count |
|---|---:|
| Source frame numbers in the continuous playback range | 4848 |
| Ready source frames bypassed during frame selection | 7 |
| Delivered source frames lost before successful GPU rendering | 0 |
| GPU-rendered source frames without a positive presentation | 0 |
| Distinct source frames presented | 4841 |

All 4844 drawable submissions in the window completed on the GPU and received positive
presentation timestamps. Several were redraws of the same source frame. Two submissions
outside the window were still awaiting presentation callbacks at quit.

For five of the seven bypasses, consecutive callback target times were roughly two refresh
intervals apart. The other two bypasses occurred across adjacent target refreshes with callback
spacing of 26.49 and 29.25 ms. In all seven cases, the media-clock increment matched the
callback wall-clock increment within 0.002 ms, and the intervening frame was ready when the
later frame was selected.

Two jumps followed a directly observed main-thread drawable wait. Frame 4101 spent 28.00 ms
inside `nextDrawable()` and the next tick selected 4103. Frame 4252 spent 32.40 ms in the same
call and the next tick selected 4254. In both cases the next callback arrived within 0.07 ms
of the previous submission. The other five jumps did not follow a comparable drawable wait.
The trace does not identify what delayed those callbacks outside the measured render stage.

Ten intervals between distinct presented frames exceeded one refresh. Nine were between
adjacent source frames, so those longer holds did not omit a source frame. The next frame's
GPU work had already completed 19.6–39.2 ms before the intervening nominal refresh in those
nine cases. These were holds after rendering. The trace alone does not distinguish an
expected cadence hold from presentation scheduling for each one.

### Drawable acquisition off the main thread

The serial acquisition queue allows one outstanding drawable request per view. The window
continues to select frames while `nextDrawable()` waits. When the request completes, the view
encodes the latest eligible frame. Layer configuration and Metal command encoding stay on main.

The comparison used the same local source, 6144 × 3172 visible drawable, 60 Hz display, MetalFX,
Apple LL SR Auto and audio at 1×. Each capture lasted 90 seconds. All four columns use source
frames 476–5321, the common warm playback range of 4,846 frames per run. A separate candidate
capture was excluded after its window became occluded for 1.9 seconds during playback.

| Metric | Before 1 | Before 2 | After 1 | After 2 |
|---|---:|---:|---:|---:|
| Source frames skipped at selection | 7 | 5 | 4 | 2 |
| Delivered frames replaced before Metal submission | 0 | 0 | 0 | 1 |
| Source frames lost during GPU execution | 0 | 0 | 0 | 0 |
| Rendered source frames lost at presentation | 0 | 0 | 0 | 0 |
| Intervals over 25 ms between distinct source frames shown | 10 | 10 | 9 | 8 |
| Of those, intervals between consecutive source frames | 9 | 10 | 9 | 6 |

The two controls spent up to 32.4 and 16.9 ms in synchronous drawable acquisition. Three selection
jumps followed these stalls directly. Each of the 9,690 candidate submissions in the warm windows
used a drawable acquired on the worker and received a positive presentation timestamp. The longest
wait was 15.7 ms and spanned a frame replacement. The new frame arrived 0.53 ms before acquisition
returned, so the view encoded it with that drawable.

All 15 candidate intervals over 25 ms between consecutive source frames lasted one additional
refresh. The GPU had completed the next frame before the intervening refresh in each case.

### Why a GPU-ready frame can still leave a 33 ms interval

The two off-main acquisition traces above had 15 long intervals between consecutive source frames.
Eight began at frame selection. The intermediate display tick selected the preceding frame again,
so the next frame was delivered two ticks after its predecessor. In seven cases the frames were
selected on consecutive refresh ticks and the presentation delay increased by one refresh. The
next frame had completed on the GPU 20.4–38.2 ms before the unused refresh in those seven cases.

At 60000/1001 fps on a fixed 60 Hz output, exact-speed playback needs about one repeated refresh
every 16.68 seconds even with perfect delivery. The display's enumerated 6144 × 3456 mode reported
60 Hz. The holds with a missed presentation slot were separate from this rate difference.

On 2026-12-04 the same source, MetalFX confirmed at submission, 6144 × 3172 visible drawable,
60 Hz, Apple LL SR Auto and audio at 1× were used for five 90-second captures. All counts below
use the common warm range from source frame 476 through 5315 (4,840 source frames per capture).
A presentation phase change is a gap over 25 ms between consecutive source frames selected on
consecutive refresh ticks, with the next frame GPU-ready before the intermediate refresh.

| Metric | Three drawables 1 | Three drawables 2 | Explicit time | Two drawables 1 | Two drawables 2 |
|---|---:|---:|---:|---:|---:|
| Long intervals between distinct source frames | 11 | 10 | 8 | 9 | 10 |
| Phase changes after GPU readiness | 6 | 7 | 5 | 2 | 4 |
| Selection repeated the prior frame | 4 | 2 | 3 | 4 | 5 |
| Long intervals across a source-number gap | 1 | 1 | 0 | 3 | 1 |
| Source frames skipped at selection | 4 | 2 | 2 | 4 | 3 |
| Delivered frames lost before GPU completion | 1 | 3 | 1 | 0 | 3 |
| Rendered frames lost at presentation | 0 | 0 | 0 | 0 | 0 |
| Arrival-to-presentation p95, ms | 65.95 | 65.95 | 49.34 | 49.32 | 49.33 |

The explicit time was half a refresh after `CADisplayLink.targetTimestamp`, requested with
`MTLCommandBuffer.present(_:atTime:)`. Five phase changes remained in that single capture, within
the observed range of the ordinary presentation path. That experiment was removed.

Using two drawables reduced post-GPU phase changes from 13 to 6 across the two runs, with 10 source
frames skipped in total in both groups. The total number of long intervals fell from 21 to 19.
At the six remaining phase changes, Metal reported the next command buffer scheduled 27.9–30.5 ms
before the unused refresh. The next frame finished on the GPU 18.4–21.1 ms before that refresh.
The trace identifies the phase shift after rendering. It does not expose Core Animation's internal
composition and display deadlines.

Set `FRAMESCRUB_DIAGNOSTIC_TWO_DRAWABLES=1` before launch to run with a two-drawable layer and the
off-main acquisition queue. The default pool still has three drawables. The experiment isolates
the pool depth without changing the source clock or the display mode.

### Core Animation and hardware swap timing

On 2026-12-04 the same 6K MetalFX playback ran with two drawables while Instruments recorded all
processes, including WindowServer. The targeted recording used the Display, Core Animation Server
and Metal Application instruments. Instruments' `time-info` Mach epoch and timebase put the records
on the same clock as the app trace. All 4,804 unique warm-window presentations matched a recorded
VSync within 1 µs. The client present requests matched the app's scheduled callbacks within
35 µs. Surface IDs in the client request and displayed composite independently confirmed the two
cases below.

The protocol exposed a capture effect. The full Metal System Trace had 30 presentation-phase
gaps in its warm window. The targeted recording finished cleanly and had 18: sixteen 50 ms gaps
almost exactly five seconds apart and two 33 ms gaps outside that series. The five-second series
had roughly 32–42 ms Core Animation intervals on the WindowServer main thread across the missed
VSync and is excluded from the steady-playback diagnosis. The full trace remained exportable
after Instruments reported a backtrace-column error when saving it.

| Source frame in targeted trace | VSync that kept the previous video frame | Client surface ready before VSync | System observation |
|---|---:|---:|---|
| 920 | 16.357645 s | 8.042 ms | The displayed composite for that VSync was queued 12.313 ms before VSync, before this client surface was ready. The composite containing frame 920 was queued 5.210 ms after VSync. |
| 4002 | 67.790730 s | 21.169 ms | No hardware swap occurred at VSync. The composite containing frame 4002 was queued 1.995 ms before VSync, 0.588 ms after the swap's recorded desired presentation time. It appeared at the next VSync. |

Both surfaces passed through desktop composition. These cases distinguish completing the video
GPU work, choosing the surface for a desktop composite, and delivering that composite to the
display. The swap's recorded desired time is an observed scheduling target. The trace does not
identify a universal hardware deadline or the internal cause of each compositor delay.

A separate QuickTime Player capture played the same file at 1× for 42 seconds in a
3072 × 1586 point window on the 6K display. This was the system player's own scaling and video
path. Between trace seconds 8 and 41 the Display instrument recorded 1,979 VSyncs and 1,957
surface-queue events. The trace exported no displayed-surface or hardware-swap rows during that
interval, although those rows appeared before and after playback. This capture does not support
a per-frame count of QuickTime's holds or a conclusion about frame interpolation.

### Display synchronization with audio tempo correction

On 2026-12-04 four 90-second captures used the same local 60000/1001 fps source, 60 Hz display,
6144 × 3172 visible drawable, two drawables, MetalFX confirmed at submission, and Apple LL SR Auto.
Frame interpolation was off. The order was ordinary playback, display sync, ordinary playback,
display sync. The first control used the pre-change binary. The other three used the same build,
with only `video-sync` changed. The table covers the common warmed range of source frames 474–5315.

| Metric | Audio clock 1 | Audio clock 2 | Display sync 1 | Display sync 2 |
|---|---:|---:|---:|---:|
| Repeated frame-selection targets | 5 | 6 | 0 | 0 |
| Intervals over 25 ms between distinct source frames shown | 12 | 7 | 2 | 4 |
| Of those, selection repeated the prior frame | 3 | 3 | 0 | 0 |
| Of those, presentation shifted after GPU completion | 6 | 3 | 2 | 2 |
| Source frames skipped at selection | 2 | 2 | 1 | 2 |
| Delivered frames lost before GPU completion | 6 | 1 | 1 | 2 |
| GPU-rendered frames lost at presentation | 0 | 0 | 0 | 0 |

The display reported a 16.666708 ms refresh period, so the video rate locked at 1.0009975×
with one refresh per source frame. The audio sampler reported a median tempo of 1.0009975× in
both matched runs with a single audio generation throughout each window. The absolute p95 error
between the audio media clock and the display schedule was 0.077 and 0.070 ms. The second run's
brief 2.86 ms phase error produced a minimum tempo of 1.0008545×. Arrival-to-presentation p95
was about 49.37 ms in all four runs.

Matching removed the observed rate-related selection repeats. The remaining presentation holds
and source skips varied across runs, including the comparison made with the same binary.
