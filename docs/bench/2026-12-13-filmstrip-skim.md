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
