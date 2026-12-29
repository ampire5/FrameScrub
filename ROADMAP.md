# Roadmap

FrameScrub is made by one person in their spare time, so there are no dates here — just the order things are likely to happen in. Bugs are always fixed first. **What would make FrameScrub work better for you?** Tell me in a [feature request](https://github.com/ampire5/FrameScrub/issues/new?template=feature_request.yml): what you want to do, how you do it today, and what your collection looks like. Requests and 👍 on existing issues decide what comes next.

## Next

- **Light, dark or system theme everywhere.** The start screen, the playlist panel and the other dark-only windows follow the choice in Settings.
- **External subtitles and saved selections.** Open a separate subtitle file and remember audio and subtitle choices per video.

## Available in 0.9.0

- Switch embedded audio and text subtitles on local files. Enable volume normalization and Metal deinterlacing when needed.
- Review activity in Highlights, revisit a passage with Instant Replay or compare angles in Camera Mosaic.
- Watch VR180 and 360° recordings in a window and carry the current view into exports.
- Skim a one-row filmstrip during playback and use Playhead Focus for a closer look.
- Browse adaptive covers, contact sheets and pinned tabs in the Metal grid.

## Earlier milestones

- Favorite folders in the sidebar and on a dedicated Favorites page, plus tabs and recursive browsing in File View.
- Toggle artifact filters with Forward in the Viewing mouse profile. Hold Forward and scroll to adjust their strength.
- A more visible playhead in the thumbnail filmstrip.

- Viewing timeline with a thumbnail filmstrip, adjustable time lens, linear overview and transport controls.
- FFmpeg bundled with the app; release builds run without a Homebrew FFmpeg installation.
- [Everything search in Home](docs/reference.md#everything-search) appears after a connection is saved in Network Everything. Open matching videos in the player and folders in File View.

- The shared Settings window from [Loupe](https://github.com/ampire5/Loupe) (SettingsKit): search, every setting with its default, Key Bindings, the colour a video or folder sets; and Home, a Photos-style start screen with a sidebar, Recent, folders and Stash.
- Go to a time or frame number (`⌘G`), and back to where you were before a seek (`Shift+Backspace`).
- Previous / next keyframe, and the keyframe lens on the seek bar.
- Hold a key for 2× speed; the frame type (`K`, `I`, `P`, `B`) on every frame step; float on top (`T`).
- The window opens at 1:1 when the video fits and remembers its size and place.

## Planned

- **Logitech, deeper.** More of the mouse's own features and more events worth feeling, mice connected over Bluetooth without a receiver, and more HID++ devices as people test them.
- **A contributing guide**: how to build, test and send a pull request, plus the code layout and conventions.
- **Stash streaming** for scenes whose files aren't reachable over a share: playback straight from Stash over HTTP, with the same read cache.

## Exploring

- **Media-server plugins.** A documented plugin architecture shared with Loupe: a *source* (library, metadata, watched state, resume points, history) and a *transport* (local path, share, HTTP range requests, HLS). The existing Stash integration becomes the first plugin; others — Plex, Jellyfin, Emby, DLNA, plain HLS streams — are open to the community.
- **Real-time neural upscaling** during playback (`VTLowLatencySuperResolutionScaler`), and integer scaling for pixel checks.

## Not planned

- **Developer ID signing and notarization** — not for now. Install with Homebrew (it clears the quarantine flag) or allow the app once in System Settings.
- **macOS before 26.** Intel Macs are built for as long as they get macOS 26; nothing newer runs on them.
- **Bookmarks, chapters.** FrameScrub stays a keyboard-first scrubber.
