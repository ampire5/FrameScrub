# Filter controls and independent filmstrip

2026-11-08. M4 Max, macOS 27.2. New controls; no filtering kernel or GPU-pass change.

## Empty ribbon reproduction

Candidate player had preview=no in Display settings. configurePreview returned before
constructing FilmstripPreviewLoader. Turning hover preview on and revealing the filmstrip
restored all ribbon images on the same paused local 4K/60 clip. Thus disabling a hover
picture incorrectly disabled an independent UI feature. The hover provider is now optional;
the filmstrip retains its own utility worker, bounds, foreground readiness and visibility gates.

## Native panel CPU bench

Compiled the actual ArtifactFilterPanelView source (only its module import removed for the
standalone compilation) and ArtifactFilterSettings with swiftc -O. A real 360x800 AppKit
window, autorecalculatesKeyViewLoop=true. CLOCK_THREAD_CPUTIME_ID includes layout/display
and CATransaction.flush. Prepared once, four hide/show returns; each edit batch selects all
algorithm and grain options and changes all four sliders through their actual actions.
The bench verifies resulting settings. No renderer or settings-file writes in this bench.

| Action | CPU ms |
|---|---:|
| First preparation / attach / layout | 41.889 |
| Return, four rounds | 1.104 / 0.682 / 0.529 / 0.800 |
| Whole control batch, four rounds | 4.140 / 1.453 / 1.328 / 1.410 |

Temporary harness/log: /tmp/filter-panel-bench. These measure this Mac, not Intel, and
exclude the shared host's animation, GPU work and PreferencesStore persistence.
No increasing cost across returns. Sliders commit on release; no new timer or polling.

## Final player verification

Release app: FrameScrub Filter Controls. Current candidate preferences copied into an
isolated config; prior app and config retained. preview=no explicitly confirmed in the
new config. Native UI: N toggled checkbox and bypass OSD; Option-N opened/closed the
shared Filters tab. Selecting Window updated its explanation; starting-settings button
persisted strength .5, threshold9, radius24, protection1 without resetting chroma/grain.
After restart those values remained. Filmstrip pictures filled across the ribbon on
pause with hover preview disabled, including after restart. Final visual check fixed the
first switch overlapping the slot capsule by reserving 60pt at the top of the scroll content.

Core:1855 tests/159 suites passed. The first full run caught one new Settings description
missing the default word; fixed and all35 Settings tests/4 suites passed on rerun.
InputMap regression was observed red before implementation; existing default-count
expectation was updated from135 to137 for N/Option-N. No duplicated bindings.
Release and strict codesign verification passed; independent scoped review found no
correctness issues. No new filtering passes, quality comparison or thermal claim here.

Final padded layout repeat: first45.446ms CPU; returns .957/.741/.459/.415ms;
control batches4.029/1.359/1.175/1.106ms. Same settings assertions passed.

## Filter scope and method controls, 2026-12-12

On an Apple M4 Max running macOS 27.2.1, the optimized standalone harness used the real
AppKit panel in a 360 × 800 pt window. It measured main-thread CPU with
`CLOCK_THREAD_CPUTIME_ID` through AppKit layout, display and `CATransaction.flush`.
It simulated the synchronous settings notification in memory. The baseline uses
`5c46c28`. Both variants prepare the panel, revisit it four times, and release a
single Deband strength slider four times under libplacebo logic.

| Action | Baseline CPU ms | Candidate CPU ms |
|---|---:|---:|
| First preparation and layout | 74.937 | 76.359 |
| Return | 1.102 / 0.605 / 0.476 / 0.461 | 1.449 / 0.753 / 0.559 / 0.542 |
| One slider action and layout | 0.914 / 0.585 / 0.497 / 0.458 | 1.079 / 0.707 / 0.601 / 0.560 |

The candidate's full refresh during slider edits took at most 0.1 ms CPU in the
optimized harness. In the actual Debug player, `FRAMESCRUB_STARTUP_TRACE=1` timed a
Deband strength edit at 7.6 ms CPU and 21.5 ms wall, with a 0.2 ms CPU refresh inside
the edit. The player used a paused local 640 × 360 H.264 test clip. These are one paired
harness run and one recorded player edit. The Intel budget remains unverified.

The harness verified Iterations in libplacebo logic, Texture protection in Adaptive window,
disabled deband settings in Off, and the saved values on returning. The player accessibility
tree confirmed those method changes and a keyboard-confirmed 0.63 Deband strength edit. With
Changed pixels selected, the second local clip kept the global comparison. Show Processed
restored the processed picture. Panel screenshots were taken on the same paused clip before
and after the UI changes. Temporary harness and player trace were kept outside the repository.
