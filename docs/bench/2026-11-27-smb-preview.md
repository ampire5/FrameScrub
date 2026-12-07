# Adaptive preview pacing on mounted shares

Apple M4 Max, macOS 27.2.1, 2026-11-27. Six SMB mounts on three servers,
one existing video of at least 256 MiB per mount. All probes were read-only.
The numbers describe file service on these mounts, including server caching.

## Block reads

Each mount was tested separately using positional reads with client caching disabled
(`F_NOCACHE`). Three rounds each read 16 adjacent and 16 scattered 2 MiB blocks.
Throughput is total sequential bytes divided by read time. Latencies are per block.

| Mount | Sequential MiB/s | Sequential median ms | Scattered median ms | Scattered p95 ms |
|---|---:|---:|---:|---:|
| PC A | 108.9 | 13.0 | 12.3 | 34.3 |
| PC B | 53.0 | 33.5 | 35.1 | 59.5 |
| PC C | 88.0 | 17.8 | 31.1 | 51.8 |
| NAS A, disk 1 | 73.5 | 23.4 | 35.2 | 62.8 |
| NAS A, disk 2 | 71.1 | 24.0 | 52.1 | 127.8 |
| NAS B | 61.3 | 24.5 | 34.2 | 70.4 |

## Competing reads

A foreground worker read 64 adjacent blocks. A second worker issued a scattered
block at each interval, with at most one outstanding. Each cell gives foreground
MiB/s and foreground block p95 in ms. One short pass per interval, in order
250, 62.5, 125 ms, at varying offsets. Faster results in later passes can include
server cache and disk placement effects.

| Mount | 250 ms | 125 ms | 62.5 ms |
|---|---:|---:|---:|
| PC A | 108.2 / 51.8 | 136.3 / 26.4 | 115.3 / 28.5 |
| PC B | 56.0 / 56.2 | 48.6 / 71.6 | 46.9 / 75.7 |
| NAS B | 71.8 / 48.7 | 61.9 / 58.2 | 45.7 / 93.7 |

With both block times under 20 ms the player can try 62.5 ms. Up to 40 ms
it can try 125 ms. Beyond that it uses 250 ms. These bands distinguish the
fastest mount from the slower scattered reads above. The slower of the two
service times decides, with at least double the video's average byte rate
available for playback. Three samples of each kind qualify a mount. A spike
raises the estimate immediately, then each new sample closes a quarter of
the gap on recovery. Each kind expires independently after one minute.
Sub-millisecond samples are excluded to avoid promoting on client-cache hits.
The sampling window, expiry and playback headroom are engineering margins.

## FrameScrub hover delivery

`MountedPreviewBenchTests` opens each file through player preparation, then requests
24 widely spaced 160 px thumbnails through the real preview decoder. Each request
starts after the prior image arrives. Four passes use distinct timestamps in
fixed/auto/auto/fixed order. Client and server caches use their normal settings.
These are time-to-image measurements with an idle foreground, including decoding
and up to one 5 ms polling interval. The competing-reader experiment above
measures foreground I/O separately.

| Mount | Fixed median, two passes (ms) | Auto median (ms) | Fixed p95 (ms) | Auto p95 (ms) | Auto requests with shorter interval |
|---|---:|---:|---:|---:|---:|
| PC A | 248 / 249 | 154 / 235 | 347 / 292 | 279 / 277 | 20 / 48 |
| NAS B | 252 / 248 | 244 / 253 | 288 / 311 | 332 / 321 | 0 / 48 |
| PC B | 255 / 244 | 244 / 255 | 293 / 352 | 327 / 373 | 0 / 48 |

On PC A, median delivery improved by 5–38% across the two auto passes.
For the other two files the scheduler retained the base interval throughout.
Actual delivery varied with the selected frame, including at an identical interval.
To repeat, set `FRAMESCRUB_SMB_BENCH_LIST` to a local UTF-8 file containing one
mounted video path per line and run `scripts/test.sh --filter MountedPreviewBenchTests`.
