# Playhead Focus and transport

Apple M4 Max, arm64, macOS 27.2.1, Debug, 13 December 2026. These local checks do not
measure Intel Macs or network playback. Run each case with a disposable preferences domain.

```sh
fixture="$PWD/Tests/Fixtures/h264_cfr_gop250.mp4"
mkdir -p .build/double-lens-shots
scripts/bench/timeline.sh .build/debug/FrameScrub --offscreen --fixture "$fixture" --shots "$PWD/.build/double-lens-shots"
scripts/bench/timeline.sh .build/debug/FrameScrub --bench-playing-film --fixture "$fixture"
scripts/bench/timeline.sh .build/debug/FrameScrub --bench-film-prewarm --fixture "$fixture"
scripts/bench/timeline.sh .build/debug/FrameScrub --bench-film-click-cache --simulate-visible --fixture "$fixture"
scripts/bench/timeline.sh .build/debug/FrameScrub -- --bench-transport-layout --fixture "$fixture" --overlays
```

## Main-thread CPU

The AppKit bench uses CLOCK_THREAD_CPUTIME_ID. The first two rows show the range across five
rounds with the old and new views. The baseline completed these rounds before hitting an outdated
assertion for the folded bar height. The folded height is 71 pt including the transport margins.

| Action | Before (ms) | Double lens (ms) |
| --- | ---: | ---: |
| First layout | 18.66–21.73 | 20.07–24.83 |
| Position update, round median | 0.75–0.78 | 0.58–0.71 |
| First popover open | — | 36.12 |
| Subsequent opens, nine rounds | — | 4.33–9.72 |

Settings tabs were switched through the live popover and laid out in each pass.

| Pass | Motion (ms) | Filmstrip (ms) | Image (ms) | Mini Strip (ms) |
| --- | ---: | ---: | ---: | ---: |
| 1 | 12.17 | 18.45 | 16.92 | 8.59 |
| 2 | 12.39 | 17.44 | 13.85 | 7.82 |
| 3 | 11.22 | 17.75 | 17.54 | 9.59 |

## Input and media

The original build waited 150 ms before a 145 ms reveal. The revised build begins a 115 ms reveal immediately and defers only new hover requests. The AppKit bench moved playback
while pointing at 16 s and verified the same target after the reveal and on click. It also exercised
wheel refinement without a seek, grip drag, an upper-row click, double-click collapse, and edit handles.
The transport layout check covered compact and full controls, VR, keyboard focus and overflow actions.

A 900 pt window with the 48 pt preference prepared seven distinct timestamps from the 20 s H.264
fixture while folded. The cold worker stayed gated until foreground readiness. Five clicks with an
already cached destination took 0.16–0.82 ms of main-thread CPU each and required zero new decodes.
The visible queue still admits one read at a time. The second row reserves up to 11 of the existing
65 slots so it can fit alongside both peaks even in a 5120 pt window.


## Cold detail and crop checks

Run the real view with a local 16:9 clip and an empty, disposable preferences domain.

```sh
mkdir -p .build/lens-rows
scripts/bench/timeline.sh .build/debug/FrameScrub --bench-lens-rows --fixture "$PWD/Tests/Fixtures/h264_cfr_gop250.mp4" --shots "$PWD/.build/lens-rows"
```

The bench primes the primary row, suspends the loader, opens the extra row and moves the pointer
to a distant picture. It checks the alpha at all 11 upper cell centers before any new reads,
then resumes delivery. It samples a narrow cell near the top at 0% and 100% side crop to verify
transparent space and full coverage respectively. The decode count must stay flat across fit changes.

| Local source | Base decodes | Decodes after hover while blocked | After refinement | After both crop changes |
| --- | ---: | ---: | ---: | ---: |
| H.264, 600 frames, GOP 250 | 8 | 8 | 21 | 21 |
| HEVC, 3840 × 2160, 60 seconds | 12 | 12 | 25 | 25 |

In the initial build every upper tile was blank while blocked, and the enlarged target could lose its
picture. In the revised build the row reuses cached images, marks substitutes with ≈ and retains each
cell's intended time for clicks. The target was already expanding at the 55 ms check. This measures
warm primary pictures with cold details. A completely cold file still needs its first decode.
