# FrameScrub architecture

Current code map; `Package.swift` defines target dependencies. Update this file when subsystem ownership,
concurrency, persistence or integration changes. Historical specs/plans are rationale, not the current contract.

## Targets

| Target | Owns | Entry points |
|---|---|---|
| FrameScrub | App lifecycle, player window, browser/playlist/plugin integration and display views | `Sources/FrameScrub/AppDelegate.swift`, `Sources/FrameScrub/PlayerWindowController.swift` |
| FrameScrubCore | Playback state machine, decoding, indexing, caches, audio, export and persisted facts | `Sources/FrameScrubCore/PlayerCore.swift` |
| FrameScrubPlaybackProvider | Optional sandboxed ExtensionKit scene, audio clock, transport and picture surface | `Sources/FrameScrubPlaybackProvider/PlaybackExtension.swift` |
| FrameScrubSettings | SettingsKit store, bindings and pages | `Sources/FrameScrubSettings/SettingsPanel.swift` |
| FrameScrubBench | Real-window settings, slots and playlist benchmarks | `Sources/FrameScrubBench/main.swift` |
| CFFmpeg / CSQLite / ObjCCatch / CNV12Bitpack | Native library interfaces, Objective-C exception boundary and lossless NV12 block packing | `Sources/CFFmpeg`, `Sources/CSQLite`, `Sources/ObjCCatch`, `Sources/CNV12Bitpack` |

Core is not synonymous with pure data: it includes FFmpeg/media I/O, concurrency and some platform integrations.
The executable supplies UI and connects commands/delegate callbacks to the core.

## Ownership and flows

- Local control clients send semantic commands or read a snapshot through the login-session control surface port. Snapshot capability `positionEvents=1` advertises the Darwin notification `local.framescrub.controlSurface.position.v1`. Player frame and state delegates signal changes of the displayed position. Notifications are coalescible invalidations without a payload. Subscribers read the current snapshot through the same port. Ready snapshots for ordinary media advertise `frameSteps=1`. A `frameSteps:` request applies its `+` and `-` detents in order and returns one snapshot. The core requests one picture at the final destination. Virtual cuts keep the existing frame commands that can cross source boundaries asynchronously.

- Control surface requests `audioTrack` and `subtitleTrack` cycle embedded streams on local files.
  PlayerCore changes the playback and scrub decoders together on successful background setup. The session
  check drops stale results. PlaybackTracks.swift reads bounded windows of embedded plain text, mov_text,
  WebVTT, SubRip and ASS/SSA on a serial worker. Displayed frame time drives SubtitleOverlay. Changing a
  selection cancels the previous read and closing resets both selections. Bitmap subtitles, external
  sidecars and ASS styling are unsupported.
- `AppDelegate` handles launch/open events, menus, settings and top-level application coordination.
- `PlayerWindowController` coordinates a player window, its `PlayerCore`, views, playlist, Home, slots, inspector
  and plugin panel. Its large size is not permission to mix another independent subsystem into it.
- `PlayerCore` is a main-thread state machine. It owns frame cache/filler, playback clock, audio and export state;
  its weak `PlayerCoreDelegate` delivers frames and state/feedback to the UI.
- `PlayerWindowController` sends playback feedback to `FeedbackHUD` above the visible timeline and filmstrip.
  The HUD updates one badge in place and replaces its one-shot fade deadline. Seeks can use the directional
  transport button or the navigation filmstrip instead.
- The optional playback provider can link the static `FrameScrubPlayback` product. A single worker owns
  `OnDemandVideo`, which uses `MediaSource`, `ReadCache` and `VideoDecoder` directly. The provider can
  duplicate a read-only descriptor into `FileByteSource` without resolving the file path. The cursor
  seeks by presentation timestamp and decodes the needed region on request. It starts no full-file index
  or prefetch. Each cursor retains a contiguous run of already decoded pictures, up to 64 MiB or 24
  frames with a minimum two-frame seek bracket. Nearby steps and seeks reuse its presentation timestamps,
  while a miss seeks to the preceding keyframe. Its owner closes the read cache to cancel stale I/O and
  discards the cursor after failed or cancelled decode work.
  The shipped extension also owns an audio decoder over the same cache and schedules one future picture
  against `PlaybackClock`. WebP uses `AnimatedImagePlayback`. GIF always uses the descriptor-backed FFmpeg
  cursor, with a two-block (4 MiB) input cache and a decoded history of at most 24 frames. On machines
  with enough RAM the GIF history grows from 64 to 192 MiB to keep adjacent reverse steps in memory.
  Packed BGRA preserves transparency and FFmpeg retains positive frame delays starting at 10 ms. A bounded GIF prefix
  supplies the loop count. On arm64 macOS 27.2.1, a 151 MiB mounted example and a local synthetic 1 GiB GIF
  reached frame zero in 0.76 s and 0.17 s. The test process peaked at 163 MiB and 167 MiB respectively after
  stepping forward, reversing, and seeking. These figures include the test runner and use warm filesystem caches.
  Protocol v4 accepts captured scroll and supported key events from Loupe. The provider loads the standalone
  layout, input bindings and scrub settings on its worker at media open. Its sandbox has read-only paths for those
  four configuration files. `GestureRouter` produces frame steps and transport actions. Scrubbing pauses on the
  first matching movement. Volume changes only the scene's audio mixer and is initialized from the player's config.
  Protocol v5 adds a viewer-wide play/pause command and a fixed 48-point transport row. Timeline drag and
  accessibility value changes submit seeks through the same worker, with one current request and one replacement.
  Protocol v6 toggles Auto Color and vibrance. The decode worker analyzes one picture per Auto Color
  enable and reuses the result with FrameScrub Core's renderer. The remote picture handles pan,
  magnification and right clicks. The host cancels a pending click when a right-button wheel gesture
  claims the press. A frame step also cancels the click before it pauses the clock.
  Scene removal or XPC invalidation stops the clock and releases the media. The `paused=1` open link suppresses
  autoplay and preserves the requested presentation time when the standalone player's exact index becomes ready.
- Open/seek/input → controller → `PlayerCore` → index/cache/decoder work → delegate frame → `VideoView`.
  `PictureQueue` and `PreviewProvider` concern presentation/previews, not a second playback source of truth.
  The opt-in display sync mode passes the visible view's display-link timestamps to `PlayerCore`.
  `FrameIndex` identifies constant-rate PTS. `DisplayPlaybackSync` schedules those frames on a stable
  display cadence during forward 1× playback. The audio engine follows with pitch-preserving tempo
  correction. For an otherwise constant timestamp grid with collapsed adjacent PTS pairs, the
  playback clock uses the recovered grid while the index retains each original PTS for decoding
  and frame-accurate navigation. Seek, pause, clock restart or loss of the display cadence resets the schedule. The
  ordinary playback clock supplies the position for re-entry and for sources without a compatible cadence.
  The Info panel combines source-frame gaps counted by `PlayerCore` during continuous 1× playback and
  deliveries replaced by `VideoView` before submission. Clock restarts and frame-index remaps start a new
  frame-number comparison. Physical presentation timing comes from opt-in Metal diagnostics.
- `VRPlaybackSession` (App) owns source-specific format selection, viewport (yaw, pitch, roll, field of view and viewer height),
  eye and stabilization. The normal media probe supplies provisional spherical and stereo side data. After the
  first picture, a bounded utility MP4/MOV read checks the selected track for a V2 declaration and its mesh and
  camera orientation directory. Without V2 it checks the track's V1 panorama crop fields. Both take precedence
  over the provisional demuxed geometry. An unambiguous coverage and packing label in the filename is the final fallback.
  The session retains the resolved orientation at the current picture's source timestamp across drag and resize.
  Motion workers share four bounded windows and batch adjacent sample-size, chunk-offset and packet ranges.
  The initial probe can leave a mixed camera track unconfirmed until playback reaches an angle-axis sample.
  I/O failures leave the requested window retryable, and source changes cancel reads and discard stale results.
  The existing `ResumeStore` saves VR settings independently of marks, positions and color.
  A library scene keeps that state under its server-qualified ID across mounted-file and stream opens.
  Resolved web items use the existing page and item key. Each window keeps views for direct streams
  in a bounded memory cache for return visits and virtual cuts. A resolved item without a stable ID
  keeps its viewing state only while open, since several items may share the same page address.
  `VRMenu` serves the View menu and the transport and reads shortcuts from the player's effective input map.
  The transport routes direct projection, reset and eye buttons through the same input commands and folds extras
  into the menu at narrow widths. The persisted height is relative to an assumed level ground plane and independent
  of yaw, pitch, roll and field of view. Below the world horizon the panorama kernel reprojects the ground plane
  from the adjusted height. The mesh path applies the corresponding forward transform to the lower hemisphere,
  with GPU clipping at the world horizon. Directions above the horizon map to the distant background.
  `VRProjectionRenderer` (Core) uses the retained decoded picture and renders only the selected perspective.
  `VideoView` uses the same `DisplayScaler` as 2D zoom to resample the perspective. For minification in quality
  modes it projects above display resolution within a bounded area, then reduces with Lanczos to suppress aliasing.
  Bilinear mode projects directly to display size.
  Each window has one submitted preparation and one replaceable request. Source changes cancel its old preparation
  and reply. The shared serial resource cache still serves independent workers and other windows. Submitted mesh
  draws retain their GPU resources through command-buffer completion.
  The window wakes its display link when look, zoom or visibility changes and parks it once paused rendering
  settles. A failed paused draw gets one retry. A positive drawable presentation timestamp advances
  `VideoView`'s retained VR capture frame and view. Source changes release the retained pair and reject late
  callbacks. Save and Copy use that pair during VR playback and when the paused target is already on screen.
  A paused seek to another frame freezes the requested view at command time while its picture decodes.
  The hover worker uses the current viewport, and the
  filmstrip and cut-poster providers cache a forward view for the source and selected eye. A ready-only filmstrip
  request can reuse a decoded frame when its camera orientation is also ready in memory. A permitted ordinary
  request resolves cold orientation on the worker. Stabilization, format or eye changes replace that preview
  configuration. `FrameExporter` receives the captured viewport for Save, Copy and A–B export.
  A–B uses source timestamps to resolve camera motion and scores export
  candidates in the selected perspective. VR range exports wait before starting new decode, analysis and file work
  when the owning player needs its current picture or has a foreground projection in flight. Cache resolution,
  GPU completion and export cancellation wake the utility workers without polling. In-flight work can finish.
  [VR design and limits](superpowers/specs/2026-11-29-vr-2d-viewing-design.md)
- `OpenFailureView` routes its recovery buttons through the existing file-open and browser-return paths. The failure kind selects the default recovery action for Return and keypad Enter.
  `GoToField` keeps the draft input and displays the controller's correction when a jump cannot be made.
- The window creates `Plugins/ExportToolsPlugin` through `ExportToolsRegistration` on the first
  range export or clip save. Its host retains transport, layout and file access. It reuses the timeline prompt and retains one active
  sheet draft for frame or clip export. A new exact index refreshes that draft. Dismissal cancels
  frame counting before detaching the sheet. Callbacks check draft identity before applying choices.
  The window manages focus and layout, and `PlayerCore` executes the export.
  For A–B frame export without a complete range, the coordinator shows `ExportRangePrompt` next to the timeline.
  Disabling export dismisses the prompt and draft and cancels an active frame range. The app creates
  ClipQueue on the first accepted clip job. The worker exits after draining, and accepted writes keep
  their quit/idle callbacks even when the window disables further exports. PlayerCore builds a frame
  exporter only on demand and invalidates it when its source or rendering settings change.
  Single-frame capture, A–B repeat and mark playback remain independent of these tools.
  The prompt buttons use the existing loop command and the window keeps the timeline visible until the prompt closes.
  `ExportSheetView.Choices` owns the export draft, including the custom pixels entered in `OutputSizeField`.
  The review uses the player's range and index and the exporter’s configured destinations and format.
  Frame-rate counts run on one utility worker with one replaceable request and cancel when superseded or closed.
  The sheet sends validated options to the coordinator when Export is activated.
  For Save Clips the window controller keeps the open sheet’s selection and summary together. When
  the exact index arrives, the controller refreshes that summary. Replacing the file dismisses the
  sheet. Only confirmation saves the marks and remembers the chosen mode.
- The seek bar exposes the timeline as a separate accessibility slider alongside its transport controls.
  Slider adjustments use the existing time-based seek path for source files and virtual cuts. The window
  observes VoiceOver state changes to keep playback controls available even while paused.
  The transport groups navigation, audio and speed, and viewing actions on three adjacent surfaces. It exposes its visible buttons as an accessibility group. When the full row cannot fit, Play/Pause
  and ±10 seconds keep their targets and the More menu reuses the secondary actions. Focus follows controls into
  the menu button and back to the original action when it fits again.
  When a paused source seek waits for its picture, the timeline labels the target until `VideoView` confirms
  the target's Metal presentation. Only the readout awaits that callback. Paused capture and mark commands use the
  player's selected position, and ordinary playback keeps its usual readout.
- The window retains one projection of the current video's cut marks for the seek bar. PlayerCore advances
  its mark revision when the marks or frame index change. The window rebuilds frame ranges and keyframe
  lead-ins on the next timeline update and discards the projection when closing the source.
- `PlayerWindowController.configurePreview` creates one `PreviewImagePool` per open-file preview configuration,
  shared by hover `PreviewProvider` and `FilmstripPreviewLoader`'s provider. `preview=no` disables only
  the hover provider; filmstrip visibility independently gates its utility loader. It bounds small SDR images by entries
  and pixel bytes, with actual PTS/rotation/resolution identity. Providers reuse matching `FrameCache` keyframes
  before opening their own decoder; Core Image construction/rendering stays on each provider's worker.
  Shared-pool hits can bypass a busy provider worker; delivery generations prevent an older cold result from
  replacing a newer ready image. Network throttling applies only to cold reads, with the first read immediate.
  In automatic mode, full-block reads from mounted network files feed a bounded per-mount timing history.
  Hover, visible film and navigation use its current interval. Playback demand and stale measurements restore the
  conservative interval. See [SMB preview measurements](bench/2026-11-27-smb-preview.md).
  Hover applies crop and pixel aspect on a latest-only rendering worker. The controller delivers the result only
  for the current hover request and geometry. Clearing hover or closing the file invalidates an outstanding result.
  Page streams key the shared pool by the resolved video URL. A nominal index can reuse a pool image or
  playback picture at its requested PTS when the decoded timestamp matches that PTS.
  The film loader selects reusable samples first, then centre-first misses, with one utility request in flight
  and at most `TimelineFilmLayout.maximumCells` pending times. `PlayerCore.allowsBackgroundPreview` requires
  resolved foreground work (cached or terminally undecodable current frame, also the next frame while playing).
  A cold local filmstrip decode also checks foreground demand on its worker before opening or rendering and
  during packet traversal. When a paused local backward step is filling a chunk, cold filmstrip work yields even
  after the focus resolves. A chunk that held a preview signals its completion once, outside the filler lock;
  the current session wakes the loader on the main thread. Ready pictures remain reusable. A deferred sample stays in its current visible or warm batch and is retried when the
  player can spare the decoder. Ready images are served without asking for another decode.
  Visible Stash filmstrips try matching ready pictures first, then sample time cues from `StashStoryboard`'s VTT
  and sprite sheet. One utility request at a time fetches and crops bounded assets with same-origin authentication.
  Each cell is keyed by its time. Hiding or replacing the filmstrip cancels its pending storyboard work. Missing
  storyboards and cues fall back to the ordinary preview path. Folded warming reuses ready images while the
  storyboard is available or still untested.
  `CacheFiller.onFocusUnavailable` reports the unresolved-to-undecodable focus transition outside its lock;
  PlayerCore checks session/current position and emits a state change even without a displayable frame.
  Visible drag and scroll scrubs replace the pending thumbnail batch as the playhead moves. The batch dwell
  keeps its deadline and the loader still waits for foreground readiness. Hidden/interaction gating and
  display/state callbacks defer/resume work without polling. Stop suppresses
  queued delivery/completion; old providers can only populate their old per-file pool.
  The folded strip reveals as soon as the pointer enters its future height. Folding cancels any pending pointer hide,
  and a manual fold suppresses hover reveals until the pointer leaves the reveal zone. Opening by command waits for
  the pointer to enter before arming pointer-based hiding. A bounded preparation snapshot runs on
  the same worker and yields to visible requests. For mounted and local files, it prepares the full strip's
  missing samples before extra mini-strip samples, within the same screenful limit. Preparation reuses
  available frames first and decodes one miss at a time while the foreground is ready, including during playback.
  After a mounted thumbnail takes 250 ms, one delayed wake gives playback another 250 ms before the next miss.
  Remote streams reuse ready frames during playback. A failed speculative read ends the batch of misses
  without disabling visible previews. `readyOnly` prohibits fallback if a cached source is evicted. Filmstrip reads
  skip read-ahead and software fallback uses one codec thread. Index/configuration readiness, paused position
  changes, folding, live resize completion and visibility restoration trigger planning. During playback a displayed missing
  sample can trigger planning, with no per-frame replan for all-intra media. Folded delivery caches without
  invalidation. Active hover preview, export, interactions, Home and occlusion gate preparation. It uses the same
  reader and introduces no full-file scan or timer.
- The window controller keeps the linear seek bar and transport visible at rest in paused windowed playback.
  Fullscreen uses the existing automatic hide policy. VoiceOver, keyboard focus and the persisted Always Show
  Playback Controls setting hold the controls in either mode. Tab enters and leaves the timeline controls from the
  video responder. The Settings, View menu and timeline context menu share the existing user defaults preference.
  A visible mini filmstrip sits below the playback controls. Short windows reserve the interactive timeline area
  when it would cover the top back button. The full filmstrip uses mode icons with accessible names and switches
  to a single menu when there is too little room beside the transport.
- When the network policy delays `CropSampler`, the player window offers its first decoded picture for
  an early Auto aspect check. The utility queue samples the NV12 luma plane without another decoder or
  file read. On an M4 Max a 4096×2160 SDR frame with 128-pixel pillars took about 3 ms in a debug build
  at the existing 256 samples per line. The multi-keyframe result supersedes this hint, including a
  return to the full picture. Cancellation and sampler identity reject stale results. Manual aspect
  settings, VR and window size are unchanged.
- With `navigation-filmstrip=yes`, the window controller records the actual positions before and after user navigation.
  With `navigation-filmstrip-seeks-only=yes`, only relative time seeks, Go To time and revert seek start
  automatic reveals. Scrubbing cancels a transient reveal. Pinned and full strips still follow all moves.
  `NavigationRibbonView` keeps the first origin and uses one expiry job for the burst. The folded
  presentation clips an aspect-sized row to the available width. Narrow images use more closely spaced samples, within
  the same screenful limit as the full strip. `SeekBarView` chooses the samples and interpolates the actual
  position between their times. The view repositions retained thumbnail layers and the row together beneath a fixed
  playhead, drawing only new pictures. The retained settings popover groups scale, image fit, motion and mini dimensions
  on separate pages. Crop & Fit applies to both strips, including Playhead Focus. Fit changes reuse the existing pictures.
  Both strips place whole-file progress under the thumbnails. The full strip's larger progress rail shows its own
  hover time and seeks on that same linear scale.
  Passive native glass backdrops share the over-media palette and leave timeline hit testing with the owning views. Hover
  or an open settings popover holds the ribbon. The reveal uses one small rise and the exit fades out, both omitted
  with Reduce Motion. The menu shortcut updates the same auto-show preference as Settings.
  The mini strip pin is saved in user defaults. The full strip takes precedence while open and folding it restores
  the pinned mini strip at the current position, which follows existing player state callbacks and shares the same
  picture cache and loader. Temporarily hiding the mini strip keeps its bounded tile row available for reuse.
  Idle preparation puts the selected scale's samples in the existing
  bounded batch. While the ribbon is visible its missing pictures replace the loader's visible batch. Ready pictures and
  playback frames can fill it during the foreground seek. Cold reads wait for foreground readiness and the existing
  network dwell. Compact and open film share the same serial utility worker. Opening the full film or clearing the journey
  discards the compact batch; an in-flight decode can still enter the same file's cache.
  The mini strip centers the current time on the playhead and adds a quieter duration when it fits. Its scale
  button reports the visible time span by interpolating its sample times at the clip edges. Fixed Intervals draws
  relative time marks using its seek projection, with authored fragment markers taking precedence. When either
  strip takes over from the other, the destination playhead draws immediately. For 210 ms the full
  picture surface expands from the compact width or shrinks toward it using a soft-edged compositor mask.
  On the way back the mini pictures fade in while the full strip keeps its picture surface in place until the
  animation finishes. The transition uses the existing pictures and adds no thumbnail work or timers. Reduce Motion
  swaps the strips immediately.
  Pending thumbnails reserve their cells.
  The frame count requires an exact index and a single source fragment on a virtual cut.
  Fixed Intervals keeps the current time at the playhead and labels the pointer's seek target when the labels fit separately.
  Its detail row shows the virtual-cut fragment. Virtual-cut hover maps the target to source time,
  with a frame index when the session already has the exact source index.
- Full Duration (initial mode) and Playhead Focus use the same one-row midpoint samples and keyframe cache.
  `TimelineProjection` maps both file boundaries to the viewport edges. Only Playhead Focus magnifies the
  playback region. `FilmstripGrip` resizes the row from 36 to 200 pt and double-click restores 88 pt.
  In both whole-file modes hover and wheel refinement work from the first pointer event, including
  during playback. Resuming clears an old hover once. Subsequent playback ticks preserve the new target.
  The yellow pointer previews a time without seeking. The rail below the film maps its full width
  linearly to duration for hover, clicks and drags, bypassing keyframe snapping. The folded rail retains
  the configured seek mode. `SeekBarView` freezes the projection during a drag. Shift uses one tenth
  of the linear rate. Wheel input shows the signed frame offset from the initial pointer target.
  Release seeks to the displayed target and closes the overlay. Stationary tracking events and
  repeated clicks retain the wheel target until pointer movement, exit, another seek or Escape.
  Option-drag and Fixed Intervals retain direct dragging. Virtual cuts keep their source-aware readout.
- `PlayerWindowController` requests the indexed presentation time immediately for skimming, falling back
  to a keyframe on a nominal index. `PreviewProvider` retains playback priority and the shared read budget.
  The visible row can reuse ready pictures while cold reads are gated, including during a skim.
  Paused indexed rows request one keyframe per group followed by distinct times for repeated cells.
  The controller holds the last visible picture across target changes. A cached thumbnail or the first
  output of a progressive seek can appear with ≈ until the matching frame arrives. The serial preview
  worker continues forward within the GOP and drops superseded work when the target changes groups.
  Interim delivery never completes an exact request. An exact index arriving during hover retries the target.
  `HoverPictureStream` consumes an AsyncStream with one newest waiting picture. Its cancellable task
  runs geometry and VR transforms off the main actor. A late picture can advance toward the live
  target only while pending. Only the latest render generation may update AppKit. Leaving the timeline
  cancels the stream and provider request. `SkimOverlay` sits
  above the player surface and ignores hits. Above Filmstrip uses `PreviewView` with its own 60–360 pt
  image height, constrained by available space. Neither presentation changes the playback decoder.
  See `TimelineFilmLayoutTests`, `PreviewTests`, `SeekBarBench` and the window lifecycle hover bench.
- Fixed Intervals and legacy direct navigation retain click transitions.
  Distant clicks can briefly blend the old and destination geometry on the finite transition timer.
  Thumbnail requests resume for the settled view; intermediate positions never
  reach the decoder. File changes, other position input and hiding cancel the coast.
  The optional frame preview uses `VideoView`'s existing display link while paused. It checks for every ready
  intermediate frame in a corridor of up to 240 frames under one cache lock, or uses up to three existing
  filmstrip thumbnails. It performs no media reads and keeps the normal seek authoritative for edits,
  exports and playback. New input, a new player frame or hiding ends the preview.
  VideoView limits preview density using cached availability, the display link interval and recent CPU
  encoding and GPU execution times. It retains at most one sampled command buffer and reads its
  status without waiting. A pending sample can skip an intermediate picture. The destination draws normally.
  A direct drag uses its mouse-down projection and moves the real playhead, with throttled mark haptics.
  Slow drag gains use the local frame interval, with an optional detent on a nearby editing mark. Reversing
  releases the detent on the first movement. The preview sampler reserves a short consecutive arrival run
  when it is already in cache and fits the display budget.
  Painted mark handles identify a specific source-frame boundary and share `EdgeDrag` bounds, undo and
  cancellation with the wheel editor. The view holds its pointer-down projection during the edit.
  A latest-only utility worker can make one original reference thumbnail from the decoded cache.
  A fast release advances at roughly 30 samples per second on the same finite timer and interpolates the
  film geometry between those updates. It lasts up to 220 ms at the default transition setting.
  The horizontal trackpad gesture accepts native momentum only for its owned scroll sequence.
  Each sample must be ready in the playback cache and inside the current segment lock. The first miss,
  a fresh grab, a command or hiding cancels the coast. Edge resistance shifts only the film cells.
- `LowLatencyDisplay` (App) owns display-only Apple LL SR, temporal-only LL interpolation and Temporal Noise Filter.
  For TNF the controller retains at most one previous and two next cached originals with index timestamps; LL FI needs
  one consecutive next frame. `PlayerCore.onDisplayReferencesChange` wakes only the current TNF neighborhood when
  a cache insertion fills a missing reference, allowing paused refinement without polling or new decoding; Core's decode/cache/index/audio
  ownership is unchanged. `LowLatencyVideoProcessor` (Core) owns serially accessed VideoToolbox sessions and
  configuration-derived buffer pools/format transfer. `LatestVideoWork` bounds requests to one active plus one
  replaceable pending value; generation and revision invalidate old results without releasing active GPU buffers.
  Session startup/processing run off-main; original-first fallback never holds the player clock. Intermediates
  are selected on the existing display tick using the playback clock; pause, reverse and non-1x speed bypass FI.
  Settings, seek discontinuities, file changes, hiding and shutdown invalidate display results. A one-shot idle
  callback closes processor sessions after five seconds; output buffers remain retained and immutable. No new
  decoder, unbounded frame queue, repeating timer or export effect is introduced. LL processing precedes upright
  crop, Subject Focus, colour and the existing MetalFX/Lanczos screen fitting. Original and LL outputs have separate
  scaler caches. Unsupported dimensions/factors explicitly bypass effects without pre-downscaling sources. HDR bypasses
  LL SR/FI; TNF uses API-required lossless 8/10-bit buffers with propagated metadata and the normal display tone-map/
  headroom plan. `TemporalNoiseFilter` (Core) validates adjacent references, trims to configuration counts and marks
  discontinuities for jumps/repeated frames. TNF precedes SR and explicitly bypasses FI in this experiment. Failure
  caching prevents model reload loops; output buffers remain immutable and owned through completion. TNF defaults
  to paused/settled frames: LatestVideoWork defers its single replaceable pending request for 120 ms, cancelling
  prior scheduled starts without retaining obsolete buffers. Playback TNF is an explicit experimental mode, since
  measured 4K processing (~31 ms) missed presentation deadlines in the original-first pipeline.
  `FRAMESCRUB_CONFIG_DIR` optionally selects an absolute config directory for isolated launches. Opt-in GPU patch
  hashes and LL work/result/intermediate metrics support pipeline diagnosis. Custom deblocking and image SR have
  been removed; saved/copied images resize with Lanczos. Legacy removed config keys are accepted for migration.
- Experimental SDR Filter Lab belongs to `DisplayScaler`. Deband and chroma cleanup run at
  the scaler's input resolution, BEFORE screen fitting; MetalFX anti-ringing and output dither
  run AFTER scaling and before existing sharpening. Optional perceptual grain follows sharpening. This input may already contain Apple LL
  processing when enabled. `VideoView` prepares shared immutable GPU pipelines off-main once.
  Separate pre/post `ArtifactFilterRenderer`s each own at most two reusable private textures,
  at source/output size respectively. MetalFX's original input texture is reused for source
  cleanup; the filtered texture goes directly into MetalFX without another CI copy. Post AR
  references that actual filtered input. Other scalers render source cleanup once and consume
  its CIImage. No CPU readback, per-frame worker queue, temporal history or new timer is added.
  Split/changes compare FINAL scaled images. When source cleanup is enabled, an extra original
  baseline texture and upscale are created only for comparison, then released on returning to
  processed view. Comparison uses an unaliased post scratch texture. Settings/readiness request
  paused redraw; moving zoom retains its existing cheap path and refines after settling.
  `ArtifactFilterPanelView` exposes full grouped controls as a lazy transient tab in the shared Slots host.
  It uses the same PreferencesStore as Settings/menu, refreshes through existing config application,
  and commits sliders on release / numeric fields on editing end. Shared slot typing detection
  keeps it visible during numeric editing. The panel disables controls outside the selected method and
  preserves their settings. The preferences notification refreshes the panel once on a slider change.
  Cleanup profiles preserve grain and introduce no new passes.
  PlayerCore overlays the open video's filter switch on the shared settings. ResumeStore persists the switch
  by file path and size or resolved web item key, independently of position, marks, colour, and VR.
  Streams without a resume key keep the switch for the current open. The panel and View menu read the
  switch and its origin from PlayerCore. N and Viewing profile Forward toggle it. With Shift, or through
  the View menu's default action, they save only the switch as the default in PreferencesStore and drop
  the open video's override after a successful write, provided the same video and switch edit are still current.
  Comparison, strength and method parameters remain shared across videos.
  Option-N opens the panel. Forward + wheel adjusts the shared Overall effect. Default saves and wheel
  updates both use the existing utility preferences writer.
  No auto-activation policy is installed.
  HDR bypasses encoded-SDR filters. Config/Display settings and `ArtifactFilterMenu` share
  the existing store; decoder/cache/export ownership is unchanged. `filters-pipeline` measures
  real DisplayScaler at 6144×3456; `filters` retains the old direct post-scale microbench.
  `filter-fixtures`, `filter-images`, and `filter-order` are offline GPU evaluation commands;
  their I/O/readbacks never enter player presentation. libplacebo shader adaptation notices
  travel with packaged apps; reference mode uses separate source with retained LGPL notice.
  `PerceptualGrainPipelines`, prepared in the same off-main pipeline task, owns immutable
  independent monochrome template banks and shader states, including prepared AV1-style and
  particle banks (16×64² R16F each) loaded once off-main
  from Core's SwiftPM resource bundle. Old styles retain 4×128² banks. The shader queries bank
  dimensions/layers, and both fused/general encoders use one explicit style-to-bank mapping.
  `GrainTemplateBank` searches app/framework/CLI bundle locations and throws on missing files;
  standalone packaging copies `FrameScrub_FrameScrubCore.bundle` into Contents/Resources.
  No source files or patterns are fetched, synthesized or read from disk on a video frame.
  Each scaler's `PerceptualGrainRenderer`
  owns a quarter-source-size R16F mask and, on the general path, one reusable output RGBA16F texture; mask sampling
  examines every source-pixel phase and protects luma/chroma structure. It compares original
  and pre-cleaned input activity, with a weaker baseline in already smooth regions. This is
  a texture heuristic, not artifact detection. Random-offset blocks use variance-preserving
  overlap. VideoView supplies decoded frame numbers as deterministic seeds; pause redraw and
  reverse seek reproduce the pattern without a timer or image history. Grain is added after
  post cleanup and sharpening, before final split/changes. Nonzero sharpening needs a separate
  staging texture; sharpened comparison has one additional reusable staging texture. HDR/off
  bypass and release grain buffers. The original comparison side remains grain-free.
  The common MetalFX+luma/edge AR+grain path with sharpen0/dither0 is fused: shared
  `antiringValue`/`grainValue` functions are compiled once in the artifact Metal library.
  The fused encoder writes an existing post-renderer scratch target and releases its separate
  grain output/staging, retaining only the mask. Comparison excludes that processed target.
  Sharpening, dither, directional cleanup, grain-only and non-MetalFX retain the general path.
  `grainUsesFusedPass` is a diagnostic for actual path selection, not an activation policy.
  Normal source-frame scrubbing uses this same display pipeline. A paused source picture can submit once
  after the input turn using the latest view state when the current display interval has not submitted a picture.
  The next tick can request a draw for any newer pending state. Playback, filmstrip previews, moving zoom/pan,
  and timed colour and focus transitions request draws from the display tick. Hover/filmstrip thumbnails are separate.
  A serial drawable acquisition queue can wait for one drawable per `VideoView`. The main thread keeps
  selecting pictures while the wait is in progress. On return it encodes the latest eligible state and
  drops the drawable if the view is hidden, detached or its backing size changed. The diagnostics can
  configure a two-drawable layer to measure the effect of the drawable pool depth on presentation.
- For interlaced streams, MediaSource records the first coded field. Settings → Display →
  Automatic deinterlacing controls the main 2D VideoView. Its lazy FieldReconstruction kernel
  runs before rotation and scaling on playback, paused frames and cached frame previews.
  It compares the current field pair against a weave with one resident predecessor from
  FrameCache. A GPU reduction over an 8×8 sampling grid selects a whole field only on a
  decisive difference in alternating-line contrast. Uncertain pairs use local correction.
  A miss uses spatial correction without scheduling a decode. On pause, PlayerCore's
  session-checked frame insertion callback lets VideoView refine the same picture once
  either neighbour arrives. For all three Metal methods, VideoView submits a
  resident triplet to LatestVideoWork (one active and one replaceable request).
  MetalFieldProcessor owns a serial libavfilter graph via Sources/CFFmpeg/fields.h.
  Adjacent pictures reuse the window. Seeks, changed buffers and method switches start
  a fresh window. The current picture alone can accept a completed result. Field Match
  covers missing references, pending work and graph failure. Interlaced sources use
  unpacked P010 for 10-bit Metal access, which may reduce cache depth.
  Progressive and unknown streams bypass the kernel. VideoView defers drawable submission during first-use kernel
  preparation and rebuilds the latest picture when ready. PictureStats reports the field
  order and available reference independently of the artifact filter switch. Apple LL consumes uncorrected buffers, so it yields while field
  correction is selected. Frame numbers, timestamps, thumbnails and exports stay unchanged.
  See `Tests/FrameScrubCoreTests/FieldReconstructionTests.swift`, `MetalFieldTests.swift`
  and the [Metal comparison](bench/metal-deinterlacing.md).
- `VideoView` applies optional Subject Focus before display scaling. `SubjectMasker` owns one mask worker and one
  replaceable pending job; recurrent model state stays on that worker. Models remain user supplied outside the repo.
  `SubjectMatting` keeps native half-float conversion on Apple Silicon; Intel uses Core's `HalfPrecisionAlpha` to convert raw IEEE binary16
  through vImage before the same clamp/round. Non-unit strides are packed, scratch is bounded by the model plane,
  and vImage tiling is disabled so no second worker is introduced. At 768×432, scratch peaks at about 1.90 MiB.
  A release x86_64 helper under Rosetta on M4 Max (30 warm runs, wall time) took 0.40 ms for dense storage and
  0.66 ms with a column stride of two; this is not a physical Intel Mac latency measurement.
  `SubjectFocusing.swift` exposes the control and render interfaces. On first use the window
  creates `Plugins/SubjectFocus/SubjectFocusPlugin`. The panel alone needs no mask worker.
  `SubjectFocusPresentation` owns masks, transitions and still refinement. Disabling removes the
  transient tab, detaches the render stage and drops observers and results. A rapid reactivation
  can reuse a draining worker on the same surface to avoid overlapping inference. `SubjectFocusSettings` stores the shared last style. The controller reads the optional
  launch style once and consumes it on the first eligible picture.
  SubjectMasker creates SubjectMaskEngine on its serial worker at first use. Disabling the effect,
  entering VR, clearing to blank or closing the view invalidates old results and releases the engine
  on the worker. A fade can reuse the last mask without starting another inference.
  `SubjectFocusPanelView` is a transient singleton native tab registered by the app's `SlotsController` adapter;
  the shared Slots host owns its capsule, width, pinning, backdrop and visibility. No second slot implementation is used.
- The Core `PlaybackDiagnostics` API creates a `Plugins/DiagnosticsRecorder` only for an explicit
  absolute pipeline report destination. The recorder bounds recent samples and configuration groups, writes local JSON on a utility
  queue, and distinguishes GPU execution from physical drawable presentation. Decoder and preview workers record
  their own stages; the app records masks, UI and display events. The app’s `DiagnosticsPlugin` flushes captures after
  existing asynchronous user-state persistence. See [pipeline diagnostics](bench/playback-diagnostics.md).
  Opt-in `PlaybackFrameTrace` joins display-link ticks, playback choices, view arrivals, off-main drawable
  acquisitions and Metal callbacks by event ID. The audio sampler contributes clock anchors. The bounded
  capture is sealed and written asynchronously at quit.
- Byte input → `ReadCache`/`ByteSource` → `MediaSource`/`VideoDecoder` → `DecoderBackend` (`VTBackend` or
  `FFmpegBackend`) → decoded frames → `FrameCache`. `CacheFiller` plans background work around the position.
  CacheFiller, PreviewProvider, GridPreviewDecoder and OnDemandVideo open a video worker
  MediaSource. Only these workers opt into skipping MKV attachments and lazy fMP4 indexing.
  They take their timeline from the player. Edit lists force full fragment indexing.
  Metadata, audio, stream selection, scans, remuxes and the HLS demuxer retain full opens.
  FFmpegBackend limits automatic VC-1/WMV3 software frame threads per decoder.
  See [the playback measurements](bench/ffmpeg-playback.md) and StreamProbeTests.
  For indexes with repeatedly collapsed timestamp pairs, libavcodec supplies codec picture order while using
  VideoToolbox acceleration when available. Both pictures of a pair are retained for exact landings and assigned
  their successive timestamp slots in codec order, including when a decoder is re-indexed after opening.
  Scrub audio uses the same recovered cadence as the playback clock.
  Direct HTTP(S) `.m3u8` VOD opens use `HLSDemuxInput` with libavformat's HTTP and verified HTTPS transport.
  Video and audio open their own demuxers under one `HLSMediaSession`. It shares cancellation and a bounded
  in-memory cache for completed whole init and media responses. FFmpeg streams new bytes through as they arrive.
  The HLS demuxers disable persistent HTTP connections so a failed init-segment request leaves the demuxer usable.
  Byte ranges, redirects, playlists, cookie-dependent requests and oversize objects use native reads. The filler
  interrupts obsolete reads on cold jumps, and audio interrupts old reads when its playback generation changes. An explicit seek can
  retry frames skipped after a segment failure. VOD uses a duration and nominal-rate timeline without downloading the
  full stream for indexing. The forward worker fills the bound ahead of the playhead and leaves played frames
  in the existing decoded cache for backward scrub. A cold paused seek retains up to three nearby pre-roll frames
  from that same decode and publishes the target first. During normal playback and pause it is the only video
  decoder filling that window. During forward playback the clock holds both tracks when a requested video
  frame is still loading. The HLS preview provider reuses ready frames only.
  The file and HTTP Range paths use the byte cache. A newer distant cold jump outside the GOP in progress
  can stop obsolete forward pre-roll at a packet boundary. An absolute paused jump to an earlier picture
  in the same GOP can also stop it on a local file with an exact index and no loop or locked region. A later cold
  target in that GOP can continue from the forward decoder's existing packet cursor. This uses the same
  exact landing and nearby history as a demux seek. If the cursor ends or passes the target, the decoder
  retries from the target's keyframe. Replacing an index stops pre-roll on local files.
  The forward decoder repositions on its own worker. Shared
  reads that have already started can finish into the cache. Reads started before the jump cannot schedule more
  read-ahead for the cancelled generation. With an exact index on a local file, a cold paused landing retains
  up to eight already traversed pictures within the planned cache window and publishes the target first.
  For a long forward jump from the visible picture, the active preroll can separately send a single near-target
  preview without caching it or requesting scrub audio. Both the worker and player validate the target before
  publishing. The player checks its session, pause state and visible frame and excludes virtual cuts and locked
  segments. A long paused backward jump can request an image already in the shared preview pool. It must be on the
  path to the target, closer than the picture already shown and within one second and 60 frames of it. The
  window presents it as a thumbnail while the exact picture is pending. It stays outside the decoded cache,
  playback position and scrub-sound path. A replacement seek, playback, or a decoded picture clears it.
  The paused local cache keeps more history for a reversal from unit forward steps and leaves upcoming
  frames ready during coarse forward movement. During sustained local backward steps, it shifts the same byte
  budget toward upcoming frames so longer pieces of a GOP can finish before the cursor passes them. Locked
  regions keep their normal window. For consecutive backward steps on a paused local file with an exact
  index, CacheFiller estimates how many frames will pass while the decoder seeks and decodes the first
  picture. The window borrows up to its existing forward allowance and eviction follows that shift.
  Direction changes, jumps, region locks, index replacement and budget changes reset the prediction.
  No speculative reads are added to the network or HLS paths.
  For distant, paused seeks deep inside a local GOP, the filler can retain the current and previous landing
  with their eight preceding frames. It reserves room in the fill window for the previous landing.
  FrameCache gives these ranges eviction priority within its existing byte budget, including packed entries.
  Playback, leaving the landing region, a new index, a budget change, or a region lock clears that priority.
  The local backward worker also stops between packets when its chunk leaves the active window or playback mode.
  A chunk overtaken by uninterrupted reverse playback still contributes to the decode-level estimate. When
  their plans are full the workers sleep on focus, budget, cache-tier, and sibling progress events. The backward
  worker retains its single jump-settle deadline. A waiting decoder arms a one-shot notification when enough
  of its pixel buffers are released to return its pool.
  The window owns a single web-open generation shared by File → Open URL,
  the external `framescrub://open?url=` handler, Recent, and plugin bridge opens. It resolves pages on a serial worker
  and prepares the selected stream off the main thread while leaving the active player in place. Replacing an open
  cancels extraction or closes both caches. Late preparation is discarded. External URLs and plugin `open({page})`
  resolve pages through the same route. Plugin `open({url})` is explicit direct media.

  The resolver tries installed yt-dlp then gallery-dl, classifies bounded diagnostics, and reports stable item
  identifiers and selected-format metadata. The window opens a specific item from Recent and never stores the signed
  media addresses there. Core uses a page and item key for resume and marks, and reports the advertised format
  in Info. Direct media started through the web path leaves no durable playback record. A terminal read failure
  reaches the window while the current picture is still available. Reconnect resolves again with the last displayed
  time and previous play/pause state. Split HTTP tracks have separate range caches and align to the same clock.
  Extracted videos keep a nominal timeline to avoid a full remote index scan.
  The playback VideoToolbox decoder requests native lossless packed 10-bit surfaces for supported HEVC 4:2:0
  Main10 sources. It falls back to ordinary P010 on session or output incompatibility. The cache charges native
  packed surfaces by IOSurface allocation size. Separate decoders for exports, analysis and thumbnails retain their
  conventional output. The inspector fetches conventional luma on its bounded worker when its displayed source is
  packed. Core Image consumes packed surfaces directly; temporal denoising can pass native buffers to its matching
  configuration without a transfer copy.
  For NV12, `FrameCache` protects the focus and its ready neighbors. Distant frames can move to immutable
  `PackedNV12Frame` payloads using an independent lossless block codec with SIMD on arm64. Packed and ready
  entries share one byte budget and eviction policy. A packed entry counts as resident when planning decodes and
  displaying cached ranges. A lookup that needs immediate pixels returns only a ready surface. A serial foreground
  restore queue prioritizes the current target, then neighboring frames, and publishes through the filler's normal
  insertion callback. One utility compression job can be in flight. It yields when the focus is missing or a
  restore is pending. Both workers do pixel work outside the cache lock and validate the entry and current focus
  before publication. Restored NV12 surfaces stay ready farther from the playhead before becoming eligible
  for packing again. Both tiers remain subject to the same byte budget. Stop and index invalidation prevent
  stale work from repopulating the cache.
  With an exact index, the filler supplies the clip's frame count and its planning fraction. The cache skips
  new software NV12 compression while the entire clip fits that share of the byte budget at the largest
  observed decoded-frame size. Existing packed entries still restore on demand. Budget, index or frame-size
  changes can re-enable compression. Native packed Main10 remains a decoder output format.
  [Live scrub measurements](bench/live-scrub-cache.md) record the production cache and fill behavior.
- Paused scrubbing takes ready pixels directly from the cache. Only a missing target needs a stand-in lookup.
  The seek bar reuses its resident ranges until a frame enters or leaves the cache. Moving between packed
  and ready storage preserves those ranges.
- The standalone player's optional sequential device scrub uses the same input gains, then consumes the
  resulting distance one source frame at a time while the next frame is ready. A cache miss uses the
  ordinary scrub jump for the remaining distance. The window retains only a signed distance of up to
  50 ms worth of nominal display slots beyond its one in-flight frame. Input beyond that capacity jumps
  by the full outstanding distance and clears the old presentation request. `VideoView` acknowledges
  an adjacent step after actual Metal presentation. If that presentation fails with the selected frame
  still current, the window makes one ordinary scrub jump for the unapplied distance. Reversal replaces
  pending distance. Seeking, changing files or index, hiding the window, and decode failure clear the burst.
  Clearing the view reports cancellation before dropping its picture. Virtual cuts and timeline navigation
  use their existing paths.
  The window's main-actor `SequentialScrubCoordinator` owns pending input and the next move. The window applies
  each move through the existing scrub command and asks `VideoView` for acknowledgement of adjacent frames.
- Optional playback volume normalization runs FFmpeg's `dynaudnorm` on stereo PCM on the existing serial
  `AudioOutput` feed queue before scheduling sound in AVAudioEngine. The graph uses one filter thread,
  preserves sample rate and media timestamps, and drains at EOF. Each playback start, seek or audio track
  change creates a fresh graph when enabled. Changing the setting during playback restarts the clock from
  the current picture. The playback provider reads the same setting at open. The user's volume and mute
  are still applied by the audio mixer. The graph is absent when normalization is disabled.
- Paused audio uses a separate `ScrubAudio` decoder and a bounded PCM window. The picture on screen
  primes that window when audio attaches and when playback pauses. The worker wakes on transport or picture
  changes, continues a contiguous decode without seeking again and fills tape extensions in batches for
  local media. Pause-to-play, mute and distant jumps can stop an extension between decoded buffers. Snippet
  readiness checks coverage only. The worker prepares immutable tape snapshots outside the shared lock,
  copies PCM in contiguous spans and applies fades at the edges of those spans. The audio render thread
  uses the latest available snapshot without waiting for the worker. A reversed frame step seeds a bounded
  velocity estimate with the new sign while the regular averaging span fills.
- On the first video-to-Recent transition, `PlayerWindowController` takes the browser and toolbar from its
  window's `HomeReturnPreparation`. A new open pauses any unfinished preparation. The first
  submitted video drawable lets it resume. While the player is visible, preparation builds the native controls and
  lays them out in an unordered window across main-run-loop turns. A return can consume partial progress.
  HomeScreenKit starts sidebar and listing requests when Home is presented. The player releases preparation on
  transfer or shutdown and reuses the installed Home on later visits. When Home covers a closed file,
  the Metal video view parks its display link and resumes on the next open.
  While Home is shown, the controller hides the player's Info panel and stops its refresh timer. Returning to
  an open video restores the panel according to the saved visibility preference.
- Browser → `FrameScrubHomeSource` → listings/posters/catalog → HomeScreenKit UI. Playlist navigation and
  persisted sort/history are application responsibilities at the integration boundary.
  The completed Recent listing also drives `HomeRecentEmptyState`. Its native Open Video button uses the same
  AppDelegate action as File › Open, and the existing Home drop handler still opens dropped files.
  The controller captures the outer window frame before parking or reopening Home's split sidebar.
  It restores that frame while switching titlebar style and toolbar, then attaches a newly prepared split view
  at its final size before restoring keyboard focus. Subsequent visits reuse that view.
  File View uses HomeScreenKit's ordered multi-selection. The Edit menu and context menu exchange file URLs with
  Finder through the system clipboard. `FrameScrubHomeSource` dispatches one filesystem batch at a time to
  `FileViewFileActions` off the main thread. Moves update favorite folder paths, and completed changes refresh the
  affected listing through its existing subscription. Move and Trash report items still used by an export.
  Permanent deletion on volumes without a Trash requires confirmation.
  `FrameScrubHomeSource` builds the Favorites source and sidebar shortcuts from `FolderFavorites` (ordered paths
  in FrameScrub's defaults). Favorites requests the same folder covers as File View. Folder cards show available
  posters from the media catalog before listing any child folder. The background listing then supplies the summary
  and the normal identity-checked cover. Both passes discard results when the request is cancelled.
  Recursive browsing uses the same bounded listing worker and poster pipeline, with
  a separate active result and the opening folder tab as the playback return destination. MediaCatalog serves
  the last successful walk provisionally and replaces it once a fresh walk succeeds.
  Folder renames update favorite descendants. Mount changes and Refresh recheck availability with a bounded utility worker pool
  and repaint the sidebar without changing the browser's location.
  HomeScreenKit's FilePreviewTabs supplies MissionTabStrip and the File View histories. HomeReturnPreparation
  and makeHome both enable preview tabs. A selected or already delivered poster supplies the tab art.
  The browser opts into GridMetal through usesMetalPosters. PosterPlane batches visible video pictures into
  one document-space surface. AppKit keeps captions, input, focus, selection and the fallback pictures.
  The kit cancels stale work on hide. The controller merges saved pins without opening their folders. Explicit
  session restore cancels this merge. Decoding version 1 sessions without pins yields an empty pin set.
  HomeBrowserView reports the visible photo cards, pointer and preview gestures to the host.
  HomeStoryboards keeps AppKit layers over the poster plane and one cancellable utility job.
  Both HomeReturnPreparation and the ordinary window opt into HomeBrowserView.useGridToolbar
  before attaching the toolbar. HomeGridTools places navigation and grid actions under
  the tabs, with the same group sizes and wrapping as Loupe. Breadcrumbs, search and
  application actions stay in the window toolbar. Empty Recent hides the grid row.
  FrameScrubHomeSource registers HomeStartPage, Recent and Favorites as tab destinations.
  New Tab and Command-T open the start page. Files goes to Places and Open Folder
  uses the system folder chooser. HomeStartPage retains up to three recent buttons
  and reads positions and existing thumbnails sequentially on a utility task.
  Hiding the page or presenting a new list cancels that task. Opening a card
  follows the same player callback as Recent. HomeUpdatesBench exercises the
  buttons, Back and switching to an existing folder tab.
  HomeToolbarController exposes the optional Video Cards group. MediaPresentation.toolbarSymbol
  supplies the same icons to FrameScrub and Loupe. HomeStoryboards owns selection,
  temporary Option override and persisted preferences for both the toolbar and View menu.
  Its Card Details menu uses the browser’s name callback and stores metadata visibility and
  duration independently. VideoCaption supplies the grid and the card with matching row metrics.
  HomeScreenModel.VideoCardScale uses picture points to coordinate GridLayout caption rows,
  PhotoCard labels and pointer tracking. HomeStoryboards filters out small pictures before
  scheduling mosaics and drops active skims when resizing crosses the tracking threshold.
  HomeFileTabs captures size, density, mode and sort together with selection and anchor.
  HomeBrowserView applies GridFocus during resize and adjusts visible Cinema rows by file aspect.
  CardStoryboard packs nine independently addressable samples into one JPEG per size. It
  derives smaller sizes from larger cached atlases. HomeStoryboards retains compatible rasters
  within 64 MiB, reserving space for remaining visible cards before increasing resolution.
  Cover sizes its base atlases independently of the pointer, budgeting for two viewports
  and one temporary skim. Leaving a card releases the extra skim raster. FrameScrubHomeSource
  seeds folder cards from a separate 32 MiB poster cache keyed by path and checked against
  listing date and size. This restores picture geometry while PictureQueue validates the
  original on its normal worker. See the [Cover window check](bench/2026-12-28-home-preview.md#cover-tab-and-pointer-stability).
  CoverLayer and MomentsLayer crop by slot. SceneSignature ranks detail and exposure and
  separates visually different samples on the utility worker. The optional smart poster
  can be overridden by a sample number saved per path. An explicit similarity request scans
  cached posters in the current listing with one utility task and keeps the ten closest matches.
  Navigation, pause and stop cancel outstanding menu work. ThumbnailStore uses the shared
  MediaCatalog with versioned layout
  dimensions, encoding and file identity. Cache hits predecode on the utility worker. The visible set
  replaces pending demand. Hiding Home, occlusion and Pause Thumbnails cancel outstanding work.
  PhotoCard detaches the layer on reuse. WindowKeyRouter forwards Option and Space release to
  PlayerWindowController. A short press opens the sheet on release. A hold shows the selected
  image above Home until release without opening the player. Home-origin sheets use the parked browser order for adjacent videos.
  HomeScreenKit handles duplicate folder names in MissionTabStrip and displays codec and
  overall bitrate from existing FileFacts. The regular double-click follows the same playback
  path as Return. The card menu, Option-click, middle-click, trackpad preview gestures and
  the living-grid command use the same paused open. The open completion arms a one-shot
  request consumed by the first exact index plus picture. Supersession and Home cancel it. Escape from
  this sheet returns to its opening source. Player-initiated sheets retain their existing transport behavior.
  `PlayerWindowController` records the opening tab ID
  for playback return and saves a versioned tab snapshot in the user-state termination flush. At launch or on
  File › Last Session, the previous run's snapshot supplies the tabs to restore. Explicit file opens use the same
  player and take precedence over session restore.
  The playlist panel owns the browsed search result. Folder and page navigation keep the playing item as an anchor.
  The panel hides an unmatched anchor from List and Strip and maps the activated result back to its navigation index.
  Its filter status counts the visible matches against the full folder or page queue. The title uses the full order's
  position. Previous and Next follow matches in a folder and the original order in a page queue.
  The playlist capsule's options menu changes `playlist-view` through the shared `PreferencesStore`.
  Configuration application switches the existing list/strip views and keeps the menu and Settings in sync.
  Showing Home disables the shared slot host; returning to the player restores its presentation. Hidden slots
  neither reveal at the browser's edges nor intercept its scroller, and their saved configuration stays intact.
  The player and Home use the same `ResumeStore` for viewing dates, folder progress and Recent's fallback
  keyframe positions. Folder/Recent listing streams stay open for coalesced metadata updates; new durations update that subscription
  without resetting the browser. Replacing/cancelling the subscription cancels its read; a generation token keeps
  an old termination callback from clearing the new subscriber. Leaving Home cancels pending metadata publication.
  Folder-history side buttons merge AppKit and MouseService events through a separate `MouseButtonRouter` with
  only release-time Back/Forward taps. This retains duplicate/drag/swipe cancellation even when MouseService
  consumes AppKit's copy; Home visibility changes cancel pending taps. Web pages retain their own swipe handling.
  `FolderChangeMonitor` opens an event-only directory descriptor off the main thread and coalesces native directory
  events (including SMB) without polling. It reconciles the descriptor-open race once, stops while Home/window is
  hidden, and reconciles again on return. Folder enumeration and metadata use up to two utility reads so a blocked
  stale read can yield to the selected tab. There is one replaceable pending request, reads for a listing are serial,
  and stale results are discarded. View › Refresh (⌘R) uses the same listing stream.
  Thumbnail workers report failure as well as success. `PictureQueue` finishes failed jobs and suppresses repeated
  attempts until refresh; confirmed damaged versions are marked in shared `UnreadableFiles` and omitted from Home.
  Failure stamps come from the attempted file identity; network/read errors do not mark files damaged. Source
  updates and new filesystem events preserve a user pause of thumbnail generation.
- Plugin page → `PluginPanel` / bridge → core plugin messages/policies/actions → application/player commands.
  Keep external page data separate from trusted application configuration.
  SlotsController separates page descriptors from live WebKit views. Background startup preserves
  catalog and action registration. On-demand startup creates a page on reveal (including a shown
  pinned tab) and retains visited tabs. Switching to disabled detaches pages and their bridge,
  drops catalog registrations and preserves configured tab choices. See PluginStartupBench.
  An open link registers its plugin as a session-only tab choice. It does not reveal a slot, switch tabs,
  or navigate a configured page.
- A configured plugin can register a same-origin HTTP cut catalog. `PluginCatalogSource` owns the listing,
  image and cut requests. File View uses its ordinary collection cards and cancels image work when leaving.
  Registration is scoped to the live configured page. The host checks limits, origins, source open policy and
  file fingerprints before playback. `VirtualCutTimeline` resolves overlaps while retaining authored IDs for
  resume. `VirtualCutLifecycle` owns the window's current cut and bounded resume anchors.
  `Plugins/ExternalCatalogPlugin` owns page registrations and pending catalog opens. Disabling it
  retires the sources and cancels their listing, thumbnail and open requests. A live page can keep
  a descriptor for reactivation. Page replacement or loss of trust removes it. Switching the catalog
  off does not discard the immutable playing snapshot.
  CutEditorRegistration supplies a per-window CutEditing instance on the first editing command.
  Plugins/CutEditorPlugin owns original-file context and revision reloads. CutEditorHost keeps the
  media open, authorization and transport operations in the window. Disabling the editor drops
  handles, cancels revision work and invalidates outstanding editor opens. Catalog removal also
  invalidates the corresponding context. Saved cut playback, Highlights and Replay remain in core.
  This is a built-in Swift plugin. Define FRAMESCRUB_NO_CUT_EDITOR to omit its implementation.
  Export coordination is also lazy and independent of cut editing. See the local-cut lifecycle bench.
  A revised cut reuses a saved source time only when both row ID and source
  fingerprint match. `VirtualCutSession` owns the source-open ticket, deferred scrub and warm reader.
  A replacement or shutdown invalidates the ticket and cancels pending work. Home keeps the pending
  gesture target while suspending its timer. `VirtualCutPlayback` owns seek generations and transitions. The window
  routes the virtual timeline to its existing `PlayerCore`. Core holds the active file's frame and audio
  bounds, and suppresses source resume writes. One upcoming source may be prepared on a utility queue
  when foreground reads are ready. Closing or changing target cancels obsolete preparation. The provider
  owns analysis, shared draft persistence, revisions and previews, outside the player process.
  An open cut is an immutable provider snapshot. The catalog builds and validates its timeline once off the
  main actor. Native playback does not query the provider to seek or to advance.
  File View stays visible until the first target picture has been queued for rendering. Source changes keep the last
  picture and window frame, then apply the new source's fitted geometry with its first frame. Cut failures
  distinguish resolution, file open and first-picture errors. Source opens within a cut do not send the plugin
  an original-scene event; plugin state and seeks use cut seconds until the user opens an original.
  A first target missing on the approximate index can advance to a decodable frame within the same span,
  or retry the requested source time when the exact index arrives. A new target supersedes that retry.
  A cut retains exact indexes for up to four recently used, fingerprinted sources and caps timestamp storage
  at approximately 8 MiB. Reopening a source still verifies the file; an index hit avoids scanning it again.
  The cut filmstrip marks joins in cut time and retains bounded in-range samples across source opens.
  It can reuse the upcoming source's verified byte cache for one representative frame. The active filmstrip
  reader and upcoming preview share a utility read slot, gated by foreground readiness and visibility.
  For a source with a retained exact index, the upcoming preview can also retain one decoded landing frame
  up to 32 MiB. The player seeds its cache only if the live seek resolves to that same frame and timestamp.
  Playback requests at most one cold visible sample per span; further cold detail is filled while paused.
  A source editor can publish unlocked segments to show its ranges and dim the rest of the source timeline.
  A numbered filmstrip marker sends an explicit edit event to the owning catalog page with the authored row ID.
  Original context verifies the source fingerprint and opens at the row's source time. The owning editor can
  publish the selected authored row's bounds separately from the merged guides. The player previews a dragged
  edge on the exact source frame index and emits one commit to that editor on release. The editor owns the draft
  and saves it. On return, the host can read the requested revision from the same catalog and remap the row ID
  and source time onto its timeline.
  An unrelated media open invalidates the context, so a late reply cannot replace that media.
  Live analysis is provider-owned too. A configured page can request the current original file's fingerprint
  on demand. The host reuses the open read cache, reads only the fingerprint blocks on a utility worker, and
  invalidates the open token on source changes. The page matches the fingerprint to the provider's job before
  publishing checked intervals and provisional or refined findings. The timeline renders those snapshots in a
  separate layer. A marker click goes to the page that supplied it. Updating the layer does not change transport
  state or the ordinary segment lock. While a job runs and the video window is visible, the host periodically
  signals the owning page to refresh. The page polls with at most one request in flight. Completion, source
  change or window occlusion stops refresh signals and restores the default WebKit scheduling.
  A continuous gesture keeps one replaceable cross-source seek. Same-source targets and explicit moves execute at
  once; pointer-up flushes a queued seek, and a paused Home retains the target without starting an open.
  Dragging the cut filmstrip keeps its pointer-down projection in cut time. Source-file inertia and its cached
  frame previews stay on the original file timeline, where a cached frame has an unambiguous source index.

## Optional built-in tools

The executable links these Swift implementations at build time. Factories create per-window
instances on demand. Settings → Advanced controls them independently. Web page startup governs
the providers of cut catalogs and their editor. Standalone native tools do not require a web page.

`MarkEditing.swift` and `Plugins/MarkEditingPlugin.swift` own editing commands, mouse and TourBox
drag state and reference images. PlayerCore retains mark data and history. Turning editing off
rolls back an unfinished gesture. Saving clips in that state leaves stored marks unchanged.
`Plugins/StashLibraryPlugin.swift` owns the library WebKit page. Closing the integration cancels
queue steps and pending library opens. Direct scene links and progress use StashSession separately.
`ExperimentalToolsPlugin` dispatches explicitly requested bench and verification modes.

For a reduced build pass `-Xswiftc -DFRAMESCRUB_NO_<SUFFIX>` to SwiftPM for each omitted feature.
Supported suffixes are `CUT_EDITOR`, `EXPORT_TOOLS`, `MARK_EDITING`, `SUBJECT_FOCUS`,
`EXTERNAL_CATALOGS`, `STASH_LIBRARY` and `DIAGNOSTICS`. These flags disable the associated
registrations and hide their switches. Shared media primitives and types referenced by the host
remain linked. DIAGNOSTICS disables report capture and experimental launch routing.
Run `--bench-timeline --bench-navigation-ribbon --verify-built-in-tools --fixture FILE` for
export and mark lifecycle, Debug `--bench-plugin-startup` for web pages and Debug
`--bench-window-lifecycle local-cut DIR FILE1 FILE2` for Focus, catalog and cut playback.
See PlaybackDiagnosticsTests, PlayerCoreTests, ConfigTests, PagesTests and StoreTests.

## Concurrency and cancellation

### Window responsibilities

`WindowKeyRouter` owns the local event monitor and routes help, playback-control focus and key releases.
`PlayerKeyRouting` in Core decides repeat handling, delayed plugin key responses and mutually exclusive
keyboard and TourBox speed holds. The window handles modal precedence, command execution and feedback.
Home keeps its browser toolbar attached during full-screen playback and hides it until Grid returns.
Windowed playback detaches it. While Home is visible, changes to the window’s content layout rectangle
schedule one coalesced toolbar check outside AppKit layout. Returning to playback removes the observation
and a queued check honours the current screen. The debug lifecycle mode `toolbar` verifies on-screen
controls across repeated full-screen file opens and closes, simulated late collapse and detachment,
and the absence of a reserved toolbar row over video.
PlaybackControlsWindow rejects late focus requests from the parked Home subtree. The visible browser
keeps name search once typing starts. Window shortcuts for full screen and window level precede a new search.
Captured primary clicks use VideoClick on release. A frame step from the ball, another pointer command,
capture suspension or focus loss invalidates the pair. Text editing suspends capture. The debug
`--bench-window-lifecycle trackball STATE_DIRECTORY VIDEO` substitutes button capture for a physical device
and exercises the window, browser and player responders.
Closing removes the monitor and ends any active hold. See `PlayerKeyRoutingTests`, `--bench-key-help`
and [integrated lifecycle checks](bench/2026-12-13-window-routing.md).

`SceneNavigation` in Core owns a lazy `SceneSearch` per open file. It coalesces same-direction
presses, delays progress feedback and applies `SceneJumpPolicy` if playback passes a result.
Competing seeks cancel the request and keep verified keyframes. Changes of file or hardware decoder
close the search. Only permanent deletion waits for decoder teardown. The window cancels scrubbing,
applies a confirmed jump and updates the ribbon and feedback. See `SceneNavigationTests`,
`SceneSearchTests`, `SceneJumpPolicyTests` and the opt-in `ScenePressPerformanceTests`.

`WindowBenchState` holds per-window measurement counters and test hooks. The player supplies
probes for private state and actions. Window checks live in the `PlayerWindowController`
extensions `+NavigationBench`, `+VRBench`, `+VirtualCutBench`, `+WebOpenBench` and
`+LifecycleBench`. The latter two are debug-only. The compact playback controls check also
exercises prompt reuse and dismissal through the window's export coordinator.

### Highlights

`ReviewCoordinator` owns the window's idle, visiting and returning phases. One reversible
`HighlightsSession` retains the entry identity, exact index, frame PTS, focus and transport.
`PlayerWindowController+ReviewNavigation` handles pending frame requests, confirmation and transport.
`PlayerWindowController+ReviewBrowsers` mounts the grid, Mosaic and Atlas over the same video area.
The coordinator parks the reusable views on focus loss. A return to a source waits for presentation.
Window scenarios live in `PlayerWindowController+ReviewBench` and `PlayerWindowController+AtlasBench`.

`PreviewWorkQueue` coordinates timeline and review work across windows. Playback retains its own
decoder and signals when cold preview reads should yield and resume. Priority descends from pointer
preview through visible film, visible Grid/Conveyor/Atlas/Mosaic tiles, activity analysis and film
prewarm. One job per owner may wait. Only one admitted job can use a given ReadCache and only one
network preview runs across this queue. Cancellation is cooperative. A slot stays occupied until
the worker returns, even if an underlying read takes longer. Catalog restoration uses a separate slot.
`PreviewProvider` waits out read throttling outside the queue and parks the latest pointer request
until playback is ready. Leaving the pointer target cancels it. FilmstripPreviewLoader withdraws
queued prewarm for visible cells. These views share the player's `PreviewImagePool`.
PlayerCore weakly tracks the current pool. It applies the active memory pressure factor even when
a pool arrives late. Hidden windows release pooled images during pressure. Eviction chooses speculative
images first, then images of the inactive view, then the active view's least recently used images.
A switch between review and timeline can reuse the entire pool without a flush.
See [resource measurements](bench/2026-12-13-resource-management.md).
`GridPreviewDecoder` checks source and rotation, fits
oversize posters on the worker, and collects each moving tile in one sequential decode.
LivingGridView owns the window's motion preference independently of visibility. All schedules the
regular grid. Stills keeps loading missing posters. Hover stops the old tile on pointer exit and
resolves the pointer again after scrolling. Keyboard selection never takes ownership of hover.
The view requests tile sizes in backing pixels and accepts smaller cached images
as placeholders while the worker refines them. The visible page owns decoded CGImage sequences in
memory. A row pan remaps matching time ranges, checks every retained PTS and continues the same
playback phase. LivingGridView clips moving rows in GridViewport. Only a row or page
change starts preview work. Intermediate offsets move the clip and ruler together and keep
at most one viewport of departing stills. A short precise gesture can return to its saved
layout. The settle timer stops on arrival, projection changes, suspension or close. Zoom uses 1.5× viewport steps anchored at the selected time. GridPositionView
draws the full-file ruler and commits a jump on release. The header follows the window's existing
titlebar clearance. Dense stills load in time order after the selected cell. GridPreviewDecoder can
continue to a later target within the same GOP after verifying the previous frame and timestamp.
The view keeps one alternate layout for the current viewport, including moving sequences when
switching from All to dense stills. Changing viewport, closing, losing visibility or receiving memory
pressure discards this alternate. The first ready sequence starts a shared timer. It loops in memory
while All is visible or the pointer is over a Hover tile. Hiding, closing, leaving Hover or switching
to stills stops the timer. Stale deliveries are rejected by generation.
See [contact sheet measurements](bench/2026-12-28-contact-sheet.md).

`SceneAtlas` plans up to sixty exact-index samples. `SceneAtlasView` requests twelve at a time through
`GridPreviewScheduler`. Its worker compares scene signatures against stable representatives and
publishes a snapshot with each accepted frame. Drilling into a group freezes its chronological members.
On closing, both pictures and signatures are released. No persistent similarity index is created.

`HighlightPlan` uses `VirtualCutTimeline` for source and program time. The review reuses the active
`PlayerCore` for all same-source fragments. `VirtualCutPlayback` identifies the latest request, and the window
confirms it through the paused Metal presentation path. Core bounds playback, audio and cache lookahead to
the current fragment plus one upcoming cache region. The previous picture stays on screen during preparation.
Review audio uses rendered-buffer completions to hand the tail of a fragment to the host clock once
the bounded audio feed is drained. This handles a silent tail and sub-frame timestamp rounding at the seam.
Grid and Conveyor share the preview scheduler design. Conveyor keeps one native video surface and loads only
its two adjacent posters. A return to the source uses the exact paused seek path before resuming the clock.
Core and the window suppress temporary resume positions, Recent posters and external viewing progress for
the duration of the visit.

Opening Highlights restores previous activity measurements through `ActivityMapCache` on the utility worker.
The disposable `MediaCatalog` table stores only completed windows keyed by media identity and analysis version.
`ActivityAnalysis` decodes on track activation, explicit expansion or opt-in idle analysis. The latter waits for a
visible paused player, selects one remaining gap at a time and stops on exhaustion, error or cancellation.
Each bounded window compares actual timestamps. A per-window utility slot and shared reader cancellation also cover source
changes on mounted media. `ActivityProjection` preserves visible peaks and measured coverage. Flow takes a
snapshot of the map and returns a plan. Published excerpts stay fixed until the user applies a new draft.

`CameraWorkspace` owns discovery, the active director and the pending return. It uses the shared folder read. One pending discovery waits
alongside folder navigation, and navigation takes priority if it opens a different file. Switch Camera requests
the alternate at the displayed source time on first discovery and reuses the pair on subsequent presses.
Manual landing uses the prepared demuxer with read-ahead off. The worker verifies file identity
and fingerprint on each switch. One inactive exact index (8 MiB combined PTS and keyframe payload)
and one matching picture (up to 32 MiB) can survive a manual switch. A different target can reuse
only the verified index. When no version is known, optional departure fingerprinting uses local
files only. Occlusion, memory pressure and leaving the pair drop the inactive entry.
See [the performance audit](bench/2026-12-13-viewing-performance.md) and
`--bench-highlights 06-director-timing` for cold and repeated changes.
`DirectorSession` verifies file versions and keeps one replaceable preparation. An automatic change can consume
only a ready exact landing at the requested
fragment boundary. The destination uses the normal native open, exact index and a seeded decoded frame. There
is one playback clock and audio output, and a manual choice invalidates the outstanding auto decision. The
entry camera is reverified before restoring its visit. `PlayerWindowController+InstantReplay` plays
a single bounded span ending at the entry time. `DirectorMedia.restore` reopens the entry source
on the camera worker, checks its identity and version and reuses the saved exact index and picture.
Escape cancels preparation or returns to the original. Occlusion suspends an unfinished return. A source change, Home or window close discards pending
work. The optional components allocate workers on demand.

`PlayerWindowController+CameraMosaic` uses that same pair and visit for two rows of synchronized previews.
`CameraMosaicView` keeps a reusable hidden overlay and releases its images, timer and observers on close.
`CameraMosaicLayout` maps the common instant to a covering PTS on each exact index. The latest-only
`CameraMosaicScheduler` owns the temporary alternate open and `CameraMosaicMedia` decoders per viewport.
The two cursors advance by common time and deliver the first pair before decoding the rest of the loop.
Moving the viewport cancels the previous batch. Foreground readiness resumes deferred work.
On selection the director verifies the alternate version and pictured PTS before the controller installs it.
Cancel restores the previous mode and source. See `CameraMosaicTests`, `ActivityMapCacheTests` and the
[window checks](bench/2026-12-12-camera-mosaic.md). See also `PreviewWorkQueueTests`, `SceneAtlasTests`,
`InstantReplayTests`, `DirectorReturnTests` and [review verification](bench/2026-12-13-review.md).

The UI, `AppDelegate`, app icon presentation, `PlayerCore` and its delegate are main-actor owned; isolated teardown closes the player on that actor.
`FolderColors`, `FolderSorts` and `ColorMemory` enforce their existing main-thread contract with `@MainActor`.
The folder write scheduler receives main-actor callbacks; the settings gesture table model is main-actor UI state.
Shared process registries, refusal/log caches, thumbnail
job selection and export accounting use `Mutex`; background export/progress callbacks are `@Sendable`.
Decoded frames publish fully initialized, thereafter read-only pixel buffers; queued audio buffers likewise
relinquish mutation before crossing to the engine queue. Their narrow SDK wrappers document that contract.
CacheFiller runtime state stays under its condition lock; callback/test configuration is fixed before workers start.
Decoding, probing, indexing, thumbnail generation and export have their own workers/queues. Consult each
implementation rather than assuming all Core methods are safe on arbitrary threads. `NetworkPolicy` governs reads; `ReadCache` bounds byte residency.

`LatestOnlyWorker` coalesces replacement work. `MetadataInspectionQueue` has one running probe and one pending
selection, cancels superseded jobs, and suppresses their completion. Open/close must cancel obsolete media work.
Do not add parallel probes or per-frame filesystem operations to the controller.

`FileOpenCoordinator` owns the active request, cancellation token, generation, delayed progress and
metadata warmup. A successful handoff detaches the token without cancelling the adopted reader.
A repeated URL still creates a new token. Web resolution shares the generation. The window owns
destination selection, user feedback and applying prepared media to the player.
`FileOpenPreparation` runs the blocking part per window. Two dispatch workers allow a new open past
one stuck filesystem call. One replaceable request waits for a slot. A displaced request completes once on the main
actor even while its worker is still blocked. The worker retains its slot until it returns and discards any stale
result. Cancellation stops further metadata warmup after a blocked call returns. The coordinator checks the
request token before delivery. A prepared virtual fragment goes directly to playback. Web stream selection
and preparation keep the current playback until a replacement is ready.

Closing the sole player window requests termination through the run loop. Do not enter AppKit's async termination
wait from a main-queue block: the main-actor user-state flush must be able to run and reply to `.terminateLater`.
`FrameScrub --bench-close-window` checks the real launch/close/flush path in a separate process with a watchdog.

## App icon collection

`FrameScrubCore/AppIcon.swift` lists loose user icons and one-level folder packs under the user icon directory;
`FrameScrub/AppIconSwitcher.swift` supplies the grouped choices to SettingsKit’s icon picker and applies the selection.
Pack icons are stored as file paths in the existing `app-icon` setting. Hidden files and duplicate PNG/ICNS
representations of the same name are omitted. Artwork remains user supplied, outside the repository.

## Persistence and integrations

`MediaCatalog` is the disposable SQLite catalog behind media facts and thumbnails; `FileFactsStore` and
`ThumbnailStore` expose those responsibilities. `ResumeStore` separately persists positions, loops, marks, colour,
filter switches, VR and last-viewed times in a bounded JSON store with a shared in-process snapshot and utility writer.
Viewing history is user state, not disposable metadata. Follow identity and modification checks before reusing facts.
`Config`, `PreferencesStore` and input preferences supply settings;
`FrameScrubSettingsStore` adapts them to SettingsKit. The optional Always Show Playback Controls override shares
the player's existing UserDefaults key and refreshes the same control from Settings, the View menu or the timeline.

`PlaybackThumbnailWriter` snapshots the displayed image, geometry and file identity when leaving playback. A serial
utility worker saves one snapshot at a time. Two pending snapshots hold the latest distinct identities, with older
ones dropped under load. Home can show immediately and the existing Recent picture queue updates the card by ID
after the save. Generated Recent thumbnails fill missing entries, and an older in-flight card read cannot replace
the newly published picture. Termination still awaits the separate user-state barrier. See the
[window lifecycle measurements](bench/2026-11-26-window-lifecycle.md).

HomeScreenKit supplies browser, slots and filmstrip UI; SettingsKit supplies settings presentation; InfoPanelKit
supplies panel UI; StashKit supplies server/path/web integration. `StashSession` feeds activity batches to one
main-actor `StashActivityQueue`: it serializes whole batches, coalesces unsent saves for one scene and only accepts
writes when tracking is explicitly enabled. Failed writes return only to their playback visit; details refreshes
advance a separate read generation and cannot discard that visit's retries. Async termination waits for that
same queue, including earlier pending saves when the final sample adds nothing, bounded to one second off-main; the fallback quit hook enqueues without
blocking the main thread. Successful writes refresh the current scene from the server, including writes queued
before that scene was closed and reopened; stale detail reads cannot overwrite the refreshed snapshot.
App pointing input is bridged through MouseService (`PointerInputBridge`). MouseContract supplies logical
controls, wheel modes, semantic haptics, and the negotiated profile snapshot; FrameScrub no longer imports the
hardware driver. See [kit workflow](kits.md).

The player window records monotonic pointer activity before dispatching mouse events to its views.
Button release starts a fresh 1.5-second idle interval. One common-mode timer checks the remaining interval
and the actual window and view under the pointer. Focus, visibility, menu tracking, sheet dismissal and
overlay changes recheck eligibility against the same deadline, including with a stationary pointer.
The window asks AppKit to hide until motion. Wheel scrubbing and Mouse Scrub own their separate balanced hides.

The process-local controller endpoint named `local.framescrub.pointing.v1.<pid>` uses ControlSurfacePort
to accept one-way discrete PointingCommand values from the login session. The active player rejects
commands in text fields, sheets and modal windows. The visible contact sheet releases ball capture.
PlayerWindowController routes discrete seek, frame, pause and speed-hold commands to LivingGridView,
which also counts marked native ring reports. Only volume changes pass to playback while browsing.
The motion toggle uses MotionScrubAxes for right-forward
horizontal movement scaled by video FPS relative to 30 fps. Vertical input is unused. Modifier down/up
suspends motion during desktop gestures. Each roller command seeks one second or steps speed on a 0.05 grid. Escape, focus loss or switching
off resets this mode. The toggle carries a product name for matching a single Game Controller source. Ambiguous or absent
sources fail closed. No serial numbers or high-frequency motion packets cross this endpoint.
Keyboard and auto capture use the same signed fractional travel and FPS scaling, independently of trackpad acceleration. They respect scrub-invert. The pointing command always advances to the right. Tests live in MouseMotionScrubTests.

The optional Mouse Scrub mode uses MouseClient's `PointingMotionCapture` to receive direct, unaccelerated
Game Controller deltas and park the cursor. Device matching and transfer curves belong to that client. The
service sends a source calibration snapshot on connection and when profiles change (contract 1.4), never one
message per motion report. Legacy saved calibration is used only when there is no configured source profile.
The window converts scaled travel to signed fractional frames with MotionScrubAxes. AppKit still receives
original native scroll events. Only a plain scrub binding over video opts into the shared timed-wheel curve
and step metadata in GestureRouter. Older explicit timed frame actions remain supported. Slow steps remain
individual frame commands.
It batches the frame steps before asking the player for a picture. Losing focus, opening or closing a video,
and mouse disconnection release the cursor and drop queued steps. A replacement open and a prepared camera
swap preserve the requested input source. Home, failure, disconnect and explicit exit clear the request.
Auto activation applies on a normal open with no pending request. A successful capture dismisses the playlist.
PlaybackControlsWindow routes captured buttons and tagged ring events before hit testing at the parked cursor.
Left hold scales linear travel. MouseService profiles send percentage deltas and paired speedHoldDown/Up commands. Focus loss and suspension also release the speed hold.
MouseService sends relative shuttle steps between modifierDown and modifierUp. Each command moves one
detent without a timing threshold or acceleration. The 0.02× setting starts at 0.04× to stay within AudioOutput’s range. RingShuttle owns the signed
detent position and snapshots the low-speed step and release preference on the first turn. A secondary click
during shuttle toggles the release choice for this gesture. PlayerCore takes over from any temporary speed hold.
A normal release pauses and resets to forward 1× unless continued playback was chosen. Continuing clears
the temporary shuttle flag without restarting the clock. Neutral and suspension always reset to forward 1×.

The active player window requests external viewing input through MouseClient's ViewingControlClient.
It converts legacy dial inputs into ViewingControlAction; FrameScrub maps those semantic actions to player
commands, with an independent GestureRouter for scroll and fast-scrub bindings. Focus changes and connection
loss cancel held gestures before they can run release actions. Existing `d100h=yes` preferences remain valid.
`d100h-edge-offset` is a percentage (default 10). Set
`d100h-mute-detents=yes` to turn off the dial detents temporarily while the player has focus.

Opt-in `tourbox=yes` enables MouseClient's EditingControllerInput: the existing Console Max/MSP receiver on loopback
TCP 50500, one 32-byte asynchronous read in flight, and one finite hold deadline. The shared EditingControllerBindings
decodes the controller's reports and converts physical gestures to semantic actions. FrameScrub receives actions
and maps only their application meaning to its existing key, mark, filmstrip and colour logic.
Bare Knob uses a continuous bounded quadratic gain above the configurable pulse-rate threshold, with time-based
rise smoothing and immediate deceleration. Knob press toggles the existing `tourbox-accel` preference through
PreferencesStore with OSD feedback; mode changes reset motion without losing the held click/duplicate guard.
Tall+Knob changes volume and Short+Knob changes speed by default. The router swaps these two Knob
assignments when `tourbox-knob-modifiers-swap=yes`. Tall+Top toggles mute and Short+Top calls `PlayerCore.reversePlaybackDirection`,
preserving speed/pause and restarting/refocusing the reverse/forward clock path when playing. There is no coarse
multiplier. Modifier toggles act on each target down while the modifier stays held, consuming release taps.
Reversal, idle and modifiers reset velocity; tied batch timestamps cannot manufacture speed. Top uses
Core's existing temporary speed hold; keyboard and TourBox ownership are exclusive. Top+Tour switches profile and
consumes both taps. C1/C2 navigate on release or adjust per-file colour strength in Viewing; in Editing they set/edit
mark boundaries. `ColorMemory.addStrength(for:)` handles either auto colour or Vibrance with the same bounds,
per-file persistence and independent enable flags. The controller samples one arrival time per batch and routes
commands through existing player actions. Scroll emits timeline points: `SeekBarView.scrollFilm` shares the
horizontal trackpad's local scale and fractional target time, with a one-shot idle completion. Other position input
and TourBox cancellation reset that time to prevent stale jumps. The router applies `tourbox-scroll-invert` when
decoding Scroll pulses, so it also covers Tall+Scroll. Focus loss, Home, file/profile changes, disconnect
and shutdown restore held speed, cancel deadlines and cancel unfinished edge edits.
The bridge rejects extra clients and stops on disable/shutdown; it never polls or claims the USB device. The
separate event preset is generated from a locally supplied vendor Lite template; the keyboard preset remains intact.

The FrameScrub executable links `EverythingSearchUI` in standard and release builds. The Everything Home
source uses HomeScreenKit's page source. The sidebar lists it when Network Everything has saved connection
settings.
The app opens resolved file URLs through its normal window controller. Folder results go to File View.
Separately, the Home sidebar uses the kit's HomeEverything product for Shift-/ folder searches.
The kit owns cancellation, server-side sorting, indexed byte counts and mapping one page against the
local mount table. The controller routes search keys before grid commands. Plain / remains local.
The page owns its search session and suspends requests off-screen. The shared package saves the latest search
and library in the host app’s preferences.

## Change entry points and verification

| Work | Start here | Check |
|---|---|---|
| Seeking/playback/marks | `Sources/FrameScrubCore/PlayerCore.swift`, `ScrubController.swift`, `PlaybackEdges.swift`, `CutMarks.swift` in the same directory | `Tests/FrameScrubCoreTests` |
| Read/decode/network | `Sources/FrameScrubCore/ReadCache.swift`, `VideoDecoder.swift`, `NetworkPolicy.swift` in the same directory | decoder/cache tests and relevant `docs/bench` |
| Media facts/history | `Sources/FrameScrubCore/MediaCatalog.swift`, `ResumeStore.swift`, `FileFactsStore.swift` in the same directory | catalog/facts/resume tests |
| VR viewing | `Sources/FrameScrub/VRPlaybackSession.swift`, `Sources/FrameScrubCore/VRViewing.swift`, `VRContainerMetadata.swift`, `VRProjectionRenderer.swift` | `VRViewingTests`, `VRProjectionTests`, VR capture/export tests and `--bench-timeline --bench-vr-playback --fixture PATH` |
| Inspector | `Sources/FrameScrub/MediaMetadataInspector.swift`, `Sources/FrameScrubCore/MetadataInspectionQueue.swift` | metadata queue tests |
| Settings | `Sources/FrameScrubSettings` | `Tests/FrameScrubSettingsTests`, `FrameScrubBench settings` |
| Highlights | `Sources/FrameScrub/PlayerWindowController+Highlights.swift`, `HighlightsSession.swift`, `LivingGridView.swift`, `ActivityAnalysis.swift`, `ConveyorView.swift`, `DirectorSession.swift` | Highlights Core suites and `--bench-highlights` with a separate app profile |

Run `swift test --jobs 4` with the native dependencies described in [README](../README.md). Use the real-window
benches for navigation/control latency, and compare first visit with return separately. [User reference](reference.md)
describes controls/settings, not internal ownership. No architectural change should silently alter kit pins.

## Keys and Gestures

`PlayerWindowController` presents SettingsKit's `CheatSheetView` over the player window. The controller
routes Escape, Page Up/Down and ⌘F while the help is open. The search field handles typing, and the kit restores
the previous first responder on close. Opening the help ends held player input and suspends precision scrolling
over the picture. `ShortcutHelpContent` formats the same effective input map used for dispatch, including profile
layers and plugin actions available in slots. It shares command labels with Key Bindings and uses the same menu
shortcut list. Fixed video gestures are listed separately. Rebuilding the input map updates the sheet if open.
The auto colour and vibrance strength commands route from the input map through the controller to `ColorMemory`,
which stores each effect's strength for the open file.

## Gesture ownership

`GestureAxisLock` in Core fixes the first intentional scroll axis through momentum; a new non-momentum
begin resets it immediately. Phase-less scrolling re-arms after a 0.25 s gap. Loupe's `ViewerView` filters deltas
before button/folder/pan routing; FrameScrub's `GestureRouter` filters before command routing. Pointer right-drag
zoom and right-button scrolling keep their first owner until release. Button recognition ignores zero deltas;
middle-button scrolling must cross a wheel step (12 precise points or one notched unit) before cancelling a click.
On the standalone video surface, `VideoView` observes indirect touches and the primary trackpad press.
`HeldTrackpadSwipe` claims the press when three fingers are down and recognizes horizontal motion from either
the touch centroid or precise scroll. The first stream to establish the axis owns the press. The controller
dispatches the existing playlist commands, and a change of direction can step back within the same press.
`VideoView` cancels any tentative picture pan when the swipe takes over. Releasing the button ends navigation,
and the recognizer consumes the remaining scroll and momentum. Focus loss, hiding and touch cancellation clear it.
Over the video, optional trackpad scrub momentum keeps only the tail of an owned horizontal scrub. The router
passes native deltas through the existing frame accumulator and seek path. The momentum distance setting scales
only the released movement before frame rounding, preserving the system's deceleration.
State is local to the existing input owners; no polling, new queues or dependencies are introduced.
On the video, `VideoView` recognizes a three-finger double tap from indirect touch events and routes it to the
window's existing full-screen command. Force Click uses AppKit's stage 2 pressure event to toggle the existing
information panel once per press. The view dispatches the ordinary double-click binding on release, after it can
tell which presses became force clicks. Showing Home or losing window focus clears gesture state.
