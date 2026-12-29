# Changelog

## 0.9.0 — 2026-12-29

- Scrub frame by frame with a one-row filmstrip, enlarge the area around the playhead and skim without interrupting playback.
- Find activity in Highlights, revisit recent action with Instant Replay and compare synchronized camera angles in Camera Mosaic.
- Switch embedded audio and text subtitle tracks. Enable volume normalization or Metal deinterlacing when needed.
- Keep frame order when adjacent frames share a timestamp and detect black bars earlier on network video.
- Browse adaptive video covers and contact sheets, pin tabs and return to the same grid position.

## 0.8.0 — 2026-12-03

- Watch stereoscopic VR180 and 360° video in a regular window. Choose the projection and eye, and adjust the view from the transport controls.
- Use the current VR view in previews and exports. FrameScrub remembers the view for local files and catalog items.
- Scrub with horizontal mouse movement and search the playlist. Refined transport, filmstrip and export controls keep playback actions close to the timeline.
- Prepare filmstrip previews sooner and adapt preview work to the speed of mounted volumes.

## 0.7.0 — 2026-11-26

- Browse local files with Everything and run actions on multiple files in File View.
- Play direct HTTP HLS streams and open URLs supplied by a compatible catalog plugin.
- Navigate with a compact filmstrip and see playback feedback above the timeline.
- Find shortcuts with the searchable Keys and Gestures panel and customize TourBox controls.
- Reduce stalls during playback opens and scrubbing by bounding work and preparing thumbnails off the main thread.

## 0.5.0 — 2026-11-10

- Open virtual cuts from plugin catalogs in File View and play ranges from multiple sources on a single timeline.
- Seek across fragments in the filmstrip, inspect their original context and adjust their boundaries with a compatible plugin editor.
- Show analysis progress and detected fragments on the original video's timeline when a plugin supplies them.
- Add optional trackpad scrub momentum with an adjustable distance.
- Improve filmstrip seeking and stabilize the playback clock for 4K video.

## 0.4.2 — 2026-11-09

- Reveal the filmstrip as soon as the pointer enters its area.
- Prepare thumbnails while paused before the filmstrip opens. On network volumes, adapt preparation to thumbnail delivery time.

## 0.4.1 — 2026-11-09

- Seek directly in the filmstrip and preview frames on hover. Keep transport controls clear of the timeline input probe.
- Add optional Apple low-latency super resolution, frame interpolation and temporal noise filtering on supported hardware.
- Add debanding, chroma cleanup, edge cleanup and SDR grain, with filter bypass and split and changed-pixel comparisons.
- Lock trackpad gestures to the intended axis, protect clicks from stray scrolling and use SF Symbols by default.
- Keep half-precision grain textures compatible with Intel.

## 0.3.0 — 2026-11-05

- Add Subject Focus to soften or recolour the background around people, with preset looks and a custom panel.
- Add a media catalog, cache controls, file information and viewing history. File View refreshes automatically, including on SMB.
- Add an opt-in TourBox Lite event mode with linear and accelerated scrubbing and separate Viewing and Editing controls.
- Improve network previews, thumbnail readiness and file navigation.

## 0.2.0 — 2026-10-29

- Add a viewing timeline with a thumbnail filmstrip, adjustable time lens, a linear overview and playback controls.
- Keep thumbnail work bounded and suppress hidden-film redraws; improve preview cancellation and background cache filling.
- Add shared slots and refine playlist cards, compact grids and persistent last-opened markers.
- Improve file navigation, window handover and Logitech integration through MouseService.
- Update shared kits and document timeline controls and measured performance.

## 0.1.0

Initial tagged release.
