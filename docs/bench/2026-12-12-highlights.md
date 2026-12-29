# Highlights window verification

The starting source revision was `d52967c`. The app already had a full and mini filmstrip, exact frame
indexes, the shared byte cache and adaptive network preview pacing. The sequential scrub coordinator and
cache filler already prioritized foreground frame delivery. Existing Recent and Stash activity tracked
viewing and resume. There was no prior contact sheet, camera switcher, Peek mode or per-file watched-range
layer to integrate.

## Setup

- MacBook Pro with M4 Max and 36 GB of memory, macOS 27.2.1, a 3072 × 1728 pt display at scale 2, and
  960 × 640 pt player content. The foreground window ran through LaunchServices under a separate bundle
  identifier with an isolated resume store and configuration.
- The neutral H.264 sample is 1280 × 720, 30 fps, 120 s, with six-second GOPs, burned-in time and frame
  numbers, and an AAC pulse at one-second intervals. The activity variant includes two recurring
  changes that cover different parts of the picture. The HEVC Main10 sample is 3840 × 2160 at 30 fps
  for 45 s. The paired H.264 files have the same start, 30 and 25 fps, with a shorter second camera.
- Tests and benchmarks ran serially. Local reads were from the internal SSD. SMB runs used copies of
  the synthetic fixtures on a mounted share. A new process reset the in-process caches on each run.
  macOS's filesystem cache was retained.

Use the standard fixture set for `scripts/test.sh --jobs 4 --no-parallel`. For the real-window checks, use
a separate QA app bundle with the Release executable and pass `--bench-highlights SCENARIO --fixture MEDIA`
through `open -n -W -a`. The scenarios are `01-grid-3`, `01-grid-modes`, `02-pulse-3`, `03-map-3`,
`04-flow-3`, `05-conveyor-2`, `06-director-2` and `06-director-auto`. Pulse and Flow expect the
120-second sample. Set `FRAMESCRUB_HIGHLIGHTS_SHOTS` to an existing output directory to write snapshots.
The benchmark checks the visible player window and controls pointer input during timed grid trials.

## Ordinary playback before and after

These are Release `--bench-cache-scrub … compressed local-seek` frame-delivery results on the synthetic H.264 file,
with Highlights closed. The two builds ran in baseline, new, new, baseline order. Each run delivered
12 of 12 single jumps, 12 of 12 superseding jumps and 192 of 192 frame steps.

| Run | Single jumps p50 / p95, ms | Superseding jumps p50 / p95, ms | Frame step p95, ms |
|---|---:|---:|---:|
| Baseline 1 | 25.33 / 25.60 | 25.40 / 25.56 | 0.02 |
| Highlights 1 | 25.01 / 31.57 | 25.01 / 25.79 | 0.01 |
| Highlights 2 | 25.04 / 29.78 | 25.10 / 25.47 | 0.03 |
| Baseline 2 | 25.02 / 28.48 | 25.10 / 25.36 | 0.02 |

With 12 observations, p95 and p99 are the same in these runs. Single-jump tails varied by a few
milliseconds and median delivery was near 25 ms throughout.

The final packaged app delivered the same 12 single jumps, 12 superseding jumps and 192 frame
steps. Their medians were 25.35, 25.32 and 0.00 ms, with p95 of 27.97, 35.68 and 0.01 ms. The
final superseding-jump tail varied more than the earlier runs.

## Living Contact Sheet

Release observations from the default three-tile motion wave. Motion time is when at least two tiles
had switched actual PTS. CPU for opening the grid includes the first AppKit layout. The four raw
landing samples per source end at Metal presentation.

| Source | Open CPU, ms | First poster, ms | First motion, ms | 12 posters, ms | Four presentation latencies, ms |
|---|---:|---:|---:|---:|---|
| H.264 SSD | 8.8 | 46 | 360 | 484 | 36.4, 24.2, 30.8, 24.5 |
| H.264 SMB, run 1 | 7.7 | 31 | 914 | 3270 | 49.4, 64.9, 65.9, 40.2 |
| H.264 SMB, run 2 | 7.0 | 44 | 798 | 3334 | 49.5, 60.3, 60.6, 49.0 |
| HEVC Main10 SSD | 7.4 | 63 | 1199 | 2239 | 197.7, 113.6, 75.8, 177.7 |
| HEVC Main10 SMB | 6.3 | 144 | 1094 | 3332 | 260.5, 131.0, 43.7, 165.0 |

These runs checked exact PTS, cancellation after three zooms and a page move, selection from active
playback, and zero picture updates while the window was ordered out. Repeat layout CPU was under
1.1 ms in the recorded runs. The active wave retained 3,027,456 bytes of actual pictures after the
visible grid filled.

Release testing exposed a race between foreground admission and the grid. A briefly interrupted
AVIO cursor could look like a failed file read after playback became ready again. The cursor now
latches the interruption and the grid retries its current request after readiness returns. The test
also separates visibility from input focus so another foreground app cannot cancel a timed wave.

The motion-mode comparison was one sequential H.264 SSD run, from an initially cold in-process
cache. Later modes inherited ready posters and cached bytes. Reported RSS is the process high-water
mark since launch and includes the ordinary player cache. CPU covers preparation and the finite
wave. The test checked that each mode parked and stopped producing updates.

| Mode | First usable result, ms | Main / process CPU, ms | Peak RSS, MiB | Grid images, MiB | File reads, MiB |
|---|---:|---:|---:|---:|---:|
| Posters | 406 | 155 / 1133 | 1187 | 0.66 | 88 |
| One moving tile | 68 | 174 / 633 | 1685 | 1.46 | 2 |
| Three moving tiles | 193 | 91 / 325 | 1685 | 3.05 | 0 |
| All 12 moving tiles | 571 | 227 / 754 | 1704 | 10.23 | 8 |

The three-tile default keeps the screen moving at several positions with about one-third of the image
bytes retained by the all-tile wave. File read totals depend on the launch order and cache state.
The pause, focus and memory-pressure paths can shorten the wave and keep the posters ready.

## Review programs and camera changes

- **Pulse** played 12 excerpts totaling 24 s of selected material and parked on the final frame.
  The 11 observed join waits in ms were 31, 31, 47, 95, 48, 46, 30, 30, 31, 65 and 30.
  These waits were sampled at 5 ms intervals from request detection to presentation confirmation.
  The playback trace recorded 12 audio generations and 2,438 clock samples with zero dropped events.
  The first audio clock sample arrived in 34.4 ms p50 and 52.3 ms p95. The device clock continued up
  to 26.7 ms past the last bounded buffer. The buffer schedule trims PCM at the fragment end.
  The test used the audio render clock as its endpoint.
- **Heatmap and Flow** ran the activity worker on a mounted SMB fixture and confirmed a real peak
  landing. After the first expansion result, approximately 9.2% of the file was measured with four
  peaks. The Flow window kept the published 12 excerpts as measurements arrived and applied a
  new draft while staying on the paused excerpt. The later measured coverage in that run was 13.75%.
  A synthetic comparison with five annotated changes included all five with Flow at the same
  24-second budget. The equally spaced Pulse preview missed those five designated changes.
- **Conveyor** kept both adjacent posters around one video surface. A rapid forward, forward,
  back sequence landed on the final request. Switching through the grid kept the same span and
  pause. At 520 pt, the compact side targets were ready with zero animations after settling.
- **Smart Director** retained the pinned camera when a pending request was canceled and refused
  the shorter camera outside its coverage. The 25 fps and 30 fps clips matched at the requested
  common timestamp. Both final runs of the packaged app switched on the second fragment with
  0 ms measured source-time difference and restored the entry camera on cancellation. The policy
  keeps the current camera when the alternate is unready. The quality policy is experimental.

The hardware and acoustic checks used one Apple Silicon system and the Core Audio render clock.
Intel, separate GPU utilization, physical audio loopback and VoiceOver interaction remain unmeasured.
WindowServer capture was unavailable to the QA profile. The snapshots come from the live AppKit
windows and the Metal surface can be blank in those snapshots.

The full fixture suite passed with 2,133 Core tests reported, of which 22 were skipped, and all 45
Settings tests passed. The focused feature checks cover nonzero and variable PTS, late generations,
canceled reads, exact frame selection, plan joins, signal coverage, adjacent excerpts and camera
readiness.
