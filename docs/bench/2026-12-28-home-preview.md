# Home video cards and preview tabs

Debug window lifecycle harness on an Apple silicon Mac, macOS 27.3.1. Three synthetic local
640 × 360 H.264 clips, 12 seconds each at 24 fps. Run with a separate state directory.

```sh
FRAMESCRUB_BENCH_HOME_GRID=1 .build/debug/FrameScrub --bench-window-lifecycle home "$state_dir" "$media_dir"/*.mp4
```

The harness opens three files in succession before closing to Home. It exercises a narrow
512 pt window, then tests pin restoration and the contact sheet in a 1120 × 720 pt content
area. It checks the selected URL, opening tab ID, keyboard focus, paused transport and Escape.
The sheet time ends when the sheet opens, before all moving previews are available.

| Run | First Home CPU | Second CPU | Third CPU | First visible | Second visible | Third visible |
|---|---:|---:|---:|---:|---:|---:|
| Initial integration | 143.2 ms | 22.5 ms | 17.5 ms | 159.2 ms | 49.8 ms | 53.5 ms |
| Batched poster updates and lazy surface setup | 145.4 ms | 18.9 ms | 22.3 ms | 152.7 ms | 38.9 ms | 49.8 ms |

The first close exceeds the 100 ms target. A 1 ms sample of the debug harness found 78 samples
under window layout, including 40 under toolbar layout and 16 applying the sidebar width.
The files switch before normal browser preparation completes. The harness skips background
preparation when macOS reports a covered window. The figures do not establish a speedup.
No physical Intel result is available.

The initial visible run verified Metal activation and reached the sheet in 32.5 ms.
The final run reported an occluded window, verified native fallback and reached the sheet
in 29.2 ms. PosterPlaneTests also drives the visible and hidden paths with a real Metal device
and checks restoration of the native pictures. The poster plane has one pending render and
one invalidation, with a 64 MiB per-surface ceiling (16,777,216 BGRA pixels). The preview strip
retains up to 16 already delivered images of up to 2 MiB each. These are memory ceilings.
The shared atlas keeps its existing measured upload lane count.

## Video card presentations

The lifecycle harness sends the toolbar action in the same Debug window with Metal active.
The original window toolbar exposed four buttons at 720 and 1120 pt and collapsed
to a menu at 512 pt with the sidebar open. These samples use three local H.264
clips. Command CPU uses the main thread clock. Wall time runs through delivery of all
three layers and excludes scan-out. The first process starts without stored storyboards.
The final run reopens them from disk. All times are milliseconds.

| Mode | First process CPU | First process wall | Final CPU | Final wall |
| --- | ---: | ---: | ---: | ---: |
| Cover | 0.338 | 124.46 | 0.412 | 11.79 |
| Strips | 0.740 | 85.49 | 0.742 | 14.81 |
| Sheets | 0.760 | 0.87 | 0.652 | 0.79 |
| Cover, return | 0.383 | 0.47 | 0.339 | 0.53 |

One utility worker reads one file at a time. Cover and Sheets share a 576 × 324 atlas.
Strips renders five square cells at 256, 384 or 576 pixels per side. Hover demand
uses nine full frames at 480, 720 or 960 pixels wide. A large skim costs about 18 MiB,
a large strip 6.3 MiB. A 64 MiB decoded raster budget holds a large skim and seven
large strips. This ceiling excludes decoder and Core Animation storage. The worker
reserves a sheet for each visible card, using 96 px tiles when 192 px tiles exceed the budget. These are memory limits, not saturation measurements.

The harness checks temporary sheets, manual skimming, hover exit, direct playback on double click,
Option-click for the contact sheet, neighboring
sheets, Escape, Space tap and hold, and cancellation during open. In the occluded path it
explicitly supplies the fixture batch to exercise overlay layout. KeyframeThumbnailTests
checks cold and reopened variants, cancellation and replacement under the same file name.
No SMB or Intel timings were measured here.

## Indexed folder search

HomeScreenKit's `SidebarFolderSearchTests.indexedWindowSortRounds` opens search in a real
AppKit window on the same Apple silicon Mac. A mock supplies 200 folders, with 100 shown.
The main thread clock measures the command and delivery through layout, excluding debounce
and network time. All values are milliseconds.

| Run | Open search | First size sort | Reverse | Reverse again | Final reverse |
| --- | ---: | ---: | ---: | ---: | ---: |
| Isolated | 20.2 | 9.9 | 9.6 | 8.4 | 9.4 |
| Alongside other tests | 4.3 | 16.0 | 21.2 | 15.7 | 14.7 |

These runs do not cover server latency or Intel Macs.

## Switching with resident frames

With three test clips, Cover loaded and no dedicated Strips images in memory,
the window harness checks the number of strips attached synchronously, before
waiting for sharp rasters. A 2 ms sample of the previous path showed
CardStoryboard.cached → ThumbnailStore.image(predecode:) on a utility worker.
Opening a cached layout can involve a disk read and image decode without seeking
the source video again.

| Cover → Strips | Immediate strips | Time through all sharp layers (ms) |
| --- | ---: | ---: |
| Previous | 0/3 | 21.10 |
| Shared atlas preview | 3/3 | 22.47 |

The gain is immediate coverage. The second run overlapped a build and does not
show a reduction in refinement time. A subsequent switch through Strips, Sheets
and Cover asserted three visible layers and no new worker on every switch.
The harness also selects the individual Card Details menu commands and checks
the hidden and hover states. Captures cover two and three columns of strips.

## Adaptive video cards

In the same Metal window, resize while skimming a poster, select Cover at the smallest
size and step up and back. The harness checks that shrinking clears the active skim,
that small posters have no storyboard work after pointer movement, and that Cover
returns on enlargement. Main-thread CPU includes the slider value change and synchronous
window layout. It excludes asynchronous decoding and screenshot capture.

| Picture width (pt) | First visit (ms) | Return (ms) |
| ---: | ---: | ---: |
| 68 | 1.91 | 1.88 |
| 125 | 1.77 | |
| 154 | 1.80 | |
| 197 | 2.28 | 2.55 |
| 403 | 2.34 | |
| 823 | 2.63 | |

These measurements cover the three-clip fixture on Apple silicon only.

## Development dependency

This preview uses the HomeScreenKit working branch `framescrub-home` based on 0.23.0 in
SwiftPM edit mode. The tagged 0.23.0 alone lacks FilePreviewTabs, saved pins and PosterPlane.
The indexed sidebar also needs the new HomeEverything product.
The release pins stay unchanged during development as described in [Kits and branches](../kits.md).
A published kit containing those APIs is required before this app change can ship.


## Six presentations and shared samples

Same three clips and lifecycle harness on Apple silicon, active Metal window. Direct controls
were visible at 720 and 1120 pt, collapsed at 512 pt. The first visit to Cover populated the
sample atlas. Switching to Strips initially requested another raster, taking 100.19 ms to settle.
Keeping the 480 px master whenever the remaining visible cards fit removed that read.

| Presentation | Main thread CPU ms | All visible previews ready ms |
| --- | ---: | ---: |
| Cover, first visit | 0.32 | 112.96 |
| Strips | 0.58 | 0.63 |
| Sheets | 0.51 | 9.04 |
| Scenes | 0.25 | 0.30 |
| Cover, return | 0.30 | 0.40 |

The warm loop asserted three immediately available layers and no pending worker for each
of Strips, Sheets and Cover. Cinema used original pictures. Hold, tap, escape, double click,
pinned return and zoom-out cancellation passed. Intel and large network folders remain unmeasured.

A second Metal pass used three 12-second synthetic H.264 test patterns, 360 × 640, 480 × 480
and 640 × 360. The original Cinema row left unused horizontal space around vertical clips.
At a reference aspect of 1.2 the three pictures occupy the available row more evenly. The
narrowest card suppresses the technical row. The window harness again passed the warm loop,
direct double click, Space tap and hold, pinned return and contact sheet navigation.

## Shared grid controls and folder covers

Apple M4 Max, macOS, synthetic fixtures. FrameScrub `--bench-home-updates` checks the
breadcrumb in the window toolbar and checks that history, shape, preview modes, sort
and zoom are visible above the scroll view. The release run learned all five video
durations with zero card hides and returned to all seven expected cards.

Loupe's `--native-folder-bench` used 96 folders. With `LOUPE_FOLDER_COVER_BENCH=1`
and `LOUPE_COVER_TEXTURES=native`, the timed window owns demand so the visible
window cannot replace it. Each accepted request ran to completion without input.
All 16 textures were ready at every position. The measurements below are elapsed
milliseconds in debug builds, including source work, composition and Metal upload.

| Mode | Top | Middle | Bottom | Reverse | Return |
| --- | ---: | ---: | ---: | ---: | ---: |
| Posters | 88 | 256 | 55 | 20 | 38 |
| Sheets | 243 | 257 | 56 | 22 | 40 |
| Strips | 121 | 287 | 71 | 22 | 39 |

The separate Strips window run confirmed presented covers at all five stops.
The earlier synthetic 12/16 timeout had competing viewport demands, so it cannot
serve as a controlled baseline.

## Glass controls and new tabs

The current FrameScrub Debug lifecycle run on Apple M4 Max used a local H.264
fixture with Metal active. All six preview choices stayed visible in the grid row
at 720, 512 and 1120 pt with the sidebar open. The first Cover command took
0.23 ms of main-thread CPU and delivered its layer in 38.24 ms. The next Strips,
Sheets and Scenes commands took 0.40, 0.31 and 0.25 ms of main-thread CPU.
The run exercised direct video opening, a pinned tab and contact sheet return.

The Home updates harness opens a second tab via the actual plus button. It checks
the start page against the bottom of the strip, the recent video callback, Recent,
Files, Back and switching between tabs. The kit tests exercise Command-T,
restoration from JSON and explicit folder opens.

### Start page, final Debug pass

On the same Mac, the real Home window in --bench-home-updates took 39.12 ms
of main-thread CPU for the first New Tab including layout. Three Recent visits
took 16.49, 15.76 and 17.52 ms. Back to Start took 5.04, 8.74 and 6.48 ms.

## Cover tab and pointer stability

Run `.build/debug/FrameScrub --bench-home-updates --verify-cover` on macOS.
The Apple silicon Debug run used a visible 1540 × 1020 pt window, 232 pt target size
and two folders of 28 fixture copies each. Each viewport contained 25 cards.
The test sends the preview pointer callback directly and samples card frames and
attached layers every 16 ms for 15 samples per return. These are view measurements,
not display scan-out times.

| Check | Before | After |
|---|---:|---:|
| Other cover layers replaced during one skim | 1 | 0 |
| Ready covers at first sample on folder return | 0/25 | 25/25 |
| Ready after ten skims (intermediate build retained old skims) | 19/25 | 25/25 |

The three warm tab switches used 9.35, 8.79 and 8.19 ms of main-thread CPU
inside selectFileTab. No physical Intel measurement was available.
A cold aspect-fit placeholder measured 218.2 pt across and shrank to 206.2 pt
when its poster arrived. The warm cache restores the fitted rect before display.
At the default 480 × 270 BGRA poster size, two folders of 28 cost 27.7 MiB
before row padding. The folder NSCache targets 32 MiB. Larger posters, more tabs
or memory pressure can cause misses. Within the separate 64 MiB storyboard budget,
two sets of 25 sheets at 576 × 324 and one 2880 × 1620 skim cost 53.4 MiB.
