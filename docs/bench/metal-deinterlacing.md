# Deinterlacing on M4 Max

2026-12-28, 14 CPU cores, arm64, debug Swift test harness with optimized static
FFmpeg d65878e7c9fa and the [Metal patches](../../third_party/ffmpeg/README.md).
Source was 3840×2160 HEVC, 10-bit, about 60 Mbit/s, 29.97 fps, top field first.
Use a local interlaced clip at least 26 minutes long to repeat the sampling plan.

```sh
FRAMESCRUB_FIELD_SAMPLE="/path/to/interlaced.mp4" scripts/test.sh --jobs 4 --filter MetalFieldTests --no-parallel
grep '^FIELDRESULT ' .build/test.log
```

Each method gets the same decoded pictures, 12 consecutive frames at each of
60, 300, 650, 910, 1200 and 1540 seconds. Order rotates every frame. One output
per input timestamp. Times include filtering and synchronous Core Image rendering
into a full-size RGBA half-float buffer. They exclude decoding, fetching neighbours,
screen presentation, preview fallback and measuring the crop. First pictures include
window setup. These timings do not measure end-to-end seek latency or CPU usage.

| Method | Sequential median, ms | p95, ms | First after jump, median ms | Combing proxy reduction | Vertical contrast retained |
|---|---:|---:|---:|---:|---:|
| Field Match | 4.36 | 6.24 | 4.48 | 96.60% | 99.97% |
| BWDIF Metal | 4.02 | 5.63 | 9.14 | 99.93% | 89.42% |
| BWDecomb Metal | 5.27 | 7.07 | 12.07 | 99.87% | 93.51% |

Each FIELDRESULT line holds method, frame number, offset, milliseconds, raw and
filtered comb counts, raw and filtered vertical contrast. Offset zero gives six
first pictures. The other 66 give steady-state times (nearest-rank p95).

On the central 960×720 crop, sample green in 8-bit sRGB at every other column.
Count pixels above or below both vertical neighbours by more than 10 levels.
On 29 pictures with more than 3000 such samples before filtering, the total fell
from 2,796,112 to 95,108, 1,931 and 3,530 respectively. On the remaining 43,
compare summed absolute vertical second differences to the original.
This includes texture, edges and noise. Smoothing can improve the comb count,
and genuine detail can look like combing. Neither measure is a perceptual score.
There is no progressive reference. The small timing difference between BWDIF and
Field Match in one run may vary with load.

## YADIF and Strict Still

A second paired test used the same 72 frames and six methods, rotating the order.
Values are from that run only. Strict Still is a test option for BWDIF and
BWDecomb. The normal player leaves it off.

| Method | Sequential median, ms | p95, ms | Remaining comb samples on 29 frames | Vertical contrast retained on 43 frames |
|---|---:|---:|---:|---:|
| Field Match | 4.08 | 4.71 | 95108 | 99.97% |
| BWDIF Metal | 3.64 | 5.77 | 1931 | 89.42% |
| BWDIF Metal Strict Still | 3.88 | 5.18 | 1931 | 89.41% |
| BWDecomb Metal | 4.84 | 5.97 | 3530 | 93.51% |
| BWDecomb Metal Strict Still | 5.15 | 6.58 | 3530 | 93.50% |
| YADIF Metal | 4.09 | 4.65 | 5947 | 110.18% |

On the 43 low-comb frames YADIF raised the count from 4695 to 9752.
High-frequency contrast can include false edges. Strict Still did not reduce
the measured count on this source. First-use compilation can be costly.
The first BWDIF Strict Still submission took 47 ms in this run.
