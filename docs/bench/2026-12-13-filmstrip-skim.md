# Single-row filmstrip and skimming

Apple M4 Max, arm64, macOS 27.3, debug build. Local H.264 CFR fixture with a 250-frame keyframe interval.
Intel, mounted files and live streams remain unmeasured.

Run each case with a disposable preferences domain.

```sh
fixture="$PWD/Tests/Fixtures/h264_cfr_gop250.mp4"
bin=.build/debug/FrameScrub
mkdir -p .build/skim-shots
scripts/bench/timeline.sh "$bin" --offscreen --fixture "$fixture" --shots "$PWD/.build/skim-shots"
scripts/bench/timeline.sh "$bin" --bench-playing-film --fixture "$fixture"
scripts/bench/timeline.sh "$bin" --bench-film-prewarm --fixture "$fixture"
scripts/bench/timeline.sh "$bin" --bench-film-click-cache --simulate-visible --fixture "$fixture"
state=$(mktemp -d)
FRAMESCRUB_PIPELINE_REPORT="$state/report.json" scripts/bench/timeline.sh "$bin" -- --bench-window-lifecycle hover "$state" "$fixture"
```

Settings section changes in the real popover, main thread CPU milliseconds measured with CLOCK_THREAD_CPUTIME_ID.

| Section | First | Return 1 | Return 2 |
| --- | ---: | ---: | ---: |
| Filmstrip | 15.58 | 7.62 | 7.70 |
| Crop & Fit | 5.80 | 5.05 | 4.70 |
| Motion | 10.24 | 5.52 | 5.35 |
| Mini Strip | 5.40 | 4.18 | 4.85 |

The timeline bench checked Shift-drag, Escape cancellation, wheel refinement, click jitter, grip resize and reset,
and restoration of the placement and height. Playback delivered all three keyframes. Prewarm prepared all three
before reveal. The click-cache check used simulated visibility because the system reported the test window occluded.
Five clicks reused the cached picture with zero new decodes.

The window lifecycle check sent three pointer positions in succession, ending at 13.5% of the file.
Both presentations resolved frame 81 (preceding keyframe 0) without moving playback. The 128 pt image plus
label occupied 155 pt above the film. In-window mode showed only the 23 pt label above the controls.
One initial run timed out waiting for the last frame. A retry and three consecutive runs in fresh state
directories passed, including geometry changes and clearing the overlay on exit. The timeout cause is unconfirmed.

## Continuous preview during a cold sweep

On the same machine, open a fresh state directory for each file and run the hover scenario with the sweep enabled.

```sh
state=$(mktemp -d)
FRAMESCRUB_SKIM_SWEEP=1 FRAMESCRUB_PIPELINE_REPORT="$state/report.json" \
  scripts/bench/timeline.sh "$bin" -- --bench-window-lifecycle hover "$state" "$fixture"
```

The test holds at 13.5% until the first picture, then drags through 96 positions spaced 12 ms apart.
It checks overlay visibility or floating image height immediately after each event and samples the displayed
timestamp after the sleep. It requires the final exact frame and unchanged playback after cancellation.
In-window runs first. Above Filmstrip shares the warmed caches. The OS reported the window occluded.
The final scheduler test simulates visibility to admit film requests. Baseline and retention-only runs
had no visible-row scheduling. Counts measure AppKit state and cached image identities, not screen capture.

| Change | First picture in window (ms) | Gaps in window / above | Distinct timestamps in window / above |
| --- | ---: | ---: | ---: |
| H.264 baseline | 66 | 96 / 96 | 37 / 36 |
| H.264 retain picture | 67 | 0 / 0 | 41 / 40 |
| H.264 progressive seek | 30 | 0 / 0 | 46 / 48 |
| H.264 continue forward | 26 | 0 / 0 | 93 / 95 |
| Local 4K HEVC baseline | 732 | 96 / 96 | 0 / 3 |
| 4K retain picture | 745 | 0 / 0 | 0 / 3 |
| 4K progressive seek | 141 | 0 / 0 | 10 / 11 |
| 4K continue forward | 191 | 0 / 0 | 16 / 18 |

These are individual runs. The last run overlapped a release build. A separate 4K forward run took
103 ms to first picture. Progressive times include an approximate first picture. Baseline sampling showed
waiting, with hardware preview decode averaging 722 ms versus 10 ms rendering on 4K. The first output
now comes from the same decoder before continuing toward the exact position. No additional workers.
Both files finished with eight distinct cached images for eight cells in both placements. The H.264
fixture has only three keyframes. The final exact targets were frames 541 and 13003 respectively.
