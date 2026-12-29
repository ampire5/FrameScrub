# Player window lifecycle and hover

Measured on an Apple M4 Max, macOS 27.2.1, with the native arm64 debug build, a visible desktop window and neutral
repository fixtures. The baseline was local HEAD 15a9a81 with the existing working copy changes. An Intel Mac was
unavailable. The CPU figures are main-thread CPU time, and RSS is the whole process high-water mark.

## Close Video and Recent

The benchmark opens ten local clips with different frame geometries, then sends the regular ⌘W menu shortcut.
It times the first displayed Home, focus acceptance and the visible Recent card receiving the last playback picture.
Three rounds in one process distinguish first construction from subsequent returns. The delay is per playback save
and is injected on the utility queue before encoding and write.

| Configuration | Home first / later, ms wall | ⌘W first / later, ms CPU | Current card first / later, ms wall | Max pending frames | Peak RSS, MiB |
|---|---:|---:|---:|---:|---:|
| Before, normal write | 184 / 54–56 | 171 / 14–15 | 250 / 56–60 | 1 | 255 |
| Before, 500 ms delay | 4,823 / 4,785–4,837 | 167 / 49–57 | 4,843 / 4,787–4,841 | 9 | 260 |
| After, normal write with startup traces | 167 / 48–54 | 153 / 34–38 | 166 / 48–54 | 0 | 271 |
| After, 500 ms delay | 237 / 51–54 | 167 / 13–14 | 1,388 / 1,474–1,553 | 2 | 266 |

The baseline main-thread profile showed `closeFile → saveThumbnail(wait:) → _dispatch_sync_f_slow` waiting on the
serial queue. After moving saving off the close path, input reaches Home before even one artificially delayed write
can finish. The benchmark checks that the card updates through the same listing, the latest save wins when reopening
the same file, and a write can finish after Home is left without delivering a picture to the hidden view.
The final visibility check measured 169 ms for the first Home and 55–58 ms for later returns with the 500 ms delay.
It verified that both of the last two distinct files retained their playback frames.

The normal baseline needed one pending frame. With slow writes, keeping two pending identities preserves the last
two different files and a single worker caps total captured frames at three. Older cards can use a saved image or
generate a fallback. Process RSS in this small-clip run did not decrease. The frame bound prevents the queue from
growing proportionally to file switches.

A separate cold profile attributed 53 of 109 sampled `closeFile` stacks to AppKit layout during `keepingFrame`
and 27 to `makeHome`. In that run the first display was 342 ms and the two later displays were 52 and 49 ms.
First construction and toolbar layout still exceed the 100 ms screen-switch target on this machine.

### First return from video to Home, November 27

On the M4 Max, the native arm64 optimized build used `-c release -Xswiftc -DDEBUG` to retain the isolated
lifecycle harness. The normal Debug executable reproduced the original first return at 195 ms wall and 170 ms
main CPU. An Intel Mac was unavailable.

Two alternating fresh-process runs per build used ten fixture copies, empty state directories, the same
executable name and startup tracing. Each run timed three real ⌘W shortcuts. Wall time ends after the window
displays Home. Main CPU includes menu handling. The construction and toolbar columns measure sections of the
synchronous Home presentation. Card time includes the asynchronous thumbnail read or write.

| First return | Home visible, ms wall | ⌘W, ms CPU | Construct Home, ms CPU | Install toolbar and restore frame, ms CPU | Current card, ms wall |
|---|---:|---:|---:|---:|---:|
| Before | 165–166 | 156–157 | 39–40 | 82–83 | 219–220 |
| Configure the destination off-window, then attach Home after frame restoration | 143–148 | 135–140 | 38–41 | 53–55 | 149–197 |

Later returns went from 53–62 ms to 47–51 ms wall and from 38–43 ms to 33–34 ms main CPU. The real browser
already held keyboard focus, the native toolbar was visible, the outer frame matched the player's frame and the
matching recent card arrived through the current listing in each run.

A second optimized executable isolated the installation order. Each row has two fresh processes using the same
binary and fixtures. The first two rows attached the newly configured browser before choosing its location.
All runs passed the Recent picture and focus checks.

| Order on first presentation | Toolbar installation and frame correction, ms CPU | Home visible, ms wall | ⌘W, ms CPU |
|---|---:|---:|---:|
| Install toolbar before choosing the destination | 81–85 | 176–187 | 160–163 |
| Choose destination before installing toolbar | 64–70 | 139–147 | 130–136 |
| Also attach browser after frame correction | 53 | 140–141 | 134–135 |

Most of the end-to-end gain came from sizing the toolbar with the correct controls for Recent. Attaching Home
after correcting the frame reduced work inside that correction. The final display then laid out the browser.
The last two rows overlap in total latency. The browser stays attached across subsequent visits.

With the same executable, the first video picture took 90–95 ms from open with the original installation order
and 90–91 ms with the final order. In those code-check-warmed processes, launch to first picture was 324–361 ms
and 357–359 ms respectively. With no video, the isolated `launch` mode measured 379–381 ms from process creation
to displayed Home before and 351–372 ms after. Home presentation itself took 132–135 ms main CPU before
and 110–114 ms after. These launch measurements use the lifecycle harness's visible window and isolated config.

After the timed rounds, the harness restores two file tabs, opens a clip from the selected folder, shows Home
over the open video, returns to it and sends ⌘W. It checks the selected tab, file, outer frame, native toolbar and
actual first responder. The same checks passed after a launch directly to Recent. A final integrated Debug run with a 500 ms
delay per thumbnail write displayed Home in 145 ms on the first return and 46–49 ms on the next two.
The visible card updated in 1.40–1.48 s, and at most two saves remained pending.

The first return still exceeds 100 ms. The final 1 ms `sample` profile still recorded 41 stacks in native
`NSToolbarView.layout` under ⌘W. Of 28 samples in `HomeView.init`, 21 went through the toolbar controller's
initializer. The pinned HomeScreenKit version constructs all toolbar items, including controls that Recent hides.
The baseline profile also recorded 28 of 144 sampled shortcut stacks unhighlighting the native menu bar.

## Cancelled opens

The benchmark holds preparation A at a gate, submits B through J, then either keeps J active or closes the window.
B through I have a 150 ms injected delay if started. The gate releases after 600 ms. Every scenario checks exactly
one completion for each request, superseded delivery for A before releasing it, and no stale open after close.

| Configuration | Peak running | Started | Cancelled metadata warmups | J | J completion from request |
|---|---:|---:|---:|---|---:|
| Before, local | 10 | 10 | 9 | Opened before A released | 36 ms |
| After, one slot, local | 1 | 2 | 0 | Opened after A released | 658 ms |
| After, two slots, local | 2 | 3 | 0 | Opened before A released | 182 ms |
| After, two slots, local window close | 2 | 2 | 0 | Superseded | 12 ms |
| After, two slots, mounted SMB | 2 | 3 | 0 | Opened before A released | 246 ms |
| After, two slots, mounted SMB window close | 2 | 2 | 0 | Superseded | 13 ms |

Two slots cost a short wait behind B in this burst and leave a route past one slow call. When both workers are stuck
in synchronous filesystem calls, the latest waiting request starts when either call returns. Cancellation cannot
interrupt a filesystem call already in progress.

## Cached hover preview

The same timeline sweep repeats after warmup, with no additional decoder calls in either measured pass. The second
pass applies both crop and pixel-aspect correction. `sample` located `DisplayGeometry.thumbnail` inside Core Image
on the main thread before the change and on the serial hover worker afterward.

| Configuration | Main callback p95, ms | Request to UI ready p95, ms | Sweep main CPU, ms |
|---|---:|---:|---:|
| Before, identity | 3.4 | 5.0 | 196 |
| Before, crop/SAR | 13.2 | 15.1 | 228 |
| After, identity | 2.5 | 9.9 | 156 |
| After, crop/SAR | 3.8 | 16.2 | 214 |

After the change the cropped provider callback schedules rendering and UI presentation runs on a later main-queue
turn. Request-to-ready includes that turn. The benchmark also changes geometry while hovering and verifies that
leaving hover invalidates a pending result.

## Run

Build a debug executable with the project's FFmpeg dependency, then run from a desktop session. Pass an existing
empty state directory and distinct fixture paths. Use three or more videos for `home`, ten for `open` or `close`,
one local video for `launch` or `info-panel`, and one GOP-25 fixture for `hover`. The `cursor` check
temporarily positions the pointer in the test window. Keep that window in front and use a local video long
enough to keep playing for the idle delay. It checks movement, a held button and release, and dismissal
of shortcut help under a stationary pointer during pause and playback. To run while another application
is in use, pass `--simulate-cursor` before `--bench-window-lifecycle`. This supplies the foreground
window, pointer position and mouse button state. Window event dispatch, hit testing and the idle timer
still use AppKit. Use the physical mode to check WindowServer integration.

```sh
FRAMESCRUB_STARTUP_TRACE=1 .build/debug/FrameScrub --bench-window-lifecycle launch "$state_dir" "$media_dir/0.mp4"
.build/debug/FrameScrub --bench-window-lifecycle info-panel "$state_dir" "$media_dir/0.mp4"
.build/debug/FrameScrub --bench-window-lifecycle cursor "$state_dir" Tests/Fixtures/h264_cfr_gop250.mp4
FRAMESCRUB_BENCH_WRITE_DELAY=0.5 .build/debug/FrameScrub --bench-window-lifecycle home "$state_dir" "$media_dir"/*.mp4
FRAMESCRUB_BENCH_OPEN_LIMIT=1 .build/debug/FrameScrub --bench-window-lifecycle open "$state_dir" "$media_dir"/*.mp4
.build/debug/FrameScrub --bench-window-lifecycle open "$state_dir" "$media_dir"/*.mp4
.build/debug/FrameScrub --bench-window-lifecycle close "$state_dir" "$media_dir"/*.mp4
FRAMESCRUB_PIPELINE_REPORT="$state_dir/hover.json" .build/debug/FrameScrub --bench-window-lifecycle hover "$state_dir" Tests/Fixtures/withaudio_gop25.mp4
```

For the optimized lifecycle executable, source `scripts/deps-env.sh` and run
`swift build -c release -Xswiftc -DDEBUG --jobs 4 --triple "$DEPS_TRIPLE" --product FrameScrub`.
Set `FRAMESCRUB_STARTUP_TRACE=1` for construction, toolbar and first-picture timing.

Use a fresh state directory for each run. To repeat on SMB, pass paths to copies of the fixtures on the mounted
volume and keep the state directory on the local disk.

## Follow-up with a local HomeScreenKit branch, November 27

An interleaved optimized arm64 run on the same M4 Max measured four fresh processes with
HomeScreenKit 0.16.2 and eight with lazy toolbar items and early outer-frame restoration.
Median first ⌘W to display fell from 149.1 to 111.9 ms (94.9–116.9 ms with the change).
One of eight final first returns passed 100 ms. Synchronous Close handler CPU fell from
140.5 to 37.5 ms and subsequent returns from 44.4 to 37.8 ms median. Focus, toolbar, window
frame, thumbnail delivery and returning to the selected folder tab passed in every process.
The new library is used through SwiftPM edit mode during development.


### First native toolbar layout and display, November 27

Apple M4 Max, macOS 27.2.1, optimized arm64 with the debug-only harness, startup tracing off.
We alternated two scenarios, each in 20 fresh processes with a new state directory. Every process
sent the Close menu key equivalent, yielded to the main run loop, called `window.displayIfNeeded()`,
and checked browser focus, the complete native toolbar order, and the unchanged outer frame.
The immediate scenario pressed Close as soon as the first decoded picture reached the video view.
The ordinary scenario opened ten local MP4s before the first Close.

| First ⌘W to Home | Processes | Median, ms | p95, ms | Maximum, ms | Within 100 ms |
|---|---:|---:|---:|---:|---:|
| Previous implementation, ten files | 8 | 111.9 | 116.9 | 116.9 | 1/8 |
| First frame of first file | 20 | 86.1 | 92.1 | 92.4 | 20/20 |
| Ten files | 20 | 61.3 | 66.3 | 68.3 | 20/20 |

A sample attributed cold work to AppKit's toolbar layout and item sizing. Tracing an entire toolbar
attached at once to an unordered window showed a 40.4 ms layout. The final implementation obtains
the browser, split view and tab strip while file preparation is in flight, with no listing or thumbnail
subscription. It attaches a row of system placeholders to an unordered window and adds native controls
from the search end first. Construction and layout run on separate main-loop turns. An early Close
consumes the partial toolbar, completes its order and displays the target window before queued data updates.

Synchronous Close-handler CPU medians were 64.7 and 42.0 ms for the one- and ten-file scenarios. Subsequent
returns took 39.6 and 40.6 ms median. Delivery of the updated thumbnail is asynchronous (125.4 and 113.2 ms
median from Close). With a separate 500 ms write-delay run, the first Home displayed in 66.4 ms and the latest
thumbnail arrived at 1440.8 ms. Folder selection, tab restoration, reopening video and keyboard focus passed.
The measurements cover this M4 Max. A physical Intel Mac has yet to run this series.

A separate first-video check timestamped the first actual Metal drawable presentation. In eight alternating
fresh-process pairs, opening the first file to presentation took 126.1 ms median (112.8–142.6 ms) with Home
preparation disabled, and about 149.7 ms (134.3–166.3 ms) with it enabled. Thus some of the saving on the
first Close is paid during the first file open. The baseline switch applies only in this diagnostic mode.

```sh
FrameScrub --bench-window-lifecycle picture "$state_dir" "$media_dir/0.mp4"
FRAMESCRUB_BENCH_BASELINE_PICTURE=1 FrameScrub --bench-window-lifecycle picture "$other_state_dir" "$media_dir/0.mp4"
```

To enforce the first-return threshold, use a fresh state directory for each invocation:

```sh
FRAMESCRUB_BENCH_HOME_LIMIT_MS=100 FrameScrub --bench-window-lifecycle home "$state_dir" "$media_dir"/*.mp4
FRAMESCRUB_BENCH_IMMEDIATE_HOME=1 FRAMESCRUB_BENCH_HOME_LIMIT_MS=100 FrameScrub --bench-window-lifecycle home "$other_state_dir" "$media_dir"/*.mp4
```
