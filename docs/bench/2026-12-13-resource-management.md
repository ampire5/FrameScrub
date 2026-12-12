# Playback, preview admission and optional features

Apple M4 Max (14 physical cores, three local preview slots), macOS 27.2.1, arm64 Release. Baseline 65b6b0e and the resource-management
working tree used the same QA bundle, stripped executables, isolated configuration and local files.
Each entry is the median of three fresh processes. No OS cache flush. The review runs used the
baseline first, then the candidate. The hidden plugin experiment alternated builds. The table uses the final candidate.

| Scenario | Before | After |
| --- | ---: | ---: |
| Window launch and close, peak RSS (MiB) | 135.7 | 132.8 |
| One hidden local HTML plugin, peak RSS (MiB) | 144.5 | 125.9 |
| Same plugin scenario, process user CPU (s) | 0.37 | 0.31 |
| Film during playback, first image (ms) | 283.6 | 282.6 |
| Film during playback, third image (ms) | 309.8 | 314.2 |
| Navigation ribbon, two destination pictures (ms) | 87.9 | 89.2 |
| Atlas first image (ms) | 115.7 | 58.1 |
| Atlas first 12 images (ms) | 449.2 | 418.8 |
| Atlas open, main-thread CPU (ms) | 6.91 | 6.97 |
| Atlas first revisit, main-thread CPU (ms) | 1.16 | 1.00 |
| Mosaic first pair (ms) | 159.4 | 108.5 |
| Mosaic motion checkpoint (ms) | 384.2 | 355.4 |

The hidden plugin comparison selects on-demand startup explicitly. The default still loads the
active hidden page for compatibility. RSS from `/usr/bin/time -l` covers the player process only.
It excludes separately running WebKit services. No-plugin and hidden-plugin runs measure different
configurations. These observations cannot isolate the editor's memory cost. Film includes the
250 ms dwell. Atlas opening used 0.06 ms more main-thread CPU. Mosaic first-pair times spanned
128–171 ms before and 99–191 ms after. Small samples and cache order limit throughput conclusions.
An earlier three-pair run before the last settings and trust changes measured 148.6 to 129.8 MiB
with the hidden plugin. The ribbon median in that run was 64.2 ms, so its speedup did not repeat.

## Reproduction

Use an isolated absolute `FRAMESCRUB_CONFIG_DIR` and invoke the app executable under
`/usr/bin/time -l`. Run each scenario with the same fixture in both builds.

- `--bench-close-window` exercises refresh, close and persistence. For the plugin comparison
  configure a local HTML page named Notes as the active tab of a hidden left overlay.
  Use `plugin-startup=on-demand` in the candidate. The page contains just a title.
- `--bench-timeline --bench-playing-film --fixture FILE` with the H.264 CFR GOP 250 test fixture.
  Record the first three deliveries before changing lens settings.
- `--bench-timeline --bench-navigation-ribbon --fixture FILE` with the local Grid source.
- `--bench-highlights 10-atlas --fixture FILE` with the 120 second activity fixture.
  Record round one and the first revisit in each process.
- `--bench-highlights 07-mosaic --fixture FILE` with the longer camera from the
  [synchronized pair](2026-12-12-camera-mosaic.md). Check alternate PTS and cancellation.
- Debug `--bench-plugin-startup` covers a hidden slot, background to on-demand demotion,
  first reveal, reuse, disable, restore and pinned startup. Debug
  `--bench-window-lifecycle local-cut DIR FILE1 FILE2` uses distinct copies of the CFR fixture.
  Check a single cross-source open for 20 seeks with editing off, then original, return and disable.
  The same playback check passed with the editor compiled out via
  `swift build --product FrameScrub -Xswiftc -DFRAMESCRUB_NO_CUT_EDITOR`.
- PreviewTests and PreviewWorkQueueTests exercise playback readiness, cancellation, priority,
  replacement, per-cache serialization and the single network admission limit.

The existing physical-core limit and network cap are unchanged. Playback signals readiness outside
the preview queue. An in-progress demux read can delay a higher-priority job until its next checkpoint.
These local measurements do not establish remote storage latency, Intel performance, aggregate GPU
usage or playback frame loss under sustained contention.

## Follow-up after extracting built-in tools

On the same Mac, compared the previous Review Preview above to the new arm64 Release with
all six tools available. The two binaries also differ in media track support. These are build
comparisons and cannot isolate a single feature. Three alternating fresh launches with no configured
pages and `--bench-close-window` produced median peak player RSS of 129.5 MiB before and 129.2 MiB
after. There is no material startup memory improvement in this scenario.

`FrameScrubBench settings --start stash --rounds 3 --settle 250` opens a real settings window.
One run per build, in milliseconds. Main-thread CPU includes work across multiple turns.

| Advanced | Previous | With built-in switches |
| --- | ---: | ---: |
| First visit CPU | 51 | 81 |
| First visit longest turn | 24 | 21 |
| Return median CPU | 12 | 12 |
| Return longest turn | 8 | 9 |

The new page has five more toggles. The first visit costs more CPU. Round totals were 90, 20
and 17 ms in the new build. Changing a setting took 2 ms. Physical Intel hardware was unavailable.

The normal build passed the window checks for mark rollback, A–B playback, prompt and sheet
teardown, Subject Focus worker admission, and virtual playback with catalogs disabled. A local
HTTP fixture registered a two-file cut in a real web page. The Release player crossed the join
while disabled, restored the listing from the same page, then discarded a replaced registration.
The Debug build with all six tools omitted passed the playback and tool-availability checks.
Also linked a build with diagnostic routing and report capture disabled.
