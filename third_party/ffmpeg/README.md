# FFmpeg playback and Metal filters

[FFmpegBuild patches](https://github.com/superuser404notfound/FFmpegBuild/tree/9fe552bc4a18cd340652495f32963c0d66bb5385/patches)
by superuser404notfound, revision 9fe552bc4a18cd340652495f32963c0d66bb5385.
The filter sources retain their notices. See [LGPL 2.1](COPYING.LGPLv2.1).

On 2026-12-28 FrameScrub combined the following changes in order and rebased the
AArch64 Makefile hunks onto FFmpeg d65878e7c9faa64797dcbed7d0a9ba478ac559fe.

1. bwdif-videotoolbox
2. bwdif-videotoolbox-speed
3. bwdif-videotoolbox-luma-pairs
4. bwdif-videotoolbox-both-fields
5. bwdecomb-videotoolbox
6. bwdif-videotoolbox-strict-still
7. bwdif-videotoolbox-strict-still-two-pass

The build applies every .patch in this directory to the pinned FFmpeg tree before configure.
When updating the pin, build both architectures and run MetalFieldTests on a Metal-capable Mac.

## Playback changes on the same Edge revision

`playback.patch` combines the following changes from the same FFmpegBuild snapshot.

- mov-lazy-frag-index, adapted to Edge's moof loading, per-track index_base,
  sample cursors and multi-stream seeks. Skip sparse indexing when any track has
  an edit list. The timeline rebuild in Edge requires all samples in that case.
- matroska-skip-attachments, using the demuxer's existing AVClass.
- av1-delayed-rap, preserving discardable flags in Matroska. Edge already links av1.o.
- mlp-parser-resync-timestamps.
- vc1-frame-threads, adapted around the newer frame-start checks.
- vc1-loop-filter-no-branches.
- mpegts-section-streams.
- patch_ffmpeg_mpegts_mpeg1_probe from build.sh.

`yadif-metal.patch` comes from yadif-videotoolbox-one-submission.
The build enables this filter in addition to the two above. See
[playback benchmarks](../../docs/bench/ffmpeg-playback.md).
