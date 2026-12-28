# Contact sheet preview sizing and scrolling

Real player window on the M4 Max, 960 × 640 pt at 2×. The local synthetic 720p H.264 and
4K HEVC Main10 files and the window harness are described in [Highlights verification](2026-12-12-highlights.md).
The harness uses an isolated configuration, a paused player and one utility decoder. These are
single-run checks with warm filesystem caches. First poster time includes any ready cache hit.
Opening CPU includes AppKit layout. Tile bytes count unique decoded images held by the view,
excluding the shared pool, decoder and compositor.

The reference Release build used 176 px motion, 160 px stills and 208 px hover. In the previous
three-tile mode it took 8.4 ms main-thread CPU to open, reached motion in 331 ms and filled
the page in 542 ms with 2.9 MiB of images. The updated bench opens through the keyboard.

A 226 pt tile at 2× requests 512 px after rounding up to the next multiple of 64. Ordinary previews
sample two seconds at up to 8 Hz and detail at up to 12 Hz. At larger window sizes, 12 tiles at
512 px have a worst-case sequence budget of 204 MiB for square RGBA
at 17 pictures each. One detailed tile at 1280 px and 25 pictures allows 156.25 MiB. Matching
posters share the first image where possible. Dense stills use up to 512 px, ordinary stills up
to 1280 px. Memory pressure drops motion and restricts new requests to 256 px.

The 4K development build check reached its first moving picture at 449 ms, filled the grid at
1959 ms and held 30.4 MiB. In the all-tiles check, a one-row pan after a 1.5× zoom kept all
eight overlapping sequences immediately. Four return visits selected the exact displayed PTS,
playback resumed from a playing entry, and the hidden window produced zero further updates.

## Intermediate three-tile Release results on H.264

The three-tile first visit took 10.2 ms main-thread CPU, 69 ms to the first poster, 334 ms to motion,
and 550 ms to fill the page at 512 px, holding 30.4 MiB. Returns took 1.2–1.8 ms of main-thread CPU.
The same pan, selection, resume and occlusion checks passed. FFmpeg logged an interrupted header
read during rapid switching. All four selections landed on the expected frame within 28–33 ms.

The modes scenario visits the following modes in sequence in one process. Time is until the last
requested tile starts moving, or until all posters appear for stills. Each wave stopped without
further updates.

| Mode | Ready (ms) | Retained images (MiB) |
| --- | ---: | ---: |
| Stills | 392 | 6.75 |
| Focus | 42 | 15.19 |
| Group | 127 | 32.06 |
| All | 528 | 108.00 |

## Earlier Release with three preview modes and a four-second timeout

The default changed to All. The H.264 first visit took 8.9 ms main-thread CPU. The first preview
moved at 266 ms and all 12 tiles had a picture at 592 ms. The selected image was 512 px wide.
Return visits took 0.78–0.91 ms of main-thread CPU. The row pan kept eight moving tiles.
The bench sent a right click and discrete controller commands to the real window, simulated
pointer locations across hover changes and scrolling, and verified exact landing and occlusion.
This did not test a physical device. FFmpeg logged a header read error during rapid cancellation.

| Mode | Ready (ms) | Retained images (MiB) |
| --- | ---: | ---: |
| Stills | 382 | 6.75 |
| Hover | 54 | 27.46 |
| All | 521 | 108.50 |

## Continuous previews and density changes

The density benchmark opens a 1600 × 1000 pt sheet at 2× on the local 45-second 4K HEVC file.
It waits for 12 ordinary stills, switches to 60 dense stills and alternates six times. The
first two changes use D and the remaining changes use the speed-hold command. The initial
Debug measurement used a visible window. After display lock the same view and media ran in
a borderless offscreen AppKit window with explicit visibility calls. This difference limits
comparisons of wall time, especially for layout and presentation.

| Debug run | First 60 (ms) | Ready on return | Return to 60 (ms) | Additional file reads on return |
| --- | ---: | ---: | ---: | ---: |
| Original per-tile seeks and shared poster pool | 6024 | 48/60 | 24.7–25.3 | 0 |
| Sequential GOP reuse and one alternate page | 1784 | 60/60 | 8.2–8.9 | 0 |

The initial sample used a 5 ms interval over 4 seconds. In the captured preview worker branch
111 samples were inside VideoDecoder.nextFrame and 9 in thumbnail rendering. The display
locked during profiling, so only the active portion informed this comparison. Cached bytes
alone had not eliminated repeated poster work. Retaining both layouts took 31.0 MiB of
distinct images for these stills. Returning from continuous previews also reuses existing
decoded pictures inside the new time intervals. At 960 × 640 pt, 45/48 dense cells were
ready immediately after All. A return to All restored 12 moving sequences synchronously.

Use `--bench-highlights 01-grid-density --fixture FILE` for the visible window or
`--bench-highlights 01-grid-offscreen --fixture FILE` for the isolated driver. The latter
also checks toolbar clearance at 0 and 48 pt, widths of 340, 420, 560 and 960 pt, three
roller reports per zoom step, range movement, animation beyond four seconds, pointer exit,
suspension, resumption and release on close. It cannot exercise a physical roller, the real
full-screen titlebar animation or WindowServer occlusion.

The installed Release passed the isolated 4K check. Initial fill took 1785 ms. Both dense
returns had 60/60 posters in 1.87 and 2.33 ms with zero file reads. The regular page returned
in 1.67–8.91 ms. The All → dense test borrowed 45/48 pictures before requesting missing ones.

## Smooth scrolling

The isolated AppKit driver at 960 × 640 pt now samples a ring step during motion and
after settling. It checks two precise inputs of 12 and 8 pt, return to the same range on
release, immediate direction reversal, and Hover under a stationary pointer. In a Debug
run on the same M4 Max and 4K fixture, initiating the 185 pt slide used 0.82 ms of main
thread CPU. The measured offset went from 185 through 81.5 to 0 pt. The intermediate
screenshot showed the outgoing row clipped below the fixed ruler. The 210 ms ease-out
runs only during settling. These measurements do not establish physical input latency
or frame pacing on Intel.
