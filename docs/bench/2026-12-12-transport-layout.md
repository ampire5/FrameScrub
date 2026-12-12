# Playback controls with side panels

The December 12 review asked whether the proportional transport layout was reachable in a real window. The
player uses the space uncovered by slots for its seek bar. Pinned slots raised the measured minimum enough
to preserve the full controls. With one or two overlay slots, AppKit allowed a smaller uncovered area and the
transport narrowed its primary buttons from 28 to 25 pt. Each case kept the 28 pt button height.

## Real player window

The benchmark ran on a MacBook Pro with M4 Max and macOS 27.2.1 using a Debug build. The inputs were local
14-second 768 × 432 H.264 grids at 24 fps with light and dark backgrounds. Each run opened a regular paused
player with a playlist and a neutral local page as the side panels. Requested content widths were 640, 900,
1280, and a 1 pt resize request to find the minimum AppKit returned. The height request stayed at 440 pt.
The benchmark used both ordinary viewing and stereo VR180 and checked the pointer targets after opening a
slot as well as after each resize. Without side panels the content width stopped at 512 pt. The minimum
with panels varied with the slot mode and is specific to this setup.

| Panels | Minimum content width with one | Minimum content width with two | Primary targets before | Primary targets after |
| --- | ---: | ---: | ---: | ---: |
| 240 pt pinned | 752 pt | 992 pt | 28 × 28 pt | 28 × 28 pt |
| 400 pt pinned | 912 pt | 1312 pt | 28 × 28 pt | 28 × 28 pt |
| 240 pt overlays | 552 pt | 792 pt | 25 × 28 pt at minimum | 28 × 28 pt |
| 400 pt overlays | 712 pt | 1112 pt | 25 × 28 pt at minimum | 28 × 28 pt |
| 400 pt pinned plus overlay | 912 pt after pinning | 1234 pt | 28 × 28 pt | 28 × 28 pt |

Two 400 pt overlays reached the same narrow transport at requests of 640 and 900 pt because AppKit
returned an 1112 pt window. At the overlay minimum, the 280 pt seek bar allowed 256 pt for the transport.
The layout now uses a 126 pt capsule in that space with four 28 × 28 pt targets. The full row retains its
original button frames when it fits. The filmstrip and its mode selector keep their separate positions.

The benchmark probes the center and eight points near the edge of each visible button through the content
view, dispatches Tab and Shift-Tab through AppKit, and checks the accessibility hierarchy. It compares
focus before and after a button moves to More. It moves the pointer from the film to the playback controls
and checks that the preview opens clear of the transport, then closes while the film stays visible. Captures
on the light and dark clips showed the time readout and mode selector clear of the controls.

The final 240 pt overlay run passed without failures. With one or two panels in either viewing mode,
the native menu changed playback speed to 1.5× and back to 1× and switched the session to a 360° VR
projection before restoring its original mode. The test inspected Mute, Volume, and Full Screen in the menu.
VoiceOver speech and the performance budget on Intel hardware were outside this run.

## Resize CPU time

`CLOCK_THREAD_CPUTIME_ID` covers the resize and synchronous layout on the main thread. The measurements
group the first visit to each width across all panel counts and viewing modes, followed by two return
rounds with an extra wide reset between rounds. Pointer and screenshot steps run outside the timed interval.

| Panels and media | First before, median / max | First after, median / max | Return before, median / max | Return after, median / max |
| --- | ---: | ---: | ---: | ---: |
| 240 pt overlays, light | 2.85 / 4.65 ms | 2.92 / 4.13 ms | 2.25 / 4.75 ms | 2.07 / 3.47 ms |
| 400 pt overlays, dark | 2.87 / 4.13 ms | 2.72 / 3.85 ms | 2.39 / 4.94 ms | 1.75 / 3.21 ms |
| 400 pt pinned plus overlay, dark | 2.90 / 7.39 ms | 3.00 / 7.43 ms | 1.98 / 3.77 ms | 1.90 / 3.74 ms |

## Reproduce

Generate a neutral clip with FFmpeg and run the benchmark in a logged-in macOS desktop session. Use an
isolated test app bundle for the benchmark so local app settings cannot affect the measurements.

```sh
ffmpeg -v error -f lavfi -i 'color=c=white:size=768x432:rate=24:duration=14' \
  -vf 'drawgrid=w=96:h=54:t=2:c=gray' -c:v libx264 -threads 2 -pix_fmt yuv420p -g 24 light.mp4
FrameScrub --bench-transport-layout --fixture "$PWD/light.mp4" --slot-width 240 --overlays
```

Replace `white` with `0x141820` for the dark clip and use `--slot-width 400`. Omit `--overlays` to check
pinned slots or pass `--mixed` to pin the left slot and overlay the right one. Use `--shots DIRECTORY` to capture
the wide controls and the two-panel cases.
