# Playback patches on FFmpeg Edge

2026-12-28, M4 Max, 14 physical CPU cores, macOS, arm64. Both static builds
use d65878e7c9fa and dav1d 1.6.0. The baseline includes BWDIF and BWDecomb.
The candidate adds [eight playback changes and YADIF](../../third_party/ffmpeg/README.md).
See the [separate Metal comparison](metal-deinterlacing.md) for picture quality.

## Method

A native harness linked separately against each build alternated order in four
rounds. Each round used one warm-up and four measured repetitions per build.
The tables show medians of 16 runs. Files were local and warm unless specified.
Open includes avformat_open_input and avformat_find_stream_info. Bytes are
AVIOContext.bytes_read at that point. These measurements bypass the application's
shared read cache, UI and hardware video decode. The two demuxer options are
enabled on video workers only. The initial metadata reader still sees attachments.

| Input | Open before → after, ms | Bytes read before → after | 15 seeks before → after, ms |
|---|---:|---:|---:|
| Fragmented MP4, 96 video GOPs | 1.269 → 0.701 | 3,247,752 → 180,224 | 0.163 → 0.461 |
| MKV with a 16 MiB attachment | 3.385 → 0.706 | 17,176,703 → 65,536 | 0.360 → 0.320 |
| MPEG-TS with DSM-CC entry | 1.096 → 0.921 | 850,096 → 381,072 | 2.522 → 2.444 |
| MPEG-TS with DTS labelled MPEG-1 | 1.009 → 1.556 | 413,840 → 512,144 | 5.172 → 4.119 |
| MPEG-TS with MP2 | 0.792 → 0.944 | 381,072 → 381,072 | 2.378 → 2.459 |
| MPEG-TS with TrueHD | 3.812 → 3.977 | 446,608 → 446,608 | 4.325 → 4.305 |
| AV1 MKV | 0.089 → 0.093 | 65,536 → 65,536 | 0.648 → 0.650 |

Seek targets visit fractions ((7 × i) mod 15) / 15 of the duration, i from 0
through 14. Each seek reads up to five video packets. Sparse indexing defers
work into seeks. The extra DTS probe corrected MP3 to DTS and returned 75
video packets instead of 74. Small differences on warm files may be noise.

The separate 4K HEVC 10-bit network sample was a regular MP4 with one mdat
followed by moov. Eight opens per build in ABBA order during other builds
gave 9.58 → 10.96 ms, with a wide spread. Both read 3,996,139 bytes and the
first five packet checksums matched. No demonstrated speedup on this file.

## Correctness

- The fMP4 sample remuxed 24 repetitions of the short H.264/AAC GOP-25 MKV
  fixture with empty_moov and frag_keyframe. Variants used separate_moof,
  dash, default_base_moof, omit_tfhd_offset, skip_trailer, delay_moov,
  negative_cts_offsets and global_sidx with default_base_moof. Without the last
  combination the local fixture generator wrote invalid offsets. Verify all
  samples by decoding before comparing. All nine valid layouts matched the
  baseline duration, video packet checksums and timestamps over the seek series.
  An initial delay_moov result truncated 96.643 s to 1.16 s. The port now uses
  full indexing for edit lists. To exercise the actual worker with custom AVIO,
  set FRAMESCRUB_FRAGMENT_SAMPLES to colon-separated absolute file paths and run
  `scripts/test.sh --filter StreamProbeTests`.
- The TS tests used a PMT with a DSM-CC type 0x0b entry without PES traffic
  and a separate DTS sample with the audio stream type changed to 0x03.
- For TrueHD at 48 kHz, start the parser at each of the 15 access units between
  two major syncs. Before the change the first surviving unit was 40–600 samples
  early. All 15 timestamps matched the expected next sync after the change.
- An AV1 header check accepted a shown key and a hidden key that refreshes all
  eight slots, and rejected partial refresh. The regular AV1 MKV seek series
  matched. A complete delayed random-access encode was unavailable.

## VC-1 software decode

[FFmpeg FATE streams](https://fate-suite.ffmpeg.org/vc1/), four requested threads,
one active before, four after. Timed packet reads, software decode and drain after
probing, excluding the pixel checksum pass. Both VC-1 patches are active together.

| Stream | Frames | Before, ms | After, ms | Speedup |
|---|---:|---:|---:|---:|
| SA10143 | 30 | 29.54 | 13.73 | 2.15× |
| SA20021 | 60 | 31.58 | 27.41 | 1.15× |
| ilaced_twomv | 13 | 83.06 | 28.81 | 2.88× |

All decoded YUV plane checksums matched. Automatic software VC-1 and WMV3
decoders use at most four threads each, limited to a third of physical cores
with a minimum of one. Explicit worker thread limits remain in force.
Intel libraries were cross-built and checked under Rosetta on two fMP4 layouts
and SA10143. No performance claims for physical Intel Macs.
