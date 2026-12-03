# Playback frame pacing and A/V sync

## Where uneven motion comes from

Source motion, refresh cadence and delivery deadlines can each affect smoothness. Consecutive source
pictures can show little change even when their PTS values are evenly spaced. With genuinely
distinct pictures at 60000/1001 fps and a fixed 60 Hz display, the display has one extra refresh per
1000 source frames, about every 16.68 seconds. Holding one image for that refresh preserves the
source speed and all source frame numbers. At 24 fps on 60 Hz, each image occupies alternating
groups of two and three refreshes. A compatible integer multiple such as 120 Hz gives each 24 fps
frame five refreshes. Android exposes this kind of rate selection to apps, and Apple TV exposes it
through Match Frame Rate.
[Android frame-rate guide](https://developer.android.com/media/optimize/performance/frame-rate) · [Apple TV Match Frame Rate](https://support.apple.com/en-us/102277)

A missed presentation deadline also holds an image, but the next frame was due for that refresh. A
decoder can already have produced that frame. The remaining work includes selecting it, encoding the
render, completing GPU work and getting it presented by the compositor. If each refresh already has
a frame assigned, a late FIFO submission can also leave subsequent frames one refresh behind. A
queue absorbs finite timing variation, and its lead increases latency. If sustained work takes
longer per frame than the refresh period, a finite queue eventually empties.
[Apple frame lifetime](https://developer.apple.com/documentation/xcode/understanding-hitches-in-your-app?language=objc) · [mpv queue recovery](https://github.com/mpv-player/mpv/blob/master/video/out/vo.c#L957-L1033)

Choosing the last PTS at the instant a callback runs introduces a separate failure mode. If one
callback lands just before a PTS boundary and the next just after the following boundary, the chosen
frame numbers can advance by 0 and then 2, even though the callbacks both ran and the frames were
decoded. To isolate this mechanism, a deterministic 60-second model used exact arithmetic and chose
`floor((n / 60 + 0.004 + jitter[n]) * 60000 / 1001)` for refresh numbers 0 through 3600. An advance
of zero counts as a hold and any advance above one counts as a bypass of the intervening frames. The
alternating ±1 ms case is synthetic and illustrates phase sensitivity. It gives no estimate of real
drop rates.

| Sampling in the model | Holds | Source frames bypassed |
|---|---:|---:|
| Regular callback phase | 4 | 0 |
| Callback phase alternating by ±1 ms | 242 | 238 |
| Regular phase with refresh 30 omitted | 4 | 1 |

## mpv

mpv’s default `--video-sync=audio` schedules video against the audio clock and can repeat or drop
frames to stay in sync. `display-resample` instead fits video timing to the display’s refresh, at a
small speed change when the rates are close, and resamples audio to follow. `display-tempo` applies
the audio speed change with pitch preservation. The display modes depend on a presentation backend
synchronized to refresh.
[mpv manual](https://mpv.io/manual/stable/#options-video-sync)

In display-sync mode, mpv converts the speed-adjusted frame duration to an integer number of
refreshes and carries the rounding error into the next frame. It estimates the video position from
output timing for its A/V comparison. In `display-resample` and `display-tempo`, the additional
audio correction operates on a low-pass-filtered A/V error and limits both the amount and rate of
correction. It can also adjust the number of refreshes assigned to a frame when the error is large
enough.
[mpv cadence and A/V correction](https://github.com/mpv-player/mpv/blob/master/player/video.c#L736-L901)

The timed video output separately handles the cost of getting a frame onto the screen. It draws
before the scheduled flip, records when it called the flip and which refresh was due, and uses
backend feedback when available to estimate display delay. Repeated lateness can move submission
earlier within the swapchain’s capacity. The source calls out why a missed slot matters near 60 Hz:
when new frames occupy nearly every refresh, one late frame can hold the following frames a refresh
behind until a spare refresh appears or the player deliberately drops a frame to recover.
[mpv timing and queue recovery](https://github.com/mpv-player/mpv/blob/master/video/out/vo.c#L957-L1056) · [mpv draw, flip and feedback](https://github.com/mpv-player/mpv/blob/master/video/out/vo.c#L1243-L1306)

IINA uses libmpv for its renderer. Its macOS display-link callback calls mpv's swap-reporting API.
This supplies a display clock signal. The callback alone does not establish that a specific video
frame reached the screen. mpv also exposes separate callback, scheduled-time, drawable-driven and
feedback modes in its macOS Vulkan backend.
[IINA renderer](https://github.com/iina/iina/blob/develop/iina/MPVController.swift) · [IINA display callback](https://github.com/iina/iina/blob/develop/iina/VideoView.swift) · [mpv macOS render timer](https://mpv.io/manual/stable/#options-macos-render-timer)

## Chromium

Chromium passes the renderer a future display interval derived from the compositor’s begin-frame
time and refresh interval. `VideoRendererAlgorithm` maps queued frame timestamps into the same
monotonic time domain using the renderer’s time source, which follows audio when present. A queued
frame normally spans its timestamp through the next frame’s timestamp. For each requested interval,
Chromium tries the expected cadence first, then the frame covering the largest part of the interval,
then the frame with the least drift.
[Compositor deadlines](https://chromium.googlesource.com/chromium/src/+/HEAD/third_party/blink/renderer/platform/graphics/video_frame_submitter.cc#510) · [Renderer time source](https://github.com/chromium/chromium/blob/main/media/renderers/renderer_impl.cc#L429-L476) · [Frame selection and timing](https://chromium.googlesource.com/chromium/src/+/HEAD/media/filters/video_renderer_algorithm.cc#54)

Chromium counts a gap in render requests toward the cadence of the preceding frame. It excludes
intentional cadence skips from unexpected drop accounting and accepts a separate notification if the
compositor drops a frame it was given. This keeps cadence decisions and delivery failures
distinguishable even when both produce a held image.
[Cadence and drop accounting](https://chromium.googlesource.com/chromium/src/+/HEAD/media/filters/video_renderer_algorithm.cc#158) · [Missed intervals](https://chromium.googlesource.com/chromium/src/+/HEAD/media/filters/video_renderer_algorithm.cc#459)

## FFplay and Android Media3

FFplay keeps a video frame timer and advances it by a duration derived from consecutive PTS values.
Its A/V correction changes the planned interval when drift crosses a threshold. A late render loop
can discard a frame when the following frame is queued and the first frame's display interval has
already expired. This is a useful reference for making late-frame decisions without basing the next
deadline on each callback's arrival time.
[FFplay A/V correction](https://ffmpeg.org/doxygen/8.0/ffplay_8c_source.html#l01534) · [FFplay video refresh](https://ffmpeg.org/doxygen/8.0/ffplay_8c_source.html#l01584)

Media3's ExoPlayer predicts release times from frame duration or PTS deltas and limits how far it
will adjust them. It aligns the predicted time to the display's refresh phase, uses hysteresis
around ambiguous choices and releases ahead of the intended refresh. It can separately tell Android
the content rate so the system can select a compatible refresh mode.
[Media3 release helper](https://github.com/androidx/media/blob/release/libraries/exoplayer/src/main/java/androidx/media3/exoplayer/video/VideoFrameReleaseHelper.java) · [Android refresh-rate selection](https://developer.android.com/media/optimize/performance/frame-rate)

## Apple playback and presentation APIs

AVFoundation exposes a pull path that maps an intended host refresh time to player-item time before
fetching the appropriate video buffer. It also exposes a push path with timestamped sample buffers,
a shared audio/video timeline and backpressure when the renderer has enough queued data. Built-in
AVPlayer presentation on the same display could serve as a control with a different render workload
from FrameScrub with MetalFX enabled.
[Host-to-item time mapping](https://developer.apple.com/documentation/avfoundation/avplayeritemoutput/itemtime%28forhosttime%3A%29) · [Video item output](https://developer.apple.com/documentation/avfoundation/avplayeritemvideooutput) · [Queued sample-buffer synchronization](https://developer.apple.com/documentation/avfoundation/avsamplebufferrendersynchronizer) · [Video renderer readiness](https://developer.apple.com/documentation/avfoundation/avsamplebuffervideorenderer/isreadyformoremediadata)

Metal's drawable pool can block the thread calling `nextDrawable()`. Apple's dedicated render-loop
example runs a `CAMetalDisplayLink` on a render thread with its own run loop. Its update provides a
drawable and distinguishes the CPU deadline for `present()` from expected display time.
`MTLDrawable.presentedTime` supplies actual display timing when positive. This separation lets an
app measure the gap between the intended slot and the actual presentation.
[Apple drawable guidance](https://developer.apple.com/library/archive/documentation/3DDrawing/Conceptual/MTLBestPracticesGuide/Drawables.html) · [Dedicated Metal render loop](https://github.com/apple/game-porting-toolkit/blob/main/game-porting-skills/skills/presenting-metal-drawables/references/render-loop-detail.md) · [Present deadline](https://developer.apple.com/documentation/quartzcore/cametaldisplaylink/update/targettimestamp) · [Actual presentation time](https://developer.apple.com/documentation/metal/mtldrawable/presentedtime)

## What this explains in FrameScrub

The view's `CADisplayLink` callback advances `PlayerCore` on the main thread and then renders. The
core samples the current playback clock, chooses the last PTS at or before that time and can deliver
a later cached frame when the clock jumps past several source pictures. The same callback can then
wait for a drawable. `AudioOutput` already projects the sampled audio clock to current host time, so
discarding that projection would reintroduce a previously measured audio-buffer stepping problem.
[Display callback and drawable acquisition](../../Sources/FrameScrub/VideoView.swift#L752) · [Frame selection](../../Sources/FrameScrubCore/PlayerCore.swift#L963) · [PTS lookup](../../Sources/FrameScrubCore/FrameIndex.swift#L52) · [Audio projection](../../Sources/FrameScrubCore/AudioOutput.swift#L127) · [Playback measurements](playback-diagnostics.md#4k-source-over-smb-and-audio-clock)

The 6K trace includes runs with zero target-cache misses and missing source frames. Some runs also
show main-thread waits for drawables and late callbacks. These observations locate part of the issue
after decoding, but aggregate counts cannot attribute each loss to phase jitter, an unavailable
presentation buffer, a genuinely missed GPU deadline or compositor delivery. Using the next display
timestamp alone changes frame selection without giving the frame more time to be prepared. Supplying
drawables through a Metal display link removes the synchronous acquisition wait without guaranteeing
a complete image for every deadline. That explains why the experiments covered only parts of the
problem.
[6K comparisons](playback-diagnostics.md#local-4k5994-on-a-60-hz-display)

## A design to evaluate

1. Capture a bounded per-frame trace with PTS, intended refresh, actual callback host time, audio
   clock sample, decoder readiness, render reservation, CPU submission, GPU completion and actual
   presentation. Join the records by frame and playback generation. Classify planned holds, PTS
   bypasses, missed preparation deadlines and submitted frames without a confirmed presentation.
   Replay the same trace against alternative selection rules to control for the large differences
   between live runs.
2. Keep the audio master for exact-speed playback. Assign PTS intervals to predicted refresh slots
   with a carried fractional cadence and bounded phase correction instead of selecting anew from
   each callback time. Estimate how early to prepare the next frame from presentation feedback.
   Prepare video on an independent serial render path with a byte- and time-bounded queue and hand
   the presentation stage a ready image. Define the late policy explicitly. A short hold can cover a
   single unavailable frame. A stale FIFO backlog or persistent A/V drift may require a deliberate
   drop to catch up. Clear scheduled work on seek, source replacement, resize and clock
   discontinuities.
3. Measure available render lead before choosing queue depth. At a 6144 × 3172 drawable, one tightly
   packed `rgba16Float` target alone is about 149 MiB before allocator overhead and scaler
   intermediates. Extra lead can absorb bursts. Sustained GPU or compositor overload requires less
   work per frame. Keep interactive stepping and scrubbing on their low-latency path.
4. Evaluate display-rate matching separately as an optional playback mode. For exactly 60000/1001
   fps on exactly 60 Hz the required factor is 1.001, a 0.1% speed increase with matching audio
   correction. This removes the periodic cadence hold on that display if the actual rate matches the
   estimate. It cannot deliver a picture that misses its deadline. Source images with little motion
   between adjacent frames still require a separate content-level remedy.

A useful comparison is 60 fps at 60 Hz, 60000/1001 fps at 60 Hz and variable-frame-rate content. Use
a synthetic source with visibly distinct frame numbers, then the same 6K MetalFX workload. Measure
hold and drop counts, actual A/V phase, submission-to-display latency and memory. Inject callback
phase jitter separately from missed preparation deadlines to check that each case has the intended
recovery.
