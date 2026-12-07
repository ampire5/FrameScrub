# VR projection on a retained frame

Apple M4 Max, macOS 27.2.1 (26B131), native arm64 Swift release optimization,
November 29, 2026. The benchmark renders a single retained NV12 picture through
the shared Core Image projector. Rotating the left eye of a side-by-side 180°
source took 1.38 ms at p95 from submission through GPU completion with a 4K
input and 4.18 ms with an 8K input. An Intel Mac was unavailable.

## Render times

Each cell gives the median and p95 in milliseconds for 120 warm renders into a
1920 × 1080 half-float destination. The flat control scales the packed source to
the destination. Rotation changes yaw and pitch with a fixed 60° vertical field
of view. The toggle alternates flat and rotated frames.

| Input | Operation | Submission thread CPU | GPU | Submission through completion |
|---|---|---:|---:|---:|
| 3840 × 2160 | Flat | 0.045 / 0.078 | 0.116 / 0.612 | 0.387 / 1.221 |
| 3840 × 2160 | Rotate | 0.171 / 0.246 | 0.144 / 0.182 | 0.936 / 1.382 |
| 3840 × 2160 | Toggle | 0.134 / 0.207 | 0.124 / 0.148 | 0.654 / 0.771 |
| 7680 × 4320 | Flat | 0.184 / 0.242 | 0.521 / 0.536 | 2.106 / 2.513 |
| 7680 × 4320 | Rotate | 0.324 / 0.623 | 0.554 / 0.772 | 3.241 / 4.180 |
| 7680 × 4320 | Toggle | 0.318 / 0.720 | 0.544 / 0.714 | 2.678 / 3.319 |

The process peaked at 73.1 MiB RSS and 434.1 MiB memory footprint across all six
runs, from macOS `/usr/bin/time -l`.

## Competing projections

Two additional utility workers started alongside rotation. Each projected the
same source 132 times, one to 320 × 180 preview size and one to 3840 × 2160
export size. Each used its own Core Image context, Metal queue and output
texture and waited for one command buffer to finish before submitting another.
The rows measure foreground rotation. The three loops ran freely after their
start signal, so a faster loop could finish before a slower one.

| Input | Submission thread CPU | GPU | Submission through completion |
|---|---:|---:|---:|
| 3840 × 2160 | 0.180 / 0.236 | 0.271 / 0.842 | 1.529 / 2.187 |
| 7680 × 4320 | 0.470 / 1.105 | 1.245 / 2.477 | 7.485 / 12.808 |

This process peaked at 77.6 MiB RSS and 694.3 MiB memory footprint. The
8K p95 with competing work consumed about 77% of a 60 Hz frame interval
before accounting for decode, UI or presentation.

## Reproduction

1. On a Metal-visible Mac, use `swiftc -O` and the core VR model, renderer and
   shader sources. Allocate one IOSurface-backed, Metal-compatible
   `kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange` buffer at each listed source
   size. Fill luma row `y` with `40 + y % 128` and fill chroma with 128. Wrap
   it once in `CIImage(cvPixelBuffer:)`.
2. Use `CIContext(mtlDevice:options:)` with `.cacheIntermediates: false`.
   Create a reusable `.rgba16Float` destination texture. For each picture,
   create one command buffer and a `CIRenderDestination` using that buffer and
   texture. Set the destination color space to extended linear sRGB.
3. Run the 4K flat, rotate and toggle passes in order, then repeat for 8K.
   For each pass iterate `i` from −12 through 119. Discard negative indices as
   warmup. For a projected draw use yaw `i % 120 - 60` and pitch `i % 20 - 10`
   in degrees. Call `VRProjectionRenderer.project(_:view:size:)` on the retained
   input. For flat draws use a scale transform. In the toggle pass use flat for
   even indices.
4. Start the thread CPU and wall clocks immediately before obtaining each command
   buffer. Encode with `context.startTask(toRender:to:)`, commit, and stop the
   CPU clock using `clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)`. Stop the wall
   clock (`CFAbsoluteTimeGetCurrent`) after `waitUntilCompleted()`. Take GPU
   time from `gpuEndTime - gpuStartTime`. Sort each set of 120 samples and take
   zero-based elements 60 and 114. Use an autorelease pool for each draw.
5. For the competing run, repeat the rotation pass with the two worker sizes
   above. Set each worker's yaw to `i % 60` over indices 0 through 131.
   Capture peak process memory across both resolutions with `/usr/bin/time -l`.

All timed draws reuse one source surface at their input resolution. The
measurement covers warm GPU projection and encoding on the submitting thread.

## Lanczos reduction for screen playback

The Metal projection test renders fine diagonal stripes from a 2048 × 1024
panorama into 193 × 109 pixels. The central region's RMS deviation from
midgray measured 0.336 with direct projection. Projecting with twice the
sampling resolution and reducing with Lanczos brings it below 0.15.

The same M4 Max ran separate direct and Lanczos passes using the retained
side-by-side NV12 sources, rotating after 12 warm-up frames. Each pass timed
120 GPU completions. This measures projection and reduction without decoding
or presentation. Field of view was 60° for the 1024 × 440 and 1920 × 1080
viewports, and 100° for 2560 × 1440.

| Source | Viewport | Lanczos input | Direct wall p50 / p95 (ms) | Lanczos wall p50 / p95 (ms) |
|---|---|---|---:|---:|
| 3840 × 2160 | 1024 × 440 | 2048 × 880 | 1.09 / 1.20 | 1.45 / 1.84 |
| 7680 × 4320 | 1024 × 440 | 2048 × 880 | 3.21 / 3.60 | 3.73 / 4.04 |
| 7680 × 4320 | 1920 × 1080 | 3229 × 1816 | 3.18 / 3.47 | 5.16 / 5.64 |
| 3840 × 2160 | 2560 × 1440 | 3044 × 1712 | 0.95 / 0.99 | 3.40 / 3.64 |
| 7680 × 4320 | 2560 × 1440 | 3840 × 2160 | 3.31 / 3.47 | 6.12 / 6.94 |

At the UHD intermediate limit, submission CPU time reached 0.77 ms at p95.
The complete run peaked at 73.5 MiB RSS and 637.3 MiB memory footprint. This
supports limiting the extra work to twice each viewport dimension and one UHD
frame's area. The 4K input at 1920 × 1080 and 60° did not enter the reduction
path. No Intel measurement was available.

## Foreground admission with competing projections

The review follow-up ran the same Metal shader offscreen on the M4 Max and
macOS 27.2.1, compiled with native arm64 `swiftc -O`. It paced the foreground
rotation at 60 Hz and left each background consumer running for the full pass.
The foreground and two utility consumers used separate queues, contexts and
destinations at 1920 × 1080, 320 × 180 and 3840 × 2160. Each consumer held at
most one command buffer open. Each foreground pass warmed 12 draws and timed
120 draws. The gated passes applied `VRExportForeground.waitForTurn` before
each new export-size draw, bracketed foreground work through Metal completion,
and left the preview-size consumer independent.

| Input | Utility work | Foreground CPU p50 / p95 (ms) | Foreground GPU p50 / p95 (ms) | Foreground wall p50 / p95 (ms) | Utility draws preview / export |
|---|---|---:|---:|---:|---:|
| 4K | None | 0.428 / 0.523 | 0.352 / 0.354 | 1.676 / 1.793 | 0 / 0 |
| 4K | Preview | 0.355 / 0.457 | 0.533 / 0.598 | 1.582 / 2.282 | 1,910 / 0 |
| 4K | Export | 0.360 / 0.458 | 0.590 / 2.545 | 1.776 / 3.602 | 0 / 1,268 |
| 4K | Both | 0.418 / 0.545 | 0.420 / 1.242 | 1.881 / 2.885 | 1,478 / 1,229 |
| 4K | Gated export | 0.365 / 0.447 | 0.772 / 2.708 | 1.813 / 3.959 | 0 / 1,192 |
| 4K | Preview and gated export | 0.392 / 0.498 | 0.350 / 0.904 | 1.784 / 2.408 | 1,518 / 1,183 |
| 8K | None | 1.075 / 1.534 | 1.520 / 2.819 | 5.050 / 15.956 | 0 / 0 |
| 8K | Preview | 1.061 / 1.605 | 1.273 / 2.490 | 6.031 / 10.391 | 289 / 0 |
| 8K | Export | 1.001 / 1.242 | 1.546 / 4.059 | 5.173 / 8.752 | 0 / 378 |
| 8K | Both | 1.089 / 1.534 | 1.407 / 2.852 | 7.162 / 10.104 | 272 / 242 |
| 8K | Gated export | 1.053 / 1.252 | 1.323 / 2.526 | 4.938 / 7.627 | 0 / 353 |
| 8K | Preview and gated export | 1.077 / 1.443 | 1.121 / 3.491 | 6.550 / 10.059 | 322 / 238 |

The repeat measured these foreground wall times in milliseconds.

| Utility work | 4K p50 / p95 | 8K p50 / p95 |
|---|---:|---:|
| None | 1.721 / 2.352 | 4.009 / 4.340 |
| Preview | 1.736 / 2.711 | 4.921 / 8.334 |
| Export | 1.847 / 2.634 | 5.382 / 10.531 |
| Both | 1.837 / 3.472 | 7.881 / 11.976 |
| Gated export | 1.507 / 2.346 | 5.307 / 8.165 |
| Preview and gated export | 2.014 / 2.970 | 7.260 / 12.958 |

Peak memory across the two runs was 78.5 MiB RSS and 663.1 MiB footprint.
At 8K the gate reduced the export-only p95 in both runs. With both consumers,
the 8K median fell each time and p95 varied. The gate lets submitted work
complete and controls the next submission. The timed projection loops reuse
the decoded input. Decode, file encoding and presentation are measured separately.

## FrameScrub window

The debug standalone player ran on the same M4 Max with a 60 Hz display and a
1024 × 440 backing-pixel viewport. The fixture set used neutral H.264 color
and direction patterns. The 4K source was a 3840 × 2160, 30 fps `testsrc2`
clip with 180° side-by-side spherical metadata. The 768 × 384, 24 fps mesh
fixture had a 17 × 17 camera mesh and timed yaw samples. The remote run served
the mesh fixture from a loopback HTTP server with byte-range support.

| Source | First view ready | Drag main-thread CPU p50 / p95 | Drag to presentation p50 / p95 |
|---|---:|---:|---:|
| 4K equirectangular MP4 | 495.1 ms | 0.124 / 0.216 ms | 49.29 / 54.39 ms |
| Google VR180 mesh MP4 | 260.0 ms | 0.100 / 0.185 ms | 53.55 / 67.47 ms |
| Google VR180 mesh over HTTP | 181.9 ms | 0.102 / 0.197 ms | 49.13 / 54.13 ms |

Each run performed 30 primary-button drags using AppKit events. The CPU clock
covered mouse-down, drag and mouse-up. Wall time ended when the main thread
observed the drawable's presentation callback, with a 5 ms observation interval.
The first-view figure includes opening, exact indexing and initial presentation.
Mesh runs also waited for a presented camera-motion pose. The 4K run advanced
60 frame positions in 2.018 s. No decoded delivery was superseded before drawing.

All drags retained the same decoded pixel buffer. A frame step kept the view,
Play woke the paused display link, and Pause parked it again. Each source restored
its view on reopen. The 4K run also checked fullscreen and matched the capture
size against the viewport's backing pixels.

The separate cut check opened a 4K VR fragment, switched to an ordinary file,
and returned to a later span of the first source. The original viewing direction
and field of view were restored. The check exercised player state and decoding
without timing drawable presentation. It used 181.9 MiB maximum RSS and 276.7 MiB
peak memory footprint under `/usr/bin/time -l`.

Run `.build/out/Products/Debug/FrameScrub --bench-timeline --bench-vr-playback
--fixture PATH` on an awake display after building the app. Add `--fullscreen`
for the window transition, `--camera-motion` for a tagged Google VR180 clip,
or `--playback-sample` to observe 60 frame positions during normal playback.
Use `--cut-fixture FLAT_PATH` to run the separate cut check with a tagged VR
fixture and an ordinary video, each at least 2.5 seconds long.

### Format and transport controls

On the same M4 Max, `--check-vr-controls --expect-vr-projection equirectangular180`
(or `equirectangular360`) checked files with explicit filename markers alone and
files with contradictory filename markers and spherical metadata. Each decoded
and selected the expected format. Synthetic AppKit events checked Option-drag,
Level Horizon, the switch to 2D and the return to Auto. The transport's real menu
factory and update took 0.754–0.801 ms of main-thread CPU on the first call and
0.324–0.479 ms on four returns per file. The display was locked. This mode
exercises the menu and input path without measuring drawable presentation.

### Real 8K source

Apple M4 Max, macOS 27.2.1. A mounted 7680 × 3840, 60 fps, approximately
100 Mb/s HEVC file used V1 side-by-side metadata with 180° horizontal coverage.
The AppKit controls run activated Auto, switched projection and eyes, and checked
reset and vertical shift. The following two debug window runs used a 1024 × 440
backing-pixel viewport after the display was unlocked.

| Run | Ready including exact index (ms) | Drag CPU p50 / p95 (ms) | Drag to presentation p50 / p95 (ms) | Time for 60 advancing positions | Superseded deliveries | Peak footprint |
|---|---:|---:|---:|---:|---:|---:|
| 1 | 749.9 | 0.059 / 0.076 | 48.55 / 54.28 | 1.070 s | 0 | 1.44 GiB |
| 2 | 750.7 | 0.059 / 0.078 | 49.14 / 53.79 | 1.063 s | 0 | 1.42 GiB |

A retained decoded frame from the same source was passed directly in memory
to the offscreen renderer. In 120 warm frames with a 60° vertical field of
view, Lanczos projection wall p95 was 3.61 ms at 1024 × 440 and 4.85 ms at
1920 × 1080. Sweeping vertical framing as well as yaw and pitch gave 3.73 ms
and 4.82 ms. Separate VideoToolbox-only runs from the start of the file decoded
480 frames in 8.12–8.82 s.

The installed release build repeated the test at 6144 × 3172 backing pixels.
It became ready in 638.5 ms, advanced 60 frame positions in 1.079 s and
superseded two delivered pictures before drawing. Drag CPU p50 / p95 was
0.070 / 0.097 ms and drag-to-presentation was 68.02 / 87.08 ms. The window
measurements cover startup and short playback bursts. Sustained playback and
Intel remain unmeasured.

### Viewer height

On the same M4 Max, a later run compared centered and raised viewpoints using a
synthetic 7680 × 3840 NV12 picture. The Metal panorama path rendered at
2715 × 1527, then reduced to 1920 × 1080 with Lanczos. In two sets of 120 warm
frames per height, wall p95 was 4.85–5.09 ms at 0% and 4.95–5.05 ms at +25%.
This measures projection and scaling with a retained picture. The legacy
Core Image kernel also rendered both heights in an explicit fallback run.

The native controls check exercised the height drag, both default shortcuts
and the height-only reset on VR180, VR360 and mesh fixtures. Building the
transport menu took 0.759–0.799 ms of main-thread CPU on the first call and
0.368–0.438 ms on returns. The check used the real AppKit window and menu.

The ground-plane revision repeated the 1920 × 1080 check on the same synthetic
8K picture. In two sets of 120 warm frames per height, wall p95 was 4.56–4.60 ms
at 0% and 4.40–4.55 ms at −50%. The explicit Core Image fallback run completed
at both heights. The VR180, VR360 and mesh checks passed the same native input
and menu actions. A synthetic ground-and-sky regression verified that lowering
the viewer changes the ground sampling while the horizon and sky stay fixed.

### Presentation and captures after review

The original debug binary reproduced both eight-second timeouts with the Mac
locked. An independent AppKit control window reported occlusion mask 8192
while Quartz reported an awake display and a locked console. AppKit's visible
flag is 2, which was absent. The video render path stops before obtaining a
drawable in this state. Mesh detection starts after the ordinary fallback draw
is submitted, so this also accounted for the mesh run reporting VR inactive.
Both original runs completed after unlocking the console.

On the same M4 Max and 60 Hz display, the arm64 debug builds measured the
following results at 1024 × 440 backing pixels. The updated runs enabled the
bounded `FRAMESCRUB_TRACE_VR_PRESENTATION=1` trace.

| Source and build | First view ready | Drag CPU p50 / p95 | Drag to presentation p50 / p95 |
| --- | ---: | ---: | ---: |
| 4K before | 178.6 ms | 0.145 / 0.254 ms | 49.78 / 70.39 ms |
| 4K after | 169.1 ms | 0.102 / 0.131 ms | 50.59 / 69.69 ms |
| Mesh before | 197.1 ms | 0.080 / 0.229 ms | 48.77 / 54.50 ms |
| Mesh after | 188.2 ms | 0.052 / 0.144 ms | 48.58 / 55.05 ms |

The 4K run advanced 60 frame positions in 2.017 s with zero decoded deliveries
superseded before drawing. Updated peak RSS and memory footprint were
207.9 / 308.8 MiB for 4K and 165.8 / 462.3 MiB for mesh. The trace showed
visible display ticks, drawable acquisition, Core Image encoding, Metal status
`completed` and positive presentation timestamps. The 4K path projected its
first frame. The mesh path submitted an ordinary fallback, then projected
the mesh and presented its refined pose.

On the 4K fixture, `--check-vr-presentation-recovery --fullscreen` dropped the
first projection and the first draw after a paused view change. GPU work
completed and the drawable callback reported `presentedTime = 0` for both.
The pending view presented on retry. Ordering the window out and back in
redrew the same retained picture, and the display link parked again. Two
Smart Zoom gestures toggled field of view while retaining direction and the
right eye, and the Command-0 binding restored the forward view. Fullscreen
entry and exit preserved the view.

On `camera-mesh.mp4`, `--camera-motion --check-vr-capture` held back frame 9
while frame 8 was on screen, then captured both after their respective
presentations. The Save filenames matched the times for PTS 4096 and 4608. Save and Copy PNGs
matched direct renders with the confirmed view and respective nonzero camera
quaternions. The bench changed viewpoint after invoking each command.
The cut check using `sphere180-4k.mp4` and `packed-4k.mp4` confirmed real
drawable presentation after VR → ordinary → VR and a rapid second switch
back to the first source. Physical Intel and a hardware trackpad gesture
were unavailable. The zoom check invoked the AppKit gesture handler.

### Concurrent playback, preview and file export in the player window

The Debug player opened the 4K, 30 fps fixture in a fresh process for each row on the same M4 Max.
During playback it alternated the viewing direction 24 times by 16° peak to peak. Each rotation waited
for its matching drawable before submitting the next. Time includes the benchmark's 5 ms observation
interval. The preview runs kept a sampled hover picture active. Export used the player's real A–B
queue and wrote 90 PNGs at 3840 pixels wide to a temporary directory. Both export runs had work in
flight at the start of every rotation. The export rate includes the remaining files written after pause.

| Concurrent work | Look to presentation p50 / p95 | Completed hover updates | Missing frame numbers between presentations | Export rate | Peak RSS / footprint (MiB) |
| --- | ---: | ---: | ---: | ---: | ---: |
| Foreground only | 50.29 / 69.26 ms | 0 | 0 | — | 181.2 / 279.8 |
| Hover | 49.02 / 54.28 ms | 24 | 0 | — | 182.4 / 437.6 |
| PNG export | 48.80 / 53.89 ms | 0 | 0 | 9.8 fps | 483.7 / 645.5 |
| Hover and PNG export | 48.54 / 54.29 ms | 24 | 0 | 9.9 fps | 486.9 / 801.4 |

Each row observed 35–37 source-frame advances over 1.18–1.27 seconds. No delivered frame was
superseded before drawing. These short runs include display scheduling variability. The two PNG
runs took 9.18 s and 9.05 s in total. Use the window benchmark command above with the 4K fixture
and `--vr-competition foreground`, `preview`, `export` or `both`.

### CAMM range reads

The arm64 Debug parser benchmark on the same M4 Max used the real `ReadCache` with a zero-byte cache
budget and an instrumented file-backed `ByteSource`. Each read counted as one
range request, with no injected network delay. The synthetic media had 192
variable-size CAMM packets, four per chunk, an 8 KiB gap before the sample-size
table and a 96 KiB payload gap between packets 95 and 96. Both probe timestamps
interpolated adjacent packets. The sparse case read the distant neighbor
separately and interpolated a different angle across the chunk boundary.

| Offsets | Request | Before reads | Before bytes | After reads | After bytes |
| --- | --- | ---: | ---: | ---: | ---: |
| stco | Contiguous window | 65 | 160,992 | 3 | 720 |
| co64 | Contiguous window | 65 | 160,992 | 3 | 756 |
| stco | Sparse chunk boundary | 66 | 151,400 | 4 | 344 |
| co64 | Sparse chunk boundary | 66 | 151,400 | 4 | 380 |

For the 80-packet mixed track, the initial metadata probe changed from 23
reads and 57,936 bytes to 13 reads and 29,906 bytes. The new probe recognized an
angle-axis sample after the opening sensor packets. The ready-only filmstrip
regression uses a cached decoded picture and a cold CAMM window. A normal
request resolves its motion and delivers the projected thumbnail. A second
ready-only request with warm motion and a fresh image cache renders the
thumbnail without additional reads.

An isolated Debug playback-session check drove the same source against its
motion worker. Four distant queries evicted the paused frame's motion window.
The session retained the nonzero pose through drag and resize. Turning
stabilization off removed the pose, and a subsequent same-timestamp request
recovered it after one injected I/O error. The earlier parser treated that
error as a cached miss and returned no pose on the next request. A gated load
released after a source change left the new source's snapshot untouched.
