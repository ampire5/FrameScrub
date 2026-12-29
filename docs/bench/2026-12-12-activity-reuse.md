# Highlights activity reuse

## Scope and limits

The analysis worker can restore completed measurements for the open file from the disposable media catalog. Its key uses the open file's path, device, inode, size and nanosecond modification timestamp. A duration mismatch or reader-version change invalidates the result. A new measurement verifies the identity before storing it. A mounted-file identity check runs outside the SQLite lock.

The payload stores a successful analysis window's timing, comparison scores and reasons. Unknown gaps remain unknown. No pictures, audio, user actions or preference profiles are saved. A cached peak may initially have just its time and explanation in the hover popover. Clear Media Cache removes this table along with the other disposable records.

Each window reuses the existing six-second analysis pass and its half-second comparison interval. A record is capped at 2 KiB for up to twelve comparisons. At most 166 windows can be restored or analyzed in one session, matching the prior limit of 2,000 source points divided by twelve. The activity table has an independent worst-case payload ceiling derived from the catalog's metadata limits. With defaults, it keeps at most 32,768 window records or 64 MiB of payload, excluding SQLite overhead. Replacing a record refreshes its write order.

Auto analysis is an explicit choice for this visit. One idle opportunity after a half-second pause schedules one more window in the largest remaining gap. A foreground action or hidden window suspends work. Completion, an error, a gap too short to sample, or the window cap ends expansion. The schedule uses the same utility worker as manual analysis. The half-second delay spaces automatic work at the sampling interval and does not change the video sampling rate.

## Reproduction

Run `scripts/test.sh --jobs 4 --no-parallel --filter 'ActivityMapCacheTests|ActivityTests|MediaCatalogTests'` to exercise real disk persistence, index invalidation, resource limits and cleanup. The storage tests use disposable fixture paths.

Use the 120-second activity fixture and the isolated real-window app from [Highlights verification](2026-12-12-highlights.md). Run `--bench-highlights 08-activity-cache --fixture PATH`. The app uses a private in-memory SQLite connection for this scenario. The restoration interval includes the rail toggle and delivery of a nonempty restored snapshot. Disk lookup and cold decoding costs require separate measurement. The test also checks that enabling automatic expansion increases sample count, then disabling it prevents another sample being published during the next 750 ms.
