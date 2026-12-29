# Camera Mosaic and Highlights verification

## Setup

Use the local fixtures from [Highlights verification](2026-12-12-highlights.md) and an arm64 Release preview
on an M4 Max. The AppKit player starts at 960 × 640 pt. Pass `--bench-highlights SCENARIO --fixture MEDIA`
to a separate instance. Set `FRAMESCRUB_HIGHLIGHTS_SHOTS` to an output directory for window snapshots.
Compare screenshots taken during motion by common sample time. The labels show each camera's actual PTS
relative to its start, so neighboring frame rates need not show identical labels.

- `07-mosaic` uses the longer 30 fps camera of a synchronized pair with a shorter 25 fps angle. Start at
  7.6 s, send the shortcut through the window, wait for a moving pair, select the other row and compare.
  Reverse navigation, resize to 520 × 380 pt, select an alternate and immediately send Escape. Verify the
  original paused frame. Reopen the same view and verify the actual PTS after adopting the other camera.
- `08-activity-cache` uses the 120 s activity fixture. Restore after a rail toggle, then check opt-in
  sampling while the rail is hidden and the stop condition after disabling it. The window uses SQLite in
  memory. The disk round trip is covered by ActivityMapCacheTests. See [activity reuse](2026-12-12-activity-reuse.md).
- `01-grid-3` reports the first motion separately from two moving tiles and a filled sheet. The first
  completed sequence starts the existing four-second clock. Later arrivals join the same clock.
  `01-grid-modes` checks posters, one, three and twelve moving tiles and an idle period after the timer stops.

## Resource bounds

The viewport has three columns, or five at 1450 pt and above. This keeps tile widths near the 300 pt
width seen in the standard window. Only one column moves. Each angle keeps up to twelve samples over
two seconds at 6 Hz, using the existing grid detail limit of 3 MiB per row. Other cells use the 160 KiB
poster limit. The paired worker opens one temporary destination per batch, uses the Director index and
cache limits and can queue one replacement. Navigation reuses overlapping posters and coalesces changes
at the preview cadence or the longer network settle interval. The fallback for reduced motion uses posters.

## Observations

Single local trials on the test Mac. First pair measures wall time from shortcut to the first selectable
picture. Return measures main-thread CPU for opening the retained overlay and layout, excluding decode.

| Camera files | First pair | Motion observed with at least four tiles | Return CPU | Alternate landing |
| --- | ---: | ---: | ---: | --- |
| H.264 CAM1 + CAM2, different rates | 203 ms | 414 ms | 2.11 ms | exact |
| Two copies of the 4K Main10 fixture, first camera + second camera | 1070 ms | 1364 ms | 2.20 ms | exact |

Both passed the narrow-window, busy Escape and repeat-open checks. The second fixture checks the name
parser and decoding load. The different-rate fixture and the VFR tests exercise time alignment.
Only the active file defines the browsable duration. Both recordings are assumed to start together.

| Living Contact Sheet | First poster | First movement | Two moving tiles | Previous two moving tiles | Twelve posters |
| --- | ---: | ---: | ---: | ---: | ---: |
| H.264 | 54 ms | 248 ms | 248 ms | 612 ms | 492 ms |
| 4K Main10 | 73 ms | 577 ms | 767 ms | 1199 ms | 2144 ms |

The previous column comes from the earlier Highlights run on the same fixtures. Cache state and
concurrent machine activity can affect these single observations. Both grids reported zero occluded
updates. All four motion modes stopped. Pulse completed eleven joins, Flow retained its published plan,
Conveyor and manual and automatic Director checks passed. The activity rail restored eleven measurements in
8.94 ms with an in-memory catalog, expanded to 22 while hidden and stopped when disabled.

The window capture helper fell back to AppKit snapshots. FFmpeg printed interrupted header-read diagnostics
during rapid grid cancellation, also present in the earlier run. The checks verified the selected frame after
each move. These runs cover local Apple Silicon only. Intel and mounted-share timings remain unmeasured.

The final serial test run reported 2140 tests with 22 skipped and zero failures in 197 s.
An earlier run caught an outdated binding count and a playback cache readiness timeout. The updated
binding test passed. The playback test passed three isolated retries and the final full run without
changes to playback timing or its test thresholds.
