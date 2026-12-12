# Window routing and source changes

## Reproduction

M4 Max, arm64 Debug, local storage, real AppKit window. Use an isolated app bundle and configuration
as in [the lifecycle measurements](2026-11-26-window-lifecycle.md). Put ten numbered copies of
`Tests/Fixtures/h264_cfr_gop250.mp4` in a temporary directory. Give each run its own state directory.
Use `--bench-window-lifecycle MODE STATE_DIRECTORY VIDEO...`. These are functional checks with
single-run timings. Some final checks ran alongside the unit suite, so timings do not establish speedups.

| Mode | Before extraction | After extraction |
| --- | ---: | ---: |
| open, last of ten opens, first blocked | 207.9 ms | 202.6 ms |
| close, final request superseded | 15.0 ms | 18.3 ms |
| picture, first frame presented | 185.1 ms | 175.3 ms |
| sequential-scrub, three presentations | 102.1 ms | 93.3 ms |

- `open` and `close` check a repeated path with different cancellation tokens before submitting ten
  opens. The stale token cannot finish the replacement. Finishing the live token leaves its reader
  usable. Each request must complete exactly once. Nine superseded opens and one success were observed
  in open mode. Closing superseded all ten. No cancelled request started metadata warmup.
  Two workers let the final request through while the first was gated. With
  `FRAMESCRUB_BENCH_OPEN_LIMIT=1` the final request waited for the gate and completed at 689.8 ms.
- `local-cut` needs two distinct local paths, each with at least five seconds of video. The worker
  fingerprints both files and builds a temporary two-span cut with no provider. A pause through the
  command path and 20 continuous seeks over the join produced one source open. The final displayed
  frame matched the target at 2.45 seconds on the second source. A plain open superseded a pending
  reverse seek. No delayed source open or warm reader survived. The separate catalog and editing
  scenario in [virtual cuts](virtual-cuts.md) requires a configured provider and was not run here.
- `sequential-scrub` checks recovery after a rejected presentation, reversal, focus, Home, replacement
  seek and file change. `precision-scroll` moved all 120 requested steps at 120 Hz, with and without
  sequential presentation, and all 36 steps at 36 Hz. See [scrub fixtures](live-scrub-cache.md).
- `--bench-key-help` opened and closed the search UI six times and restored focus. Main-thread CPU
  for opening was 23.59, 2.10, 1.90, 1.58, 1.37 and 1.31 ms. Closing took 0.28–1.28 ms.
  `--bench-timeline --bench-navigation-ribbon --verify-window-playback-controls --fixture VIDEO`
  passed Tab, pause, playback, fullscreen and prompt reuse. `--bench-close-window` exited within
  its watchdog deadline after sending Refresh and closing the player.
- `--bench-web-open` used an isolated local HTTP Range fixture with a delayed response, a missing
  file and a test extractor returning a fresh URL for the same item. The external link landed at
  the requested time. Cancellation and failure retained the previous video. Reopening from Recent
  and reconnecting restored the selected item and the paused four-second position.

The core checks are `PlayerKeyRoutingTests` and `VirtualCutTests`. The latter also verifies that
a reused row identifier with a different source or fingerprint cannot redirect a saved source time.

## Suite stability

An initial serial run timed out waiting for frames 3, 12 and 14 to be ready together before
the simulated playback tick in `countsFramesBypassedByPlaybackWithoutCountingSeeks`. With a
paused focus at 0, tier migration can legitimately compress distant frames. The original run
did not record their residency. The counter test now uses an uncompressed cache to keep the
test setup independent of migration timing. The readiness check, deadline and skip-count
assertions are unchanged. Production cache settings are unchanged. All four `PackedFrameCacheTests`
and the counter test passed together. A fresh serial pass of the complete suite reported
2154 tests, 22 skipped and zero failures.
