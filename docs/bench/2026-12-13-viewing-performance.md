# Viewing performance audit

Apple M4 Max, 14 physical cores, macOS 27.2.1, arm64. The control is a287b38.
Runs use isolated state and local files. The same QA bundle hosts both executables.
No OS cache flush. The results describe this machine, with no extrapolation to Intel or mounted volumes.

## Cameras and first presentation

For the window measurements, build both revisions in Debug with the same
`PlayerWindowController+ReviewBench.swift` (the control adds only the timing harness).
Use the 30/25 fps [camera pair](2026-12-12-camera-mosaic.md) with
`--bench-highlights 06-director-timing --fixture CAM1`. Three fresh processes perform
eight switches apiece. Each sends the actual shortcut and waits for source adoption and
completion of the review presentation path. Polling adds time to those checkpoints.
Trials 1–4 start at 7.6 s. Trials 5–8 start at 12.32 s. The two rates can require a different
picture on the first return. The check compares the displayed PTS with the nearest available
frame at each switch and checks the selected camera and pause state.

| Action | Observations per build | Median before, ms | Median after, ms |
| --- | ---: | ---: | ---: |
| Initial switch | 3 | 93.18 | 83.10 |
| Repeats at the same position (2–4 and 7–8) | 15 | 94.45 | 35.30 |
| Move and first return (5–6) | 6 | 83.83 | 65.78 |
| Open to first Metal presentation | 3 | 137.8 | 109.8 |
| Immediate first return to Recent, wall | 3 | 83.5 | 116.6 |
| Immediate first return to Recent, main CPU | 3 | 63.2 | 94.3 |

Cold switch samples overlap (87–94 ms before, 76–107 ms after). The repeat improvement is
more consistent. The manual path avoids a second demuxer and retains one verified inactive
angle. The 32 MiB picture limit and 8 MiB combined index payload limit reuse the existing
virtual-cut allowances. There is no second live playback clock or speculative network decode.
Even on a hit the destination must be reopened and verified. A file identity change rejects
the cached index and picture. A version mismatch rejects the switch.

Use `--bench-window-lifecycle picture STATE FILE` with the H.264 CFR GOP 250 fixture and
`FRAMESCRUB_BENCH_IMMEDIATE_HOME=1 --bench-window-lifecycle home STATE FILE1 FILE2 FILE3`
with three distinct copies (set the variable in the process environment). Run each from a fresh
state directory. The home case closes as soon as a decoded frame arrives, potentially before
the first drawable. It also checks toolbar order, focus, selected file, tab state and geometry.

A separate startup trace and sampling pass showed synchronous browser construction and native
toolbar layout overlapping the first decode. Starting the split early with toolbar staging held
back produced 131.7 ms to first presentation and 118.7 ms to immediate Recent. Allowing a first
toolbar item during decode gave 152.1 and 93.5 ms. The selected policy prioritizes opening video.
The first emergency return can exceed the 100 ms navigation target (107–138 ms wall,
88–111 ms main CPU). The normal reusable preparation starts after drawable submission.
The small number of launches makes these estimates sensitive to scheduling.

## Reverse scrub and memory

Use the local 4K60, GOP 240 fixtures from [the cache bench](live-scrub-cache.md).
Run Release with `--bench-cache-scrub FILE compressed matched-reverse-headless` and
`matched-forward-headless`. Count exact requests delivered before the next input.
The headless endpoint records delivery to the player delegate. A separate screen run checks
physical presentation. Three HEVC Main10 trials with pipeline instrumentation gave 138–143
of 288 backward requests on the control. The first attempt stopped decoding overtaken chunks
and regressed to 110–111. It was removed. Redistributing the forward allowance based on the
observed input interval and measured preroll delivered 155 in all three trials. The median
number of decoded insertions remained 199, final cache usage 249.17 MiB out of 256 MiB.
Forward delivery stayed at 288. This is still well below full-rate reverse delivery.
The predictor only applies to paused relative motion with an exact local file index.

Preview memory uses the established 32 MiB maximum and 200-entry ceiling. Normal, warning
and critical pressure produce limits of 32, 16 and 8 MiB. Under pressure a hidden player
admits no pooled pixels until it returns. These limits account for pool references only.
Visible views, Metal drawables, codec surfaces and other caches have separate lifetimes.
PreviewTests and PlayerCoreTests exercise priority, borrowing, pressure before attachment,
visibility, restoration and count-only eviction. The hover check exercises geometry changes
and pointer exit. A cache hit can serve a different view without making a second copy.

## Release cross-checks

Use the two stripped Release binaries alternately in the same QA bundle with separate process
launches, no concurrent builds, order control, candidate, candidate, control. The following are
individual runs, each with 288 requests. The screen endpoint counts Metal presentations.
Latency quantiles include only successful presentations, so the cohorts differ.

| Scenario | Control | Candidate |
| --- | ---: | ---: |
| HEVC Main10 reverse, screen | 142, 142 | 155, 155 |
| Same screen runs, p95 ms | 38.83, 40.86 | 46.52, 46.86 |
| H.264 reverse, delegate | 245, 244 | 288, 267 |
| HEVC Main10 forward, delegate | 288, 288 | 288, 288 |
| Idle decoder insertions over 3 seconds | 0, 0 | 0, 0 |
| Idle process CPU over 3 seconds, ms | 0.25, 0.35 | 0.75, 0.43 |

Use `matched-reverse-screen`, `matched-reverse-headless`, `matched-forward-headless` and
`idle-headless` respectively. Increased reverse coverage came with a higher presentation latency tail.
The three separately collected headless runs with instrumentation reported 8.12% → 11.88% of a core
for reverse and 1.91% → 3.44% for forward. Process CPU varied across passes and endpoints.

Three fresh Release runs with `FRAMESCRUB_STARTUP_TRACE=1` and `--bench-close-window FILE`
on the H.264 fixture measured open to first drawable submission at 167.3 → 141.6 ms median.
The `06-director-2` single-switch checkpoint stayed essentially flat (85.33 → 85.28 ms).
The camera shortcut bench provides the repeated-switch breakdown above. The first switch still
has to discover its partner. The first immediate return to Recent is the main navigation cost.
Subsequent returns in the final Debug check took roughly 34–37 ms in the third launch.

The GUI regression pass covered Mosaic cancellation and alternate PTS, Instant Replay exact return,
Atlas, grid selection and occlusion, virtual cut playback, superseded opens and sequential scrub.
One direct automatic director launch did not advance during the concurrent test suite. A separate
Launch Services run switched at a boundary and restored the original camera.
Two more isolated direct runs both changed camera at span 2 with zero reported time delta
and restored the entry camera. The initial failure remains unexplained.

For the repeated-seek control, the initial separate runs had p95 of 0.92 → 2.95 ms
(median of three per-run p95 values). An interleaved candidate/control/control/candidate
repeat with `local-seek-revisit-headless` had p95 of 3.11, 2.93, 3.28 and 0.86 ms.
All 14 repeated landings remained resident per pass and all requested timestamps matched.
In this repeat, HEVC reverse delegate delivery was 155, 142, 143 and 155, process CPU
13.63%, 11.58%, 6.94% and 7.56% of a core. The filmstrip playback check passed.
