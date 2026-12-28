# FrameScrub reference

Every key, gesture and setting. The [README](../README.md) has the overview.

## Controls

Two keyboard layouts: **classic** (default) is the original mpv-style one; **left-hand** keeps everything frequent under the left hand while the right one is on
the mouse or a TourBox (in each pair the left key goes back, the right one forward). Choose in Settings → General → Keyboard layout (`key-layout`); `input.conf` applies on top of either.
The mouse and trackpad work the same in both.

Open **Help → Keys and Gestures** or press the current `show-keys` binding (by default `?`). The panel shows
your active bindings, menu shortcuts and built-in gestures. Type to search by key or action, use Page Up or
Page Down to scroll and press Esc to close.

![Keys and Gestures with the search field filtering for seek commands](images/cheatsheet.webp)

To open a video, find a frame, return after a seek and save a still, follow [Find and save a frame](../README.md#find-and-save-a-frame).

### Mouse and trackpad

| Input | Action |
|---|---|
| Two-finger horizontal swipe (trackpad) | Pause and step frames (faster swipe = bigger steps) |
| ⌃⌥S | Toggle Mouse Scrub. Capture follows video and camera changes and hides the playlist. Horizontal mouse movement steps frames with the pointer hidden. Esc leaves the mode. |
| Y | Switch between paired cameras. |
| Mouse Scrub | Hold left for ¼-speed linear scrubbing. Double-click without scrubbing to show the video in its folder. Right click toggles playback by default. The TB900 remote profile assigns upper left to hold-speed and left + ring to auto color strength. MouseService sets the percentage per step for correction and volume. |
| TB900 with the remote profile | Top row 2 switches cameras. Hold the shuttle button (lower left in the TB900 ring profile) and turn the ring in either direction. Upper right remains the modifier. Each click changes speed by 0.05× up to 1× by default, then 1.25, 1.5, 2, 3, 4, 6, 8×. Release to pause by default. Right-click while moving to switch between pausing and continuing for this release only. The centre always pauses. See Settings → Scrolling → Ring shuttle. |
| ⌃⌥⇧S | Toggle Mouse Scrub on file open. Settings → Scrolling has the sensitivity and auto-activation switch. |
| Playback → Mouse Scrub Sensitivity | Pick a multiplier or use Custom to enter an exact value in Settings → Scrolling. |
| … with Shift (trackpad) | Fast frame scrubbing (×`scrub-fast-multiplier`) |
| Hold the trackpad click over the video with one finger and swipe sideways with two others | Swipe left for the next video, right for the previous. Reverse direction while holding the click to step back. |
| Wheel (vertical) | Pause and step frames (`scrub`) |
| Hold right mouse button + wheel or scroll | Fast frame scrubbing (`MBTN_RIGHT+` bindings) |
| Side wheel (`WHEEL_LEFT` / `WHEEL_RIGHT`) | Seek ∓10 s |
| Hold right mouse button + side wheel | Playback speed down / up (`step-speed`: only changes the speed, never starts or reverses playback) |
| Shift+side wheel, Shift+⌥+side wheel | Step frames, fast (what Shift turns a plain mouse's wheel into) |
| Trackpad vertical swipe, ⌥+wheel | Volume |
| Pinch | Zoom about the fingers; halts at Fill (black bars gone) and 100 %, stretches past the limits and springs back. Never smaller than Fit |
| ⌘+scroll, ⌘= / ⌘− | Zoom in / out (√√2 a step; about the pointer for ⌘+scroll), animated; ⌘0 back to Fit |
| Two-finger double tap (Smart zoom) | Fit ↔ 100 % at the fingers (twice Fit where 100 % is not much larger) |
| Three-finger double tap over the video | Enter or leave full screen |
| Force Click over the video (Force Touch trackpad) | Show or hide video information |
| Drag on a zoomed picture | Pan: the picture follows the cursor, glides on after release, rubber band at the edges (otherwise a drag moves the window) |
| Right-button drag up / down | Zoom in / out about the press point (a right click without moving stays play / pause) |
| Right click | Play / pause (acts on release, and not after a scroll or a zoom) |
| Double click | Show the video in its folder (Home's Folders, the video selected; as ↩ and ⌘↑) |
| Middle click | Full screen |
| Side button Forward (Viewing profile) | Artifact filters on / off |
| Hold Forward + wheel (Viewing profile) | Artifact filter strength ±5 percentage points |
| Logitech MX Master 4: panel tap / hold | Auto colour on / off / vibrance on / off (this file) |
| … panel + wheel | Auto colour strength ±0.05 (this file) |
| … gesture button tap / hold | Save a frame / save the clips |
| … gesture button + wheel | Volume ±2 |
| … Back tap / hold | Cut mark: start here (`mark-in`) / snap the marked piece to its keyframes (`mark-snap`) |
| … Forward tap / hold | Cut mark: end here (`mark-out`) / delete the mark under the position (`mark-delete`) |
| … Back or Forward held + wheel | Drag the start / end of the piece under the position, live |

The Logitech rows need an MX Master and are described below. If macOS uses a three-finger tap for Look Up, choose
another option for Look Up & Data Detectors in System Settings → Trackpad.

**Trackpad Scrub Momentum** (Settings → Scrolling) lets an unmodified horizontal two-finger swipe over the video
keep stepping frames after you lift your fingers, using macOS trackpad momentum. It is off by default.
**Momentum Distance** scales the movement after release from 0.5× to 2×. The default is 1×.

### Left-hand layout (`key-layout=left-hand`)

What each action does in detail is in the classic table below.

| Keys | Action | Also (right half) |
|---|---|---|
| `Space` | Play / pause | |
| `a` `s` `d` | Shuttle: back / stop / forward. Each press the same way goes faster (1, 2, 4, 8×); the other way starts at 1×. `Space` after it plays on at 1× the last way | `j` `k` `l` |
| `q` / `e` | One frame back / forward | `,` `.` |
| `⇧q` / `⇧e` | Previous / next keyframe | `⌥←` `⌥→`, `Ctrl+←` `Ctrl+→` |
| Hold `w` | Play at `hold-speed` while held | hold `/` |
| `z` / `c` | Seek ∓5 s | `←` `→` |
| `⇧z` / `⇧c` | Seek ∓60 s | `↓` `↑` |
| `⌥z` / `⌥c` | Exact seek ∓1 s | `Shift+←` `Shift+→` |
| `⌥⇧z` / `⌥⇧c` | Start of this (or the previous) scene / next scene | `Shift+↓` `Shift+↑` |
| `x` | Back to where the last seek started | `Shift+Backspace` |
| `g` | Go to a time or frame | ⌘G |
| `f` / `⇧f` | A-B range: start, end, clear / at B: loop, pause, or back and forth | |
| `r` / `t` | Mark in / mark out | |
| `⇧r` / `⇧t` | Previous / next mark edge | |
| `⌥r` | Mark start to the nearest keyframe | |
| `⌥f` | Add the A-B loop as a mark | |
| `⇧x` / `⌥x` | Delete the mark here / all marks (⌘Z undoes) | |
| `⇧b` | Play only the marks | |
| `b` | Save the marks as clips | |
| `v` / `⇧v` | Save frame / export the A-B range | |
| ⌘C / ⇧⌘O | Copy frame / show saved frames | |
| `1` / `2` | Previous / next video in the folder | PgUp / PgDn, `<` / `>` |
| `3` / `4` / `5` | Speed −/+ `speed-step`, reset | `[` `]` `Backspace` |
| `Tab` / F9 / ⌘F | Playlist panel / folder order / filter | F8 |
| `` ` `` | Full screen (Esc leaves it) | middle click |
| ↩ / ⌘↑ | Show the video in its folder | double click |
| ⌘T | Float on top | |
| `⌥a` / `⌥v` / `⌥⇧v` | Aspect / vibrance / auto colour (this file; saving for the folder or as default: Playback > Colour) | |
| `u` / `U` | Apple LL super resolution on / off / cycle factor | |
| `9` `0` `m` | Volume down, up, mute | |
| `⌥m` | Scrub audio on / off: in pause a step plays a short piece of sound, scrubbing plays it like tape — pitch follows the speed, backward is reversed (`scrub-audio`) | |
| `⇧⌥m` | Scrub pitch: tape (follows the speed) / natural (the sound's own pitch from 0.5× up, reversed backward) (`scrub-audio-pitch`) | |
| `i` / `o` / `?` | Stats panel / progress / these keys | |
| ⌘⌫ / ⌘Q | Move the video to the Trash / quit | |
| ⌘W | Close the video: back to Recent or Stash (no video: close the window) | |

**Playing backward** (the shuttle's back key): no sound; the frames come from the frame cache, decoded in chunks from
their keyframes below the playhead, so everything stays within `cache-size`. When a speed asks for more frames than the
decoder manages (often −4× and −8× on 4K), the speed is kept and frames are skipped — only reference frames, or only
keyframes; stats (`i`) show `shown N fps` and which. Playing backward stops at the first frame; the A-B loop, its
modes and Play Marks Only work mirrored.

### Classic layout (default)

| Input | Action |
|---|---|
| `,` / `.` | One frame back / forward (the message shows the frame type: `K` keyframe, else `I` / `P` / `B`) |
| `Space`, `p` | Play / pause (right click acts on release, and not after a scroll) |
| ⌘1 ⌘2 ⌘3 ⌘4 | Window 50 % / 100 % / 200 % / fit to screen (a file opens at 100 % when that fits the screen, else at 85 % of it; the window keeps its place across files, and its size and place across launches) |
| ⌘C | Copy the frame to the clipboard (size follows `save-scale`); in a text field it copies the text |
| ⇧⌘O | Show the saved frames in Finder (also: click the "Saved: …" message) |
| F8 | Playlist panel (a click on a row opens that file) |
| ⌘F | Filter the playlist by name (part of the name, any case). In List and Strip, ↑ / ↓ browse matches while the current video keeps playing. Return opens the highlighted result. Esc clears the query and returns focus to the player. The panel shows the match count and a **Clear** button while the filter is active. The title keeps the full playlist position. Previous and Next follow the matches in folders and the original order in page queues. |
| F9 | Folder order: name → newest first → largest first (also the menu at the top of the playlist; saved as `playlist-sort`) |
| ⌘⌫ | Move the video to the Trash and open the next one. On a volume without a Trash (most SMB shares) it asks first, then deletes for good |
| ↩, ⌘↑, double click | Show the video in its folder: Home's Folders on it, the video selected, wherever it was opened from (`show-in-folder`; also File › Show in Folder). ⌘[ / Esc come back to it, and from then on Back goes to that folder |
| ⌘W | Close the video and go back to where it was opened from — Home's Recent or Stash (`close-file`; also the ‹ Recent / ‹ Stash button in the top left corner). With no video open it closes the window |
| ⌘, | Settings |
| `←` `→` / `↑` `↓` | Seek ∓5 s / ±60 s (keyframes when `seek-mode=keyframe`) |
| `Shift+←` `Shift+→` | Exact seek ∓1 s |
| `⌥←` `⌥→` (also `Ctrl+←` `Ctrl+→`) | Previous / next keyframe (`Ctrl+arrows` reach the player only when macOS's "Move left/right a space" shortcuts are turned off) |
| ⌘G | Go to a time or frame: `1:23`, `1:02:03.5`, `83.4` (seconds) or `f1234` / `#1234` (frame, numbered from 0 as in the OSD); Enter jumps exactly, Esc closes. Shift+Backspace comes back |
| Shift+↑ / Shift+↓ | Next scene / start of this scene (again within 1 s: the previous one). Keyframes are compared, then the frames between them, so the jump lands on the first frame of the new scene; presses during a search add up; Shift+Backspace comes back |
| `Shift+Backspace` | Back to where the last seek started (seeks less than a second apart count as one); again to undo that. Frame steps are not seeks |
| `<` / `>`, PgUp / PgDn | Previous / next video in the folder |
| `[` `]` `Backspace` | Speed −/+ `speed-step` (0.25 by default: 1 → 1.25 → 1.5, never below one step), reset to 1× (also Playback → Normal Speed). The speed stays for the next video opened in the window and is shown when that video opens (`keep-speed`) |
| Hold `/` | Play at `hold-speed` (2× by default) while held, also from pause; on release the speed and pause come back |
| `9` `0` `m` | Volume down, up, mute |
| `⌥m` | Scrub audio on / off: in pause a step plays a short piece of sound, scrubbing plays it like tape — pitch follows the speed, backward is reversed (`scrub-audio`) |
| `⇧⌥m` | Scrub pitch: tape (follows the speed) / natural (the sound's own pitch from 0.5× up, reversed backward) (`scrub-audio-pitch`) |
| `l` | Set range start, then end, then clear (loops playback). While A is set, the frame line counts from it (`A+37 f (1.23 s)`); setting B shows the range's length |
| `L` | At B: loop back to A, pause on B (playing on from B starts at A again), or back and forth (turns around at B and at A). Backward the same mirrored. Also Playback > At B; saved as `ab-loop` |
| `⌥l` | Segments: lock playback to the segment under the position / unlock (`⇧⌥f` in left-hand) |
| `Ctrl+j` `Ctrl+k` `Ctrl+l` | Shuttle: back / stop / forward (see the left-hand table) |
| `s` | Save current frame (the picture flashes faintly, as it does for ⌘C) |
| `S` | Export A–B frames. If a point is missing, use Set Start or Set End beside the timeline. Review the range, file count, format and destination before exporting. Press `S` again or `Esc` to cancel a running export. |
| `I` / `O` | Cut marks: mark in / mark out. `I` opens a mark here (or moves the start of the mark you are in or the open one), `O` closes it here (or moves the end of the mark you are in, or of the nearest one to the left). Marks are green on the seek bar, kept with the file's position, and never touch the A-B loop |
| `{` / `}` | Previous / next mark edge |
| `k` | Move the start of the mark here to the nearest keyframe, so its clip has no lead-in |
| `M` / `x` / `X` | Add the A-B loop as a mark / delete the mark here (or the open one) / delete all marks |
| `P` | Play only the marks: playback jumps over the rest and pauses after the last mark |
| ⌘Z / ⇧⌘Z | Undo / redo mark changes (also the clearing by ⌘⇧C) |
| ⌘⇧C | Save the marks as video clips without re-encoding: separate files, joined into one, or everything except the marked (a sheet asks when there are several marks; `clip-mode`, `clip-confirm`). In the sheet, click a mode or use 1–3 or ↑/↓ to select it. Save or Return writes the clips. The sheet updates as soon as indexing finishes. Each clip starts on the keyframe at or before its mark; clips are written one at a time in the background, and the marks are cleared |
| `f` | Full screen |
| `v` | Vibrance on / off for this file: livelier dull colours, saturated colours and skin tones nearly untouched (also Playback > Colour; strength `vibrance`; see [Colour memory](#colour-memory)) |
| `c` | Auto colour (tone curve, shadows and highlights, vibrance; strength and parts in `auto-color-strength` / `auto-color-filters`): analysed again after every scene cut and applied only to scenes it changes by at least `auto-color-threshold`; again to turn it off (press twice to recompute). Remembered for this file (see [Colour memory](#colour-memory)). SDR only |
| ⇧C / ⇧V | Save the auto colour (`auto-color`, `auto-color-strength`) / vibrance (`vibrance-on`, `vibrance`) in effect as the default in `framescrub.conf`; the picture does not change |
| ⌥C / ⌥V | Save the auto colour / vibrance in effect for the file's folder and its subfolders; the picture does not change |
| `a` | Aspect: auto (the file's pixel aspect, black bars found on keyframes across the file and cut off) → no crop → 16:9 → 4:3 → 2.35:1 → square pixels. The window keeps its height and changes width; saved and copied frames and the seek-bar previews look like the screen, and auto colour analyses the picture without the bars. Every file starts at auto |
| `T` | Keep the window above other apps (also View > Float on Top; saved as `ontop`) |
| `o` / `i` | Show progress / toggle the stats panel (also View > Show Stats): File, Stash (for a file from Stash), Video, Audio, Playback, Picture and Diagnostics — codecs with profile and level, bit rates, container, decoder, cache… Drag a section's header to reorder, its triangle collapses it; drag the panel to move it (it keeps the nearest corner), its edges to resize it; a double click on a section title (or Reset Position) puts it back top right at its default size. Values can be selected and copied (⌘C; with nothing selected ⌘C copies the frame, and other keys still go to the player); the right-click menu has Copy All, Reset Section Order and Reset Position. Place, size, order, collapsed sections and whether it is open are remembered; it shows only while a video is open |
| `?` | Open Keys and Gestures with the active bindings and search. Esc closes the panel |
| `q` | Quit |

Rebind keys in `~/.config/framescrub/input.conf` using mpv syntax (`KEY command`), e.g.
`Ctrl+e export-range` or `s ignore`. In both config files `#` starts a comment only at the
start of a line or after whitespace.

A page's actions can be bound too: `Alt+9 plugin-action mark` runs the plugin page's action `mark`; the key help (`?`)
lists the actions a page declares under "Plugin".

Menu items own their ⌘ keys: ⌘1–⌘4, ⌘C, ⌘F, ⌘⌫, ⇧⌘O and ⌘, cannot be rebound in `input.conf`. The Playlist item in
the menu has no key of its own; `F8` comes from the default `input.conf`.

Scrolls and pinches are bound like keys, with separate names for trackpad and mouse:
`TRACKPAD_LEFT/RIGHT/UP/DOWN`, `WHEEL_UP/DOWN/LEFT/RIGHT`, `PINCH_IN/OUT`, with `Shift+ Alt+ Meta+ Ctrl+`.
Actions: `scrub`, `scrub fast`, `scrub invert`, `seek N [exact|keyframes]`, `add volume N`, `zoom N`,
`multiply speed N`, `step-speed up/down`, `playlist-prev`, `playlist-next`, `ignore`. Example: `TRACKPAD_UP seek 5` /
`TRACKPAD_DOWN seek -5` makes vertical swipes seek instead of changing volume. A regular wheel fires a command once
per notch.
In Settings › Mouse & Trackpad, the profile shows the current Back and Forward press actions, including
custom bindings. Select Zoom in a gesture’s action menu to restore continuous pinch zoom or set a
scroll zoom step in stops (one stop doubles the scale).

`MBTN_RIGHT+` holds the right mouse button: by default `MBTN_RIGHT+WHEEL_…` and `MBTN_RIGHT+TRACKPAD_…` are
`scrub fast`. The middle button is `MBTN_MID`: by default a click is `cycle fullscreen` (`MBTN_LEFT_DBL` is `show-in-folder`), and the
wheel turned while the wheel is held down (`MBTN_MID+WHEEL_UP` / `_DOWN`) is `add volume 5` / `-5`; with that chord
bound, the click acts on the release, and not at all after a scroll. A button with a `_DBL` binding runs its single
action only after the double-click interval. The right button released after it served as a modifier does not play /
pause. Example:

```
MBTN_RIGHT+WHEEL_LEFT   step-speed down
MBTN_RIGHT+WHEEL_RIGHT  step-speed up
MBTN_MID                cycle ontop
MBTN_FORWARD_DBL        ab-loop
MBTN_RIGHT+MBTN_MID     set speed 1.0
```

Utilities that act on the right button (BetterTouchTool's "Right Click + …" triggers and the like) hold its press
back to tell a click from a chord, and FrameScrub then sees the button only some of the time: turn them off for
FrameScrub.

#### Logitech mouse

An MX Master 4 (any Logitech mouse that speaks HID++ through its receiver) gets more than the system gives: FrameScrub
talks to it through the sibling package `../LogiHIDPP`, only while FrameScrub is the active app, and hands every
button back when it goes to the background or quits. Without such a mouse nothing below happens and everything else works
as before.

Buttons you can bind in `input.conf`: `MX_PANEL` (the haptic panel under the thumb), `MX_GESTURE` (the button above it),
`MX_SHIFT` (the button behind the wheel; unbound by default: binding it diverts its control `0x00C4`, and while
FrameScrub is in front that button then no longer toggles the SmartShift ratchet), plus `MBTN_BACK`, `MBTN_FORWARD` and
`MBTN_MID`. Each has four kinds of press:

| Name | Press |
|---|---|
| `MX_PANEL` | tap (acts on release when the button also has a `_LONG` line or wheel chords) |
| `MX_PANEL_DBL` | double tap (the single tap waits out the double-click interval) |
| `MX_PANEL_LONG` | held for `mouse-long-press` (400 ms). A button that also has wheel chords acts on release, and plays `haptic-long-armed` at the threshold |
| `MX_PANEL+WHEEL_UP` | wheel turned while the button is held (`MX_GESTURE+`, `MBTN_BACK+`, `MBTN_FORWARD+`, `MBTN_MID+` too) |

A wheel turn with a button held cancels its tap and long press; moving the pointer 8 pt or more with a button down
makes it a drag, not a press (so Mac Mouse Fix drags and a trembling hand do nothing). The movement counts wherever the
pointer is, over a slot or another app's window, and when another app freezes it (Mac Mouse Fix's "lock pointer during
drag"). Back and forward are clicks: their tap acts on the release even when nothing else is bound to them, so a drag
with one (Mac Mouse Fix switching the Space) never runs its binding. The defaults:

```
MX_PANEL                    toggle-auto-color
MX_PANEL_LONG               toggle-vibrance
MX_PANEL+WHEEL_UP / _DOWN   add auto-color-strength 0.05 / -0.05
MX_GESTURE                  screenshot
MX_GESTURE_LONG             save-clip
MX_GESTURE+WHEEL_UP / _DOWN add volume 2 / -2
MBTN_BACK                   mark-in
MBTN_BACK_LONG              mark-snap
MBTN_BACK+WHEEL_UP / _DOWN  scrub-edge start
MBTN_FORWARD                mark-out
MBTN_FORWARD_LONG           mark-delete
MBTN_FORWARD+WHEEL_UP/_DOWN scrub-edge end
MBTN_MID                    cycle fullscreen
MBTN_MID+WHEEL_UP / _DOWN   add volume 5 / -5
```

`add auto-color-strength ±d` and `add vibrance ±d` adjust the open file's effect strength (0…1) independently of
whether the effect is enabled. Both keyboard layouts use ⌥− / ⌥= for auto colour and ⌃− / ⌃= for vibrance.
Each press changes the strength by 0.05. Reassign either key or change its signed step in **Settings → Key Bindings**.

`scrub-edge start|end` is the live edge drag: hold Back (or Forward) and turn the wheel, and the start
(end) of the cut mark under the position follows the video frame by frame — with the usual scrub sensitivity, Precision
Scroll and acceleration. The edge stops against the other end of its mark and against the neighbouring mark, and ticks
on keyframes (the real start of a future clip). Releasing the button commits the move as one ⌘Z step; leaving the app,
losing focus or Esc puts the edge back. With no mark under the position the drag just scrubs and the release is a plain
`mark-in` / `mark-out` on the frame it ended on. The side wheel under the thumb is not taken from the system: it arrives
as `WHEEL_LEFT` / `WHEEL_RIGHT`, one event a notch.

**Haptics.** The MX Master 4's panel clicks on events of the player. Each event has its own key (a Logitech pattern name
in any case with `_` or space for `-`, a number such as `0x1b`, or `none`; add ` strong` to play it at
`haptic-strong-strength`); `mouse-haptics=no` silences all. The mouse buzzes for keyboard and mouse actions only, not for
the trackpad or menu items.

| Key | Default | When |
|---|---|---|
| `haptic-step` | whisper-collision | a step of speed, volume or auto colour strength; a ±10 s jump from the mouse (side wheel or a button; a key's seek is silent) |
| `haptic-detent` | damp-collision | speed at or through 1×; strength at or through 25 / 50 / 75 % |
| `haptic-limit` | sharp-collision | a control hits its end; an edge drag stops against its limit |
| `haptic-long-armed` | damp-state-change | the long-press threshold of a button that also has wheel chords |
| `haptic-toggle` | sharp-state-change | a `toggle-*` / `cycle-*` switched something |
| `haptic-end` | sharp-collision strong | the first / last frame, the end of the playlist (once per push) |
| `haptic-keyframe` | whisper-collision | a plain wheel scrub or an edge drag passed a keyframe |
| `haptic-mark` | subtle-collision | a plain wheel scrub passed the edge of a mark or an A / B point |
| `haptic-done` | completed | a frame or clip is written to disk |
| `haptic-error` | angry-alert | a command refused (no mark before / after, no exact index) or a write failed |

The mouse reaches FrameScrub through MouseService, which must be running; without it the mouse works as an ordinary
one. The mouse's own settings, the normal haptic strength and how hard the panel must be pressed, are MouseService's
(its Settings…); `haptic-strength` and `mx-panel-force` in this file are ignored with a warning. Pressing and releasing
a button never buzzes by itself. Settings → Mouse & Trackpad has the toggle, a pattern per event, the strong strength
and the side buttons.

**Back / forward and Mac Mouse Fix.** `mx-side-buttons=watch` (default) listens to the buttons over HID++ without taking
them from the system, so Mac Mouse Fix keeps its own Back / Forward actions (a swipe with Back held, say) and FrameScrub
still sees every tap; presses that the system reports as well (within 100 ms) are counted once, and a press while the
pointer is not over a FrameScrub window is ignored. `take` diverts the buttons while FrameScrub is in front, so they are
FrameScrub's alone. `system` reads AppKit's events only (no HID++ for those two buttons: with Mac Mouse Fix running,
FrameScrub sees nothing). On Home back / forward run no binding: they go back and forward in Home's history, over the
Stash page in its own (with `take` too).

**Precision Scroll.** Logitech mice with a high-resolution wheel and SmartShift get free spin and Precision Scroll in
FrameScrub only, as one choice: with `wheel-precision=yes` (Settings → Scrolling → Logitech wheel) FrameScrub follows
the wheel mode you pick while its window is in front. Free spin goes with Precision Scroll, the ratchet without it, and
the SmartShift button switches between them (the OSD says `Free spin · Precision Scroll` or `Ratchet`). The choice is
remembered between launches and starts as free spin; Settings has the same picker. The zones: the player window with a
file open (no sheet) sets the mode, the video in it adds Precision Scroll on free spin; over the seek bar and playlist
the wheel is free spin or ratchet without Precision Scroll. On Home, in other apps and after quit the mouse
has its own mode back (a quit gives it back at once, so a mode you pick later in another app is kept at the next
launch), and after a crash the next launch gives it back. Binding `MX_SHIFT` in `input.conf` diverts the
SmartShift button, so the mouse no longer switches by itself: the button is yours then. `wheel-precision=no` turns both
off, the mode and Precision Scroll.
A notch of Precision Scroll sends about 6 wheel events: `scrub` moves `wheel-precision-frames` a notch (6 by default, a frame per event,
so a light touch moves one frame; 3 moves a frame every second event, 1 a frame a notch, 0.5 a frame every two notches).
With `wheel-precision-mode=fps` a notch instead covers `wheel-precision-time` of video at the file's frame rate (100 ms:
2.4 frames at 24 fps, 3 at 30, 6 at 60) — still a scrub through every frame, so never more than 6 frames a notch.
Settings has the mode and a slider; `scrub fast` and the other wheel commands keep their speed per notch. Only the vertical wheel has the mode.
If LinearMouse (or Logi Options+) turns the high-resolution wheel on for the whole system, FrameScrub leaves it on.

**If the mouse stays strange after a crash.** The next launch gives back what a crashed FrameScrub held, the wheel mode too, and turns
Precision Scroll off again. To do it by hand:

```
cd ../LogiHIDPP && swift run logi-probe release     # un-divert every control
cd ../LogiHIDPP && swift run logi-probe hires off   # high-resolution wheel off
cd ../LogiHIDPP && swift run logi-probe smartshift free   # or ratchet: the wheel mode (a SmartShift press too)
swift run logi-probe list                                # shows what is diverted (nothing after a clean quit)
```

`logi-probe release` does not touch the wheel mode: a press of the SmartShift button or `logi-probe smartshift
free|ratchet` sets it by hand.

Play, pause, speed and volume feedback appears briefly in a badge centered above the timeline. Repeated changes
update the value in place. Backward and forward jumps flash their buttons when the transport controls are visible.
With the controls and navigation filmstrip hidden, the jumps use opposite sides of the video. Frame steps show the
frame line in the top-left corner. The OSD and the stats panel sit on Liquid Glass.
Scroll vertically over the speaker or its chevron to adjust volume. The chevron still opens the slider on click.

### Menus and windows

- The **Playback** menu lists frame and keyframe steps, speed, the A-B range, saving, the previous/next video and
  **Colour** (auto colour and vibrance for the file, saving them for the folder or as default, resetting the file's
  or the folder's own colour).
  Menu items show the key bound to them in `input.conf` next to the title; those keys stay `input.conf`
  bindings (the menu does not take them), so rebinding a key changes the hint.
- The title shows the file's place in its folder (`name.mp4 — 12 / 48`), and opening a file flashes the same in
  the OSD; a file from Stash shows `Title — Studio · date` instead (no folder position). The title's file icon
  works as in other apps: ⌘-click shows the path, dragging it moves the file.
- A file that cannot be opened leaves its reason on screen (missing, no permission, network drive not responding,
  read error, not a video or damaged, no video track) with the technical message underneath; Return tries again
  (handy once a sleeping NAS wakes up), PgUp / PgDn go on to the neighbours.
- Moving the pointer shows the playback controls. They stay visible on pause in a window and hide during playback
  when the pointer leaves them. Fullscreen also hides them on pause. Press Tab on the video to show and focus the
  controls, then use Tab or Shift-Tab to navigate and Escape to return focus to the video. To keep the controls up
  in either mode, choose **View → Always Show Playback Controls**.
- The seek bar shows cut marks in green, with the lead-in each clip gets from the keyframe before its mark in a
  fainter green, and an open mark from its start to the playhead.
- The filmstrip's icons select **Playhead Focus**, **Fixed Intervals**, or **Full Duration**. Hover an icon to see its name.
  In a narrow window, **Timeline** opens a menu with the same modes, Filmstrip Settings and Pin Filmstrip.
  Playhead Focus keeps one fixed set of samples across the file: a compact magnified region follows the playhead,
  leaving distant geometry and pictures untouched. Full Duration uses the same samples without magnification.
  Fixed Intervals keeps samples on an absolute time grid: the pictures move continuously through a fixed central lens,
  and only newly entering samples need images. Playback never changes an existing cell's sampled time.
  The view choice is remembered and does not seek or pause. The overview remains a direct whole-file seek control.
  Dragging captures the input projection while the displayed film continues through its lens; release causes no
  recentering/resampling jump.
  The overview follows `seek-mode`; clicking a film cell selects its displayed time precisely. Small pointer jitter
  remains a click; dragging starts after 6 pt. Scrolling the overview steps the hover preview's keyframes.
  A film click seeks immediately while the presentation coasts for 80–160 ms at the default setting.
  In paused Playhead Focus, the playhead moves to the clicked frame within the existing view.
  The lens follows the playhead again as playback resumes or the position changes through another control.
  Uncheck Inertial Filmstrip Motion in the Filmstrip sliders panel or context menu to turn it off.
  macOS Reduce Motion also skips the effect.
  Drag the film to scrub directly. A fast release can coast through ready frames for up to 220 ms by default.
  A horizontal two-finger scroll follows the trackpad's momentum while the requested frames are ready.
  Grab the moving strip to stop on its current frame, or release slowly to stay on the selected frame.
  Pulling past a file edge stretches the strip slightly while the picture holds at the edge.
  Crossing a mark while dragging gives a tick on supported haptic mice.
  Drag a green handle at the bottom of the filmstrip to move that edit boundary. The video follows the
  edited frame, and an Original inset appears when the starting frame is cached. Release to commit one undo
  step, or press Esc to restore the original boundary.
  Slow dragging gives finer control, including in Full Duration view, and briefly catches on nearby editing marks.
  Keep dragging to pass the mark, or reverse to leave it immediately. Hold Option while dragging for direct
  movement without the precision curve or mark catch.
  Enable Show Frames During Filmstrip Seeks in the Filmstrip sliders panel to preview a paused jump when the
  destination is ready. Transition duration (100–300 ms, default 180 ms) sets the preview budget and scales
  the strip animation. Light, Balanced and Smooth cap preview density at 30, 60 and 120 fps respectively.
  Jumps of up to 240 frames can use any ready video frames in between, and other jumps can show cached
  filmstrip thumbnails. A preview needs at least two intermediate pictures.
  When the budget and cache allow it, the preview keeps consecutive frames immediately before the destination.
  The player lowers the number of preview pictures when rendering is busy or the display refreshes more slowly.
  Clicking again, dragging, or issuing an editing command ends the preview.
  Thumbnails keep the picture's proportions, rotation and current aspect/crop. Hovering highlights a cell and
  enlarges its cached picture over the film without changing its height or reading the file again.
  With VoiceOver on, playback controls stay visible. The timeline slider reports the current position
  and accepts adjustments in seconds on both regular videos and virtual cuts.
  The sliders button beside the three view icons opens a live dropdown directly from the film; Right-click ›
  Filmstrip Settings… opens the same panel. Filmstrip height (36–96 pt, default 48 pt) resizes the strip live and
  is remembered; hiding and pinning remain separate controls. Magnification (1–3.8×), lens area (8–75%) and outside density (0.5–8×)
  are independent. Magnification/area change only geometry, reusing the existing images and sample times.
  Thumbnail crop (0–100%) blends between full-picture fit and horizontal centre crop without changing density.
  Seconds per thumbnail (0.1–30 s) applies only to Fixed Intervals. Lens controls are inactive in the unmagnified Full Duration
  view. Reset restores height 48 pt, magnification/density 2.75×, area 30%, crop 70%, step 1 s.
  Values are remembered; changing them does not seek. Option-scroll adjusts outside density in whole-file modes,
  or the time step in Fixed Intervals. Missing pictures can fill while the dropdown stays open; gestures/foreground still win.
  Hover always shows the complete picture. Zero crop keeps full-picture cells.
  Enlarged hover pictures stay clear of the playback/view controls; edge previews reduce their footprint when
  necessary. Transport and view buttons stay above pictures and receive clicks first. Moving directly into a
  capsule dismisses the hover and keeps the film revealed, without leaving and re-entering the timeline.
  Narrow cells omit timestamps when they would overlap; hover retains the full timestamp.
- Moving the pointer shows the progress bar and a compact playback capsule with Play/Pause, ±10 seconds, mute,
  volume, explicit playback rates and full screen. When space is tight, Play/Pause and the ±10-second buttons
  stay full size. The **More Playback Controls** menu holds the other actions. Controls stay visible while paused
  in a window. During playback and in full screen they follow the pointer and hide away from their active controls.
  Tab focuses the controls and keeps them visible until focus returns to the video. An enabled filmstrip opens
  on entering its lower reveal zone, folds 0.15 s after leaving (including releasing a drag outside), and stays
  when pinned. Its empty space collapses with it.
  View › Show/Fold Filmstrip (⌘L) opens or folds it. When opened with the pointer outside, it stays open until
  the pointer enters and leaves the reveal zone or you fold it by command. View › Pin Filmstrip (⇧⌘L) remembers the full strip.
  View › Auto-Show Mini Filmstrip (⌥⌘L) toggles the saved setting for brief navigation reveals.
  View › Pin Mini Filmstrip (⌥⇧⌘L) keeps the mini strip visible and remembers the pin across launches.
  The full strip takes precedence while open and folding it restores the mini strip if pinned.
  The same actions are in its context menu. Folding by command suppresses immediate re-opening until the pointer
  leaves the zone. Pinning the film does not force the playback chrome to remain visible.
- **Settings → Speed & Seeking → Auto-Show Mini Filmstrip** is on by default. It shows the first
  origin and latest landing of a series of jumps or scrubs on a whole-file scale. Enable **Time Jumps Only**
  to show it for time seeks (←/→, Go To time or revert seek) and dismiss it on scrub or frame step.
  The master shortcut ⌥⌘L preserves this choice. The strip uses nearby cached pictures when
  available. The center tile marks the landing. Width and height can be set independently in the same settings section.
  The pin button opens and pins the full filmstrip. An open filmstrip shows the two marks on its own track.
  Mouse-wheel scrolling selects adjacent loaded thumbnails already displayed in the film (vertical mouse direction
  is inverted). Vertical trackpad scrolling also steps displayed samples; horizontal trackpad gestures seek continuously.
  Sample steps animate the film geometry for 180 ms at the default setting, reuse cached pictures and stop
  at the visible sample ends. Starting a film scroll or drag pauses playback and enables scrub filling.
  Option-scroll changes this view's outside density or step.
  Right-click the timeline for thumbnail sizes and Hide Filmstrip. Always Show Playback Controls is also available
  in View and in Settings › Speed & Seeking. Editing commands and the mouse's viewing/editing profiles remain available.
- Film thumbnails load through one utility decoder while the film is revealed and visible, during playback too.
  Ready images are shared with hover previews; matching keyframes already in the playback cache are converted
  to thumbnails off the main thread before requesting another decode. Ready samples fill first, then missing
  keyframes from the centre out. The shared image pool is limited to 200 entries and 32 MiB of pixels, in addition
  to the strip's existing two-screenful display cache; it does not retain a second set of full-resolution frames.
  A seek's unfinished foreground picture defers this work; a picture known to be undecodable releases the wait.
  Before you reveal the film, it can already prepare its samples from ready playback frames and shared pictures.
  This early pass performs no new media reads or decoding, yields to foreground actions and stops when no reusable
  samples remain. Opening the film uses those pictures immediately and requests any missing keyframes normally.
  A read waits if playback's current/next frame is missing, retains its queue and resumes on a delivered frame;
  gestures take priority. Moving samples update a pending batch without resetting its dwell deadline on each tick.
  Existing thumbnails remain visible. `preview=no` disables their decoder as well as hover
  pictures. Network files wait for the whole visible batch once, not for each image; local files start immediately.
  Unknown cells show their timestamp until a picture is available.
  Each arriving image paints the strip immediately, without waiting for another pointer event. Already generated
  progress-bar previews also enter its bounded cache. Indexing scans packet timestamps/keyframe flags without
  image decoding; it does not generate free thumbnails. A folded or disabled film starts no new thumbnail reads.
  Ordinary forward viewing fills the existing bounded playback window (up to two seconds ahead), rather than all
  distant scrub regions that happen to fit in memory. Pausing or scrolling enables the fuller scrub window.
  Decoder workers start after the restored position and autoplay mode have been selected.
- The seek bar shades the A-B range and grows thicker while you point at it. The preview then shows the frame number
  next to the time and, under the picture, a lens of ±20 s around that point: keyframes as ticks, the point as a line
  in the middle, the playhead as a dot. The label says `K` on a keyframe, else how far the keyframes either side are
  (`K −0.80 s / +2.20 s`).
- Scrolling over the seek bar (wheel notch, or swipe like a scrub) moves the preview from keyframe to keyframe without
  touching playback; a click then goes to the keyframe shown. Moving the pointer lets the preview follow it again.
- **Slots.** The window has three, left, right and bottom (View › Slots, ⌃⌘← / ⌃⌘→ / ⌃⌘↓); each holds tabs — the
  playlist and plugin pages (`plugin=Name | URL`, repeatable) — or nothing, whose **+** menu fills it. A
  `framescrub://open` link with `plugin=` offers that page as **Plugin** in the **+** menu for this session,
  without opening a slot.
  A glass capsule over the slot's top holds the tabs, the shown view's tools (the playlist's filter and order) and pin,
  backdrop and hide; pages may read `--slot-top-inset` to keep clear of it. A slot is pinned (takes room from the video) or lies
  over it on a dark, glass or clear backdrop, hides on its own when the pointer leaves, after a choice or only when
  asked, and slides in when the pointer comes near its edge (`slot-reveal-distance`, 12 pt by default; the bottom slot at the very edge) (or on a click on its tongue). Each is kept in `slot-left` / `slot-right` / `slot-bottom`.
  A page drives the player through `window.framescrub` (bridge version 2, documented at the top of
  `Sources/FrameScrub/PluginPanel.swift`), and may hand it a playlist. ⌥⌘P shows the first slot holding a page; **Focus
  Plugin Panel** (⌃⌥⌘P) gives the page the keyboard, and the page's `focusPlayer()` returns it. A page may open local
  videos only after you allow its origin once (`plugin-open-allowed`).
  In Settings → Advanced, choose **On demand** to defer hidden plugin pages until first use.
  Their catalogs and actions become available after the page loads. Visited pages stay alive
  when hidden. **Disabled** closes web plugins, including catalog providers. To keep browsing
  saved cuts, leave the provider and **Virtual cut catalogs** enabled and turn off
  **Enable the virtual cut editor**. Disabling catalogs leaves a playing cut available.
  Under **Built-in tools**, disabling export cancels a frame range and lets queued clip writes
  finish. You can still save or copy individual frames. With clip mark editing off, existing
  marks remain playable and exporting clips preserves their marks. Turning off the Stash browser
  hides its library and keeps direct scene links available. Subject Focus releases its panel
  and stops processing when disabled. The standard build includes all these tools.
  What the page knows about an item it opens or lists (`info: {title, studio, performers, date, code, url}`) titles the
  window and the OSD as a Stash scene's details do, and names a stream's exported frames and clips:
  `%{video-name}` becomes `<date> [<code>] <title> (<performers>)` (a local file keeps its own name). `frames:
  "/folder"` on the same items sends their saved frames and clips there (one consent, as for local files). The mouse's
  back / forward over a page go through its history; **Reload Page** (slot ▾) or ⌘R in the page reloads it. Keys a page
  declares for its actions work while it is in a slot, shown or hidden, where your own keys leave them free.
- **Settings** (⌘,) has six tabs: General, Scrolling, Saving, Display, Mouse & Trackpad, and Stash. Changes apply
  at once. Edits keep the comments in `framescrub.conf` / `input.conf`; default values that are not in the
  file are not added.
- **View → Preview Size** (Off / Small 160 / Medium 240 / Large 360 / Extra Large 480 pt) sets `preview` /
  `preview-width`: a small picture above the seek bar while you point at it.
- **Home** (View → Home, ⇧⌘H) is HomeScreenKit's view, shared with Loupe: a sidebar (⌃⌘S hides it,
  `home-sidebar`) with Recent and, with `stash-url` set, the Stash library. It is what the window shows when no
  video is open; over an open video ⇧⌘H or ⌘[ shows it with the video paused, and Esc goes back to the video
  where it was (⌘[ on Home is Home's own Back). **Recent** (also File → Open Recent) lists the last `recent-count` videos (50) by the day they were
  last left (Today, Yesterday, This Week, Earlier; the toolbar sorts by name too), each with the last picture seen
  in it, a bar for how far it was watched and "12:34 / 45:10". A file that cannot be reached now (a share not
  mounted) shows faint. The arrows move the selection, typing a name selects it, Return opens it; a right click
  offers Show in Finder, Copy Path and Remove from Recent (the file comes back when opened again; Open Recent →
  Clear Menu clears both). The cards' size: ⌘= / ⌘− (also ⌘ + wheel, ⌘ + pinch, or the MX side wheel) one column
  more or fewer, ⌘0 the default, saved as `home-card-size` (File → Larger Cards / Smaller Cards / Default Card
  Size). The mouse's back and forward go through Home's history. File → Copy Path (⌥⌘C) copies the open video's
  path. The pictures are JPEGs of up to 1280 pixels in the SQLite media cache
  (`~/Library/Caches/FrameScrub/media.sqlite`, the newest 200 last frames), saved when you leave a file; a file without one gets the keyframe at the place it was left, read in
  the background while Recent is up.

  ![The Home sidebar with Recent selected, Favorites and collapsed Places beside four synthetic clips](images/home.webp)

- **Favorites** keeps folders above Places. Use a folder card or sidebar row's context menu to add or remove it.
  Drag favorites to reorder them or use **Move Up** and **Move Down** in the context menu. Unavailable folders
  stay in the list and can be removed or reordered.
- **File View tabs** keep each folder's navigation history, selection and scroll position. Use **+** or **⌘T** for a new
  tab with Continue Viewing, Files, Recent and Favorites, or **Open in New Tab** from a folder's context menu. The tabs stay available above
  Recent and Stash. Closing a video opened from a folder returns to its tab. In **Settings → Home & Interface**,
  set **At launch** to **Last Session** to reopen the saved tabs when starting without a video. **File → Last
  Session** replaces the current tabs from Home. The saved session includes the active tab, selections and scroll
  positions. Use the pin on a tab or **Pin Tab** in its menu to keep it on the left across launches,
  even with **Last Session** off. Unpin before closing. Drag within the pinned or ordinary group to reorder,
  scroll along the strip with the wheel and drag its lower edge to resize the previews.
  If two tabs have the same folder name, the smallest distinguishing parent path appears
  alongside the name. Hover for the full path. Long titles keep both ends visible.
- **Video Cards** in the toolbar and **View → Video Cards** remember the same presentation.
  Posters shows the original picture. Cover keeps it on the left with three moments on the right.
  Sheets shows a 3×3 overview. Strips adapts to show 3, 5, 7 or 9 moments.
  Scenes shows up to four visually different samples in chronological order. Brief cuts between
  samples can be missed. Cinema fits original proportions into rows with shared caption baselines. Hold Option with
  the grid focused for temporary sheets. Release it to restore the previous presentation.
  Move horizontally over a poster, cover or sheet to skim nine sample positions. A stationary
  pointer does not start playback. Samples can repeat on clips with widely spaced keyframes.
  A very narrow browser uses a single toolbar menu button for the six modes.
  Each folder tab remembers its size, spacing, presentation, sort, selection and scroll position.
  The card slider and keyboard shortcuts reach 960 points. Blue with a check indicates selection.
  Amber identifies the last opened item. Both can appear together.
- **Card Details** beside the video modes remembers the name position (Automatic,
  Below Picture, On Picture or Hide Names), metadata visibility (always, on hover or hidden)
  and whether to show duration and progress. A check by the time indicates at least 95% progress.
  Choose spacing, hover-only Minimal mode, Visible Fields and Move Badge to Front here.
  Smart Posters ranks detail and exposure across the nine samples. Choose Poster in the context
  menu sets a particular sample for Posters and Cover. Automatic Poster clears the override.
  Find Similar Videos ranks up to ten cached posters from the current list by colour and layout.
  Choose a result to select it in the grid.
  Automatic places the name and duration beneath most pictures and keeps technical details
  on a separate line. On Picture uses a compact translucent band for the codec, overall file
  bitrate, resolution, HDR and frame rate as space permits. Wider captions can also show
  exact dimensions and file size. Hover-only details never move neighbouring cards.
  As posters shrink, skimming and technical badges disappear below 192 points. Below 152
  points the grid shows plain posters without names. Below 104 points it hides duration and
  progress too. Enlarging restores the selected mode. Short strips use their height to
  limit overlays and keep captions outside the frame in Automatic.
  Strips and sheets reuse the same sample positions and refine resolution as needed.
  The previews share the media catalog's thumbnail disk budget. Pausing thumbnails pauses
  preview preparation too. Changes to a video's identity invalidate the saved pictures.
- **Open Contact Sheet** in Recent and File View opens the video paused. Middle-click a video,
  Option-click, spread on its poster, or use the trackpad smart zoom gesture
  (double-tap with two fingers). Hold Command while pinching to resize cards over a video.
  Double-click, Return or **Play Video** opens the player directly. With the grid focused, tap Space or press ⌘K
  (or your contact sheet shortcut). Hold Space for 320 ms to enlarge the selected poster in place.
  Release to dismiss it without opening the player.
  The sheet needs the exact frame index and first picture. Escape cancels preparation or returns
  to the opening grid. Choose a tile to visit its exact frame. Option-Left and Option-Right step
  through videos in grid order. At the outermost zoom level a horizontal two-finger swipe steps
  through videos and a pinch inward returns to the grid. At deeper levels pinch inward to zoom out.
- **Places** in Home's sidebar are the home folder and the mounted volumes; each opens as a tree, and a folder shows
  its subfolders and its videos (the other files are left out) as cards with a keyframe from a tenth of the way in,
  the length and how far it was watched. The keyframes are made in the background, one file at a time, and kept in
  the cache. **View → Refresh** (⌘R) re-reads the file view without clearing its pictures or scroll. Adding, removing
  and renaming files automatically updates the visible folder, including on SMB. Monitoring pauses when Home or
  its window is hidden. Empty/damaged videos found while making posters are skipped and hidden for that file's
  current date/size; replacing or repairing the file lets it appear again on refresh. Read/network failures are
  retried by Refresh without labelling the file damaged. A user pause of thumbnail generation survives folder updates.
  Posters are stored in
  the same SQLite cache (480 pixels, the newest 2000 posters), with versioned metadata including codecs,
  streams, geometry, colour/HDR, audio, subtitles and declared text tags. F2 renames,
  ⌘⌫ moves to the Trash, ⌘↑ goes up, ⌘[ / ⌘] go back and forward, typing a name selects it. A video opened from a
  folder goes back to that folder with it selected (⌘W, the ‹ button with the folder's name, ⇧⌘H); the folder's
  videos are the playlist, in `playlist-sort`'s order.
- A file that does not open leaves its reason in the window (Return tries again, ⌘W goes to Home).
- The window opens with the size and place it had when the app last ran; a file still sizes it on open. The start
  screen keeps a size of its own: closing a video (⌘W, File → Close Video, or the ‹ Recent / ‹ Stash button that
  comes with the seek bar) gives the window back Home's size and place.
- The window can be dragged by any point of the picture (not in full screen).
- `i` also shows "Saved this session: N".

### TourBox Lite

**Event-input trial (Console Max/MSP).** Enable `tourbox=yes` in `framescrub.conf`, then restart the app (or reload
the configuration). Generate a separate preset with `python3 scripts/make-tourbox-event-preset.py` and import
`build/FrameScrub-Lite-Events.tb` into Console. Associate **FrameScrub Lite Events** with FrameScrub.app for automatic
switching. The script reads the installed vendor Lite Max template; `--source path/to/Max.tb` accepts an exported
template instead. It does not modify Console's database or overwrite an output file. No Max installation is needed.
Only one application can own local TCP port 50500; another Max bridge must release it first. The listener is off by
default and accepts events only while the player window is active, with media open and no sheet/Home over it.

| Control | Viewing | Editing |
|---|---|---|
| Knob | Frame scrub in the chosen linear/accelerated mode | Same |
| Knob click | Toggle linear/accelerated mode on press; remembered between launches | Same |
| Tall + Knob | Volume ±2 percentage points per pulse | Same |
| Scroll | Fine filmstrip movement at its current trackpad scale | Same |
| Tall + Scroll | Seek ∓60 s, inverted direction | Same |
| Short tap | Reset speed 1× | Same |
| Short + Knob | Playback speed −/+ `speed-step` | Same |
| Tall + Top | Toggle mute on press | Same |
| Short + Top | Reverse direction on press, preserving speed and pause | Same |
| Scroll click | Show/hide filmstrip | Same |
| Top tap / hold | Play/pause / temporary `hold-speed`, restoring on release | Same |
| Tour | Save frame on release | Same |
| Hold Top + Tour (0.6 s) | Switch Viewing/Editing | Same |
| Tall + C1 / C2 | Toggle auto colour / Vibrance | Same |
| C1 / C2 tap | Previous/next video on release | Mark in/out on release |
| C1 / C2 + Knob | Auto-colour/Vibrance strength ±0.05 | Move mark start/end, commit on release |

There are no double taps. Top begins temporary playback after 0.4 s; Top+Tour consumes both single actions even
when released before the profile-switch deadline. Unsupported chords consume taps. Focus loss/disconnect cancels
holds and unfinished boundary edits. Colour strength edits are remembered per file and do not turn a correction
on/off implicitly. Tall+C1/C2 and Tall/Short+Top act on each new target-button press; the modifier can stay held
while repeatedly toggling. Releases and duplicate down messages never repeat an action.
Knob click requires the updated event preset with record 55 enabled; the older event preset did
not send that click. Some Lite firmware/control combinations still require physical verification.

Knob defaults to 1 frame/pulse with acceleration enabled. Its click changes the persisted `tourbox-accel` setting
and shows the new mode. `tourbox-accel=yes` applies a continuous quadratic gain above
`tourbox-accel-start=12` pulses/s (about 0.4 revolutions/s for a device calibrated at 30 pulses/revolution).
The initial curve grows roughly to 2× at 30 pulses/s, 8× at 60 and 37× at 120, capped at 64×. Rise is smoothed
over about 100 ms; slowing down immediately lowers the gain. Reversal, idle and modifier changes reset velocity.
There is no separate coarse boost; the old `tourbox-fast-multiplier` key is accepted and ignored.
`tourbox-accel=no` selects linear movement at every rotation speed. For measured P pulses/revolution and desired F base frames/revolution, use F/P frames/pulse;
calibrate P on the actual device and Console preset. `tourbox-scroll-points=4` sets timeline points per Scroll pulse; this uses the same local
seconds/point scale and fractional target-time accumulation as horizontal trackpad motion. Other position input
resets that accumulation. This emulates trackpad interaction; it does not claim extra hardware resolution.
Console Max/MSP sends event codes without absolute angle or hardware timestamps. Fractional accumulation preserves
the configured average sensitivity; it does not create additional physical samples between encoder pulses.

For a TourBox turned 180° in the plane of the desk, set `tourbox-scroll-invert=yes` and reload the configuration.
This reverses Scroll both on its own and with Tall held. Knob rotation and button actions keep their assignments.
Set `tourbox-knob-modifiers-swap=yes` to adjust playback speed with Tall + Knob and volume with Short + Knob.

**Keyboard fallback.**

`extras/tourbox/FrameScrub.tb` is a TourBox Console preset for the classic key layout, made for the TourBox Lite in
the right hand. Import it in TourBox Console and assign it to FrameScrub.app. It is generated by
`scripts/make-tourbox-preset.py` (edit the table there and run it again) from `FrameScrub-2026-10-07.tb`, the first
preset, kept as the template.

A button held for a combination also sends its own action, so the buttons are split: **Tall, Short and Top are
modifiers** — held while turning, pressed in pairs or double-pressed, and a single press does nothing; **Scroll click,
Tour, C1 and C2 act on a press** and are never held for a combination.

| Control | Alone | + Tall | + Short | + Top |
|---|---|---|---|---|
| Knob | Frame ∓1 | Exact ∓1 s | Speed −/+ `speed-step` | Previous / next video (slow) |
| Scroll | Seek ∓5 s | Seek ∓60 s | Volume −/+ | Shuttle back / forward (slow) |

| Button | Press | Double press |
|---|---|---|
| Scroll click | Play / pause | |
| Tour | Save frame | |
| C1 | Set A-B point | Copy frame |
| C2 | Back to before the last seek | |
| Tall | — | Export A–B frames |
| Short | — | Speed 1× |
| Top | — | Full screen |
| Tall + Short | Reveal saved frames | |
| Top + Tall | Apple LL super resolution on / off | |
| Top + Short | Stats | |

## Highlights

Open **Playback → Highlights…** or click the grid icon on the playback controls. In a narrow window it is in
**More Playback Controls**. Highlights works with indexed 2D files on local disks and mounted shares. Finish an
export or clear the active playback restriction to use the review.

- **Living Contact Sheet** opens and closes with `⌘K` or `⌃⇧G`. The first visit starts in **All**.
  Press Space or click the mode button to cycle through **Stills** (1), **Hover** (2) and **All** (3).
  Hover plays only the tile under the pointer and stops it on exit. All starts each preview as it becomes
  ready and loops the decoded pictures while the sheet is visible. **R** restarts All.
  **D** switches to dense stills and back to the previous regular mode. Dense view supports Stills and Hover.
  Choosing All restores the regular grid. The other layout stays in memory for quick switches on the same page.
  Select with the arrow keys. Option-scroll, pinch or press **+** to zoom in 1.5× steps around the pointed or selected time.
  Scroll through a zoomed range or the pages of a review plan. The wheel slides one row or page
  per step. On a trackpad, drag and release to settle on the nearest row or page. Reduce Motion
  switches to immediate steps. Use **−** to return to the previous level.
  The ruler shows the visible range across the whole file. The white mark is the original position and the
  blue dot is the selection. Click or drag on the ruler to jump without changing the zoom in a source grid.
  Click or press Return to open the exact pictured frame with the original play or pause state.
  Right-click a tile to cycle preview modes. With the TB900 remote profile, the ring moves the selection
  in the overview, scrolls rows when zoomed and turns review pages. Three clicks of the left seek roller
  zoom one step around the pointer. Reversing direction or waiting one second clears a partial step.
  The upper-left speed-hold button switches between dense stills and the regular grid. To open or close the sheet, assign ⌘K to an available button or hold
  action in the FrameScrub profile in MouseService.
- **Pulse** offers a time budget in minutes or an interval in seconds between excerpts. The estimate uses the
  indexed frame boundaries. Open Highlights from a zoomed source grid to use its visible range.
- **Heatmap** is the activity track below the timeline. Toggle it with `Ctrl+Shift+H`, **Playback → Show
  Activity Map** or **Activity on Timeline** in Highlights. A peak shows a strong change between sampled
  images, such as a cut, movement or changing light. Quiet measured areas and unmeasured gaps look different.
  Point at a peak for its time and explanation, or click it to seek. **Analyze More** measures more of the file
  while the player is paused and visible. **Analyze while paused** continues through gaps one window at a
  time for this visit, even with the track hidden. Reopening Highlights restores measured timings and scores
  from the local media cache. Preview pictures stay in memory only. Use Clear Media Cache to erase the data.
  Playback also has previous and next peak commands.
- **Flow** uses the measured image changes and the Pulse time budget. Unknown areas keep a regular sample.
  Apply a new draft to use more recent measurements and continue the review. The visible coverage shows how
  much of the selected range has been measured.
- **Conveyor** keeps the current excerpt on the video surface, with one poster on each available side.
  Click a poster, use the arrows or scroll horizontally to move between excerpts. Change the presentation
  to Video, Grid or Conveyor in Highlights.
- **Scene Atlas** opens with `Ctrl+Shift+A` or **Playback → Scene Atlas**. It groups visually similar
  samples from the current file. The first pass takes up to twelve pictures across the recording.
  **Sample More** fills gaps in batches up to sixty pictures. Brief events can fall between samples.
  Click a group or press Return for its frames in time order. Choose a picture to open its actual
  frame. Arrows select, Page Up and Page Down change pages and Esc goes back one level.
- **Instant Replay** opens with `Ctrl+Shift+R` or **Playback → Instant Replay** on a directly opened
  synchronized pair. Watch the preceding five seconds from the other camera at normal speed.
  Near the beginning it uses the available interval. The other camera must cover the whole interval.
  At the end or on Esc, the player returns to the original picture and restores play or pause.
  Space pauses and resumes the replay. If the original file changes during replay, the player
  reports a failed return and lets you stay on the other camera.
- **Camera Mosaic** opens with `Ctrl+Shift+M` or **Playback → Camera Mosaic** on a directly opened file.
  It uses the same synchronized pair as Smart Director. Filenames such as `Scene first camera.mp4` and
  `Scene second camera.mp4` also work. Each column represents one time relative to the start of both files.
  The selected column plays two short silent loops. Missing footage stays blank. Move through time with
  ← and → or horizontal scrolling. Select an angle with ↑ and ↓ or vertical scrolling. Use + and − to
  change the interval, hold a tile or press Space to compare the two angles, and press R to replay.
  Click or press Return to open the pictured frame. Esc returns to the original frame and playback state.
- **Smart Director** pairs synchronously started files in one folder with matching titles and distinct
  camera markers such as `CAM1` and `CAM 2`. Press `Y` or `Ctrl+Shift+C`, or choose **Playback → Switch Camera**.
  The first press finds the pair and changes to the other angle at the current source time. Press again to
  return at the new playhead time. The switch preserves play or pause and requires the destination MP4 or MOV
  to provide an exact index and cover that time. In Highlights, **Find Pair…** exposes explicit camera selection
  and the experimental **Automatic** mode, which can choose higher-scoring angles at review boundaries when
  both files cover the rest of the review.

Play / Pause works during the review. Return or **Watch from Here** plays the original with up to two
seconds of context. Esc restores the entry frame and transport. When a review ends, Play / Pause starts
it again. The active review pauses when the window is hidden and waits for input before playing again.

Use `show-highlights`, `living-contact-sheet`, `camera-mosaic`, `scene-atlas`, `instant-replay`, `toggle-activity-map`, `previous-activity`,
`next-activity` and `switch-camera` to assign these actions in `input.conf`. **Keys and Gestures** shows
the bindings in use.

## Settings

`~/.config/framescrub/framescrub.conf`:

```ini
cache-size=2048                 # MiB of decoded frames kept around the playhead
read-cache=256                  # MiB of file data kept in 2 MiB blocks for all decoders; 0 = off (next file)
network-mode=auto               # auto | yes | no — read files on network volumes gently (see Network files); auto asks the volume
prefer-stream-bitrate=yes       # rank equal-resolution, equal-FPS streams by video bitrate
scrub-px-per-frame=8            # trackpad points per frame at slow speed
scrub-accel-from=20             # 5…120 frames/s: a scrub faster than this takes bigger steps (twice as fast, twice the steps)
scrub-accel-max=240             # 30…2000 frames/s: acceleration takes the scrub to at most this (fast scrub multiplies on top)
scrub-invert=no                 # yes: swipe the other way to go forward
scrub-fast-multiplier=10        # 1…100: fast scrubbing (Shift, or Shift+⌥+wheel) moves this many times faster
scrub-accel=yes                 # no: no acceleration — one frame per wheel notch / scrub-px-per-frame, however fast
scrub-sequential=no             # yes: show ready source frames in order and skip ahead when the cache or display falls behind
scrub-trackpad-momentum=no     # yes: let a horizontal two-finger scrub over the video continue after release
scrub-trackpad-momentum-distance=1  # 0.5…2: distance multiplier after release
ring-shuttle-step=0.05          # 0.02 (starts at 0.04×), 0.05, 0.1 or 0.25 below normal speed, forward and reverse
ring-shuttle-keep-playing=no    # yes continues at the selected speed and direction on release
mouse-scrub-auto=no             # yes: enable Mouse Scrub when opening a video
tb900-ball-stroke-units=0      # median absolute horizontal Game Controller travel, 240…24000 or 0 for general sensitivity
tb900-ball-seconds=1           # linear seconds per calibrated stroke, 0.1…10 or 0 for general sensitivity
tb900-ball-acceleration=no     # enable after calibrating linear mouse scrub sensitivity
tb900-ball-threshold=12000     # 100…200000 horizontal input units/s, full boost at 3x threshold
tb900-ball-max-gain=2.5        # 1…2.5 times linear travel
tb900-ring-acceleration=yes    # timed ring frame commands from MouseService
mouse-scrub-sensitivity=0.25    # 0.001…10: horizontal mouse travel, 240 input units per second of video at 1×, independent of trackpad settings
wheel-precision=no              # yes: Logitech mice get free spin and Precision Scroll (or the ratchet, by SmartShift) in the player
wheel-precision-mode=frames     # frames | fps — Precision Scroll scrubs wheel-precision-frames a notch, or wheel-precision-time of video
wheel-precision-frames=6        # 0.5…6: frames a notch of Precision Scroll moves a plain scrub (6 = a frame per wheel event)
wheel-precision-time=100        # 20…250 ms of video a notch scrubs through with wheel-precision-mode=fps (at most 6 frames, at least 0.5)
mouse-long-press=400            # 150…2000 ms a Logitech mouse button is held before it counts as a long press
mouse-haptics=yes               # no: the MX Master 4's haptic panel stays quiet
haptic-step=whisper-collision   # pattern for a step of speed, volume or auto colour strength, a ±10 s jump from the mouse; a name, a number or none, + " strong" for the strong strength
haptic-detent=damp-collision    # pattern for speed at / through 1×, strength at / through 25 / 50 / 75 %
haptic-limit=sharp-collision    # pattern for a control at its end, an edge drag stopped by its limit
haptic-long-armed=damp-state-change # pattern for the long-press threshold of a button that also has wheel chords
haptic-toggle=sharp-state-change # pattern for a toggle-* / cycle-* that switched something
haptic-end=sharp-collision strong # pattern for pushing against the first / last frame or the end of the playlist
haptic-keyframe=whisper-collision # pattern for a plain wheel scrub or an edge drag passing a keyframe
haptic-mark=subtle-collision    # pattern for a plain wheel scrub passing the edge of a mark or A / B
haptic-done=completed           # pattern for a frame or clip written to disk
haptic-error=angry-alert        # pattern for a refused command or a failed write
haptic-strong-strength=80       # 0…100: the strength patterns marked "strong" play at
mx-side-buttons=watch           # watch | take | system — back / forward: listen to the mouse, divert them while in front, or AppKit's events only
frame-format=jpeg               # jpeg | png | heic | tiff
jpeg-quality=95                 # 1…100, JPEG quality of saved frames
heic-quality=95                 # 1…100, HEIC quality of saved frames
frame-dir=%{video-dir}/%{video-name} # where frames go; %{video-dir}, %{video-name}
frame-template=%{video-name}_f%{frame:06}_%{time:hh-mm-ss.mmm} # frame file name; %{video-name}, %{frame:06} (zero-padded), %{time:hh-mm-ss.mmm}
export-threads=4                # 1…64, frames the A-B export encodes at once
volume=100                      # 0…100
seek-mode=keyframe              # keyframe | exact (relative seeks and seek-bar clicks)
navigation-filmstrip=yes        # yes | no — briefly show nearby frames and position during timeline navigation
navigation-filmstrip-seeks-only=no # yes limits automatic reveals to time jumps and excludes scrubbing
navigation-filmstrip-width=49%  # 10–100% of the available video width
navigation-filmstrip-height=106 # 60–320 pt — height of the temporary filmstrip
scene-threshold=45             # 0…255 — how different two keyframes must be to check for a scene cut between them (Shift+↑ / Shift+↓)
scene-lookahead=30             # keyframes searched ahead for the next scene after a jump (0 = none)
scene-check-time=1             # seconds a press may check candidates frame by frame; then keyframes alone decide (0 = keyframes only)
scene-search-time=4            # seconds a press may search; then it stops and says how far it looked (press again to go on)
hwdec=auto                      # auto | yes | no — VideoToolbox (H.264/HEVC through an own async session) or software
resume-playback=yes             # reopen files where you left them (and their A-B range)
playlist-autoadvance=yes        # open the next video in the folder at the end
autoplay=no                     # yes: start playing every file as it opens
activate-on-open=yes            # bring the window to the front when a file is opened from Finder or the Dock
playlist-sort=name              # name | date | size — the folder's order (date: newest first, size: largest first)
playlist-font-size=14           # 9…32 points, text size of the playlist panel (F8)
playlist-view=list              # list | strip: the playlist as names, or as a vertical strip of pictures
playlist-strip-return=3         # 0…30 seconds: the strip goes back to the playing video after browsing; 0 never
home-card-size=220              # 60…960 points, width of Home's cards (⌘= / ⌘− / ⌘0 on Home)
recent-count=50                 # 1…200, recent videos Home's Recent shows
home-sidebar=yes                # Home's sidebar (⌃⌘S)
icon-set=sf                     # the line icons: lucide | sf (SF Symbols); read at launch
single-instance=no              # yes: a second launch hands its file to the running window and quits (read at launch)
home-tab=recent                 # where Home opens: recent | folders | stash
session-restore=none             # At launch without a video: none (Home) | last (Last Session)
stash-url=                      # Stash server, e.g. http://localhost:9999; empty = off
stash-api-key=                  # Stash API key when Stash has a login
stash-path-map=                 # extra path rules stashPrefix=localPrefix;… tried before the mounted shares
stash-stream=auto               # auto | never | always — play Stash's stream when the file is on no share this Mac can reach (always: the stream even then)
plugin-startup=background       # background | on-demand | disabled
export-tools=yes                # clip saving, joining and export of frame ranges
mark-editing=yes                # clip mark changes, including dragging boundaries
subject-focus=yes               # allow Subject Focus and its panel
external-catalogs=yes           # allow web plugins to register virtual cut libraries
stash-library=yes               # show the configured Stash browser in File View
cut-editor=yes                  # no hides fragment editing and keeps saved cuts playable
plugin-open-allowed=            # origins (http://host:port, comma-separated) whose plugin pages may open local videos
slot-left=empty, overlay, glass, mouse-leaves, 400, hidden, at-once      # left slot: views as tabs, the shown one first, joined by " + " (empty, playlist, plugin:<name>; e.g. playlist + plugin:Notes), pinned|overlay, dark|glass|clear, mouse-leaves|after-choice|manual, size, shown|hidden, at-once|tongue (how it comes from its edge)
slot-right=playlist, overlay, glass, mouse-leaves, 400, hidden, at-once  # right slot, as slot-left (the default keeps the playlist there)
slot-bottom=empty, overlay, glass, mouse-leaves, 240, hidden, at-once    # bottom slot, as slot-left; its size is a height, 120…900
slot-reveal-distance=12         # 2…60 points: how near the left or right edge the pointer brings a hidden slot (the bottom one: its last 2 points)
slot-flash=no                   # yes: the playlist's slot shows for 0.8 s when the video changes by autoadvance or a key (as Zen's sidebar on a tab switch)
mouse-profile=viewing           # viewing | editing: Back shows file info and Forward toggles filters in Viewing. In Editing both control marks. Hold SmartShift for 0.6 s or use View › Mouse Buttons for Editing to switch
tourbox=no                     # yes: receive TourBox Console Max/MSP events on loopback TCP 50500 (trial)
tourbox-frames-per-pulse=1       # 0.05…4: Knob frames per input pulse; independent of mouse sensitivity
tourbox-accel=yes               # Knob click toggles and remembers this: yes=progressive acceleration, no=linear
tourbox-accel-start=12          # 4…120 pulses/s: start of gradual acceleration; slow turns keep base sensitivity
tourbox-scroll-points=4         # 0.1…64: filmstrip timeline points moved per Scroll input pulse
tourbox-scroll-invert=no        # yes: reverse Scroll and Tall + Scroll for a controller turned 180°
tourbox-knob-modifiers-swap=no  # yes: Tall + Knob adjusts speed, Short + Knob adjusts volume
d100h=no # Enable the Ulanzi D100H viewing profile through MouseService 0.5 or later
d100h-mute-detents=no # Temporarily silence the physical dial detents while the player is active
d100h-edge-offset=10 # Percentage from the edge for a long press on either upper side button
export-mode=all                 # all | every | fps — which frames of A-B the S export saves
export-every=10                 # 2…10000: export-mode=every saves every N-th frame
export-fps=1                    # 0.01…240: export-mode=fps saves this many frames per second of video
export-sharp=no                 # yes: keep only the sharpest frame of each N frames / 1/F s
export-skip-blurry=no           # yes: skip a window whose frame is blurrier than its neighbours
export-sharp-threshold=80       # 1…100 %: a window's best frame needs this share of its neighbours' median sharpness
export-sharp-neighbours=7       # 3…31, odd: how many windows that median is taken over
export-skip-duplicates=no       # yes: skip a frame too like the last one the export saved
export-duplicate-change=5       # 1…100 %: how much of the picture has to change since that frame
clip-template=%{video-name}_%{start}_%{end}   # C: clip name; %{start} = keyframe it begins on, %{end} = end of the mark (+ _joined / _cut)
clip-read-limit=40              # MB/s a clip may read, so playback keeps the network; 0 = no limit
clip-mode=separate              # separate | joined | inverted — what C makes of the marks (the last choice in its sheet)
clip-confirm=yes                # no: C saves by clip-mode without the sheet
scale=auto                      # auto | metalfx | lanczos | bilinear — how the picture is scaled to the screen
preview=yes                     # yes | no — thumbnail above the seek bar while you point at it
preview-width=240               # 80…640 points, longest side of that thumbnail
ll-sr=off                      # off | auto | 1.5 | 2 | 4; Apple LL SR when supported
ll-interpolation=1             # 1 (off) | 2 | 4 times source frame rate; forward 1x playback
temporal-noise=no              # Apple temporal noise reduction at native resolution, including supported 4K/HDR
temporal-noise-strength=0.5    # 0…1; higher can smooth fine texture
temporal-noise-mode=paused    # paused | always; paused refines after stopping, always is experimental
deinterlace-method=match        # match | bwdif | bwdecomb | yadif, one output picture per source timestamp
deinterlace-temporal=yes        # Field Match only, use the previous frame if cached
deinterlace=yes                 # automatically correct combing on screen for interlaced sources, including pause and scrub
sharpen=0.3                     # 0…1, extra sharpness after upscaling on screen
artifact-enabled=yes            # yes | no; A/B master switch, modes default off
artifact-antiring=off           # off | luma | edge | directional; edge cleanup
artifact-deband=off             # off | single | double | adaptive | reference | window; spatial deband
artifact-chroma=off             # off | bilateral | wide | median; chroma cleanup
artifact-strength=1             # 0…1, master experimental effect blend
artifact-antiring-strength=1    # 0…1, anti-ringing blend
artifact-deband-strength=0.5    # 0…1, debanding strength
artifact-chroma-strength=0.5    # 0…1, chroma blend
artifact-compare=processed      # processed | bypass | split | changes; original left in split
artifact-deband-threshold=9      # 0.1…32 RGB8 codes; adaptive/window/reference
artifact-deband-radius=24        # 1…64 input pixels; adaptive/window/reference
artifact-deband-iterations=1    # 1…4; reference mode only
artifact-texture-protection=1    # 0…1; adaptive texture guard, 0 disables
artifact-grain=off              # off | white | fine | soft | av1 | particles; after scaling/sharpening
artifact-grain-amount=0.65      # 0…12, approximate RGB8 RMS before masking; 6 is a visible experimental setting
artifact-grain-size=1           # 0.5…4 output pixels
artifact-grain-base=0.25        # 0…1, baseline in initially smooth areas
artifact-grain-adaptation=1     # 0…1, existing structure protection; 0 is uniform comparison
artifact-dither=0               # 0…1, optional fixed sub-code-value output noise
vibrance=0.5                    # 0…1, strength of the on-screen vibrance (v)
vibrance-on=no                  # yes: vibrance is on (v toggles it)
auto-color=no                   # yes: auto colour is on (c toggles it); each scene is analysed after its cut and corrected if it needs it
auto-color-strength=1           # 0…1, how much of the auto colour (c) is mixed in
auto-color-filters=curve,shadows,vibrance   # which parts of the auto colour apply (none = nothing)
auto-color-vibrance-gain=1      # 1…8: multiplies the vibrance the auto colour picks (Apple picks only ~0.06…0.15)
auto-color-interval=0           # 0…600 s: also recompute the auto colour once the frame is this far from the analysed one; 0 = off
auto-color-threshold=6          # 0…50: correct a scene only if the auto colour changes it by at least this much (mean difference, 0…255); 0 = always
auto-color-full=12              # 0…50: Δ at which a scene gets the whole auto-color-strength, ramping up from the threshold; 0 = whole strength at once
save-color=no                   # yes: s, ⌘C and the A-B export get the on-screen colour correction (vibrance and auto) too
save-scale=1                    # 1 | 2 | 4 | fit | width:N | height:N — size of frames saved with s and ⌘C
export-scale=1                  # same values — size of frames saved by the A-B export
ontop=no                        # yes: the player window floats above other apps' windows
stats-font-size=12              # 8…40 points, text size of the stats panel (i)
hold-speed=2                    # 0.1…16, speed while the hold key (w, or / in classic) is held
speed-step=0.25                 # 0.01…4, what [ ] add to or take from the speed
keep-speed=yes                  # yes: the speed set with [ ] stays for the next video in the window (shown when it opens; Backspace resets to 1×); no: every video starts at 1×. Reverse, the shuttle's speeds and the hold speed never carry over
video-sync=audio                # audio (default) | display-resample (match a compatible display refresh rate at 1×)
normalize-audio=no              # yes: normalize playback volume with FFmpeg Dynamic Audio Normalizer
scrub-audio=yes                 # yes: sound in pause — a piece per step, tape while scrubbing (⌥m toggles it)
scrub-audio-length=80           # 20…500 ms, length of the piece a single step plays
scrub-audio-pitch=tape          # tape: the scrub pitch follows the speed; natural: the sound's own pitch (⇧⌥m toggles it)
ab-loop=loop                    # loop | once | ping-pong — at B: back to A, pause, or turn around (⇧f / L cycles it)
segment-advance=repeat          # repeat | next — at the end of a locked segment: play it again, or go on to the next one
key-layout=classic              # classic (the original mpv-style keys) | left-hand
app-icon=horse                  # Dock icon while running: horse, or a picture of yours: ~/.config/framescrub/icons/<name>.png (or .icns), or a path
```

**Settings → Speed & Seeking → Playback synchronization → Match display refresh** enables
`video-sync=display-resample`. Forward 1× playback matches constant-rate video to a stable display
when a whole number of refreshes per frame needs at most a 1% speed adjustment. For example,
60000/1001 fps plays at 60 fps on a 60 Hz display. Audio tempo follows the display schedule while
keeping its pitch, and playback uses the original frames. Variable-rate video, incompatible
displays, reverse and manual speed use the ordinary clock.

On the “Couldn’t open video” screen, Return or keypad Enter activates the highlighted button.
For a damaged file or a missing video track, this opens the file chooser. For a disconnected drive or a missing file, it retries the same source.

### VR playback on a standard display

**View → VR** selects the video format and presents a single perspective view. FrameScrub supports
180° and 360° equirectangular mono, side-by-side and top-and-bottom video, including reversed eye
order. Google VR180 camera video uses its embedded meshes and can stabilize the picture using its
camera-motion track in MP4/MOV with ordinary sample tables. Fragmented camera-motion tracks use
the camera-relative view. **Auto** uses the selected track's projection and panorama crop, including older MP4
files whose 180° coverage is recorded as a crop. Without supported metadata,
it also recognizes filenames with explicit coverage and packing, such as `clip_VR180_8K_SBS.mp4`
and `clip_360_TB.mp4`. Choose **180°** or **360°** and set **Stereo Layout** for other equirectangular
sources. **Ordinary View (2D)** shows the packed picture. The **VR** button in the playback controls opens the
same menu. When the transport uses **More Playback Controls**, choose **VR Viewing Options** there.
In VR, a wide transport also shows direct **180°** and **360°** buttons, Reset View and
Switch Eye for stereo. In narrower windows the menu keeps those actions reachable.

Drag the picture to look around. Hold ⇧ and drag up or down to raise or lower the viewer while keeping the same
viewing direction and zoom. **VR → Viewer Height** shows the offset relative to the estimated recording height.
At **−50%** the viewpoint is halfway down to the assumed ground plane. Use **Reset Height** to return to the
recorded view at **0%**. The adjustment assumes a level floor below the world horizon and a distant background above it.
Hold ⌥ and drag horizontally to tilt the horizon. **Level Horizon**
removes the tilt while keeping the viewing direction and zoom. Pinch, ⌘+scroll, right-button drag,
and ⌘= / ⌘− change the field of view around the center. Press ⌘0 to reset the viewing direction, tilt,
height and zoom. Scrub, step and seek while looking in the same direction. Choose either eye for stereo sources.
FrameScrub restores the format, viewing angle and height
when you resume a file, library scene or web item with a stable identity. A direct stream can restore
its view while the same player window is open. Each gallery item without a stable ID starts with its own view.
In a virtual cut, returning to a source restores that source's view.

| Default key | VR command in `input.conf` |
|---|---|
| ⌃⌘0 | Auto detection (`vr-auto`) |
| ⌃⌘1 | 180° projection (`vr-180`) |
| ⌃⌘2 | 360° projection (`vr-360`) |
| ⌃⌘3 | Ordinary view (`vr-ordinary`) |
| ⌃⌘4 | Switch eye (`vr-next-eye`) |
| ⌃⌘5 | Toggle camera stabilization (`vr-stabilization`) |
| ⌃⌘6 | Level horizon (`vr-level-view`) |
| ⌃⌘7 / ⌃⌘8 | Raise / lower the viewer by 5 percentage points (`vr-shift-up`, `vr-shift-down`) |
| ⌃⌘[ / ⌃⌘] | Tilt left / right by 5° (`vr-tilt-left`, `vr-tilt-right`) |

These keys can be changed in **Settings → Key Bindings**. The VR menu displays the effective bindings.
The vertical field of view starts at 60° and can go from 20° to 140°. VR uses the same **Scaling on screen**
setting as 2D. **Automatic** and **MetalFX** can use MetalFX for enlargement. For reduction, all quality
modes sample the perspective at higher resolution within the render budget, then use Lanczos to smooth
fine detail and diagonals. **Bilinear** projects directly at the display size.

The timeline hover picture follows the current direction, while the filmstrip faces forward.
**Save Frame** and **Copy Frame** use the current view. **Export A–B Frames** takes one view at
confirmation, then uses it throughout the range. At `1×`, the saved view has the same backing-pixel
dimensions as the visible video. Choose **Source Picture** in the range dialog to export the packed
source. Sharpness, blur and duplicate filters assess the picture selected for export.

### Video pages, galleries, and streams

Use **File › Open URL…** for a video page, gallery, or direct HTTP(S) media
address. The current video stays in the player while FrameScrub looks for a
stream and connects. Click the progress message, press Esc, or select
**File › Cancel Opening URL** to cancel. On failure, use **Try Again** or
**File › Retry Opening URL**. When a stream breaks, **File › Reconnect Stream**
opens it again at the last displayed frame and restores the prior playback state.

FrameScrub tries installed `yt-dlp` for video formats, then `gallery-dl` for
video items. It searches PATH and standard Homebrew and MacPorts locations.
On Homebrew, install the tools with `brew install yt-dlp gallery-dl` or update
them with `brew upgrade yt-dlp gallery-dl`. Some pages need only one tool.
This feature targets public, seekable media. Sites that ask for sign-in produce
a separate error. FrameScrub uses the tools' default configuration without
importing browser sessions.

If a page offers several videos, choose one. **Open Recent** keeps an entry per
video with a stable identity. On reopen, FrameScrub resolves a fresh stream for
the same video and restores its saved position and marks. If the video is
missing, the app offers to open an available item as a separate video.
**Clear Menu** removes the recent entries. Positions and marks remain saved.
FrameScrub keeps temporary media URLs in the current session. Direct HTTP(S)
and HLS links do not create page history or resume entries.

**Settings › General › Prefer higher video bitrate** is on by default. It ranks
formats by resolution, frame rate, then video bitrate. Turn it off for
yt-dlp's default order on the next open (`prefer-stream-bitrate=no`). **Info**
shows the selected video format and its advertised video bitrate when reported
by the extractor. This number is separate from the bitrate measured by the
decoder or reported by the container.

#### Open from another app

Call the registered macOS handler with a percent-encoded URL, for example
from a launcher, a browser extension, or a script.

```sh
open 'framescrub://open?url=https%3A%2F%2Fexample.com%2Fvideo%3Fv%3D42&t=12.5'
```

The `url` value may be a page or a direct HTTP(S) stream. Optional `t` and
`seg` use the same seconds and segment syntax as file links. In JavaScript,
construct the value with `encodeURIComponent(sourceURL)`.

From a configured FrameScrub plugin, use the bridge:

```js
await window.framescrub.request("open", { page: "https://example.com/video?v=42", t: 12.5 });
await window.framescrub.request("open", { url: "https://example.com/clip.mp4" });
```

Use `page` for extraction and optional gallery selection. Use `url` for direct
media, including endpoints without a filename extension. The request resolves
when the stream is prepared, or rejects with an error if opening fails or is
cancelled. Existing
`path` and `scene` calls use their established routing.

### HLS video

Use **File › Open URL…** with a direct HTTP(S) `.m3u8` URL for a finished VOD.
The player chooses one variant, plays its audio, and uses the decoded-frame
cache for scrubbing. A jump outside that cache decodes forward from a keyframe
and can reuse downloaded segments during the same open. The timeline uses the
stream's nominal frame rate. This release targets constant-rate, unencrypted VOD.

For scenes opened from Stash, the filmstrip can fill distant cells from the
server's generated VTT and sprite image. Ready playback pictures take priority.

### Network files

Seeking stays quick on high-bitrate files from network volumes (SMB/NFS/AFP):

- Every file opens in the background: the window stays responsive while a share answers (or while macOS asks
  whether FrameScrub may read a network volume); "Opening <name>…" shows when it takes longer than 0.3 s.
- All decoders of a file (forward, backward, seek-bar thumbnails, audio, export) read it through one cache of
  2 MiB blocks (`read-cache`): each block crosses the network once, and sequential reading (playback, export)
  loads the next ~3 s ahead. Under memory pressure this budget is cut like the frame cache.
- The exact frame index of MP4/MOV/M4V files comes from the file header in a fraction of a second. Other
  formats (MKV, WebM, TS, …) are scanned in the background, pausing while a seek waits for its frame; a scan
  longer than a second shows "Indexing N%". Seeks to keyframes (`seek-mode=keyframe`) work meanwhile.
- **Network mode** (`network-mode`, General tab > Network volumes; `auto` applies it to files on a volume that is not local
  and to `http(s)` addresses; the stats panel's Read line says "network mode"). On a share that delivers a few MB/s every
  reader divides the same bandwidth, so playback gets what the others leave. In this mode: only the playing reader reads
  ahead, and ~40 s of video instead of 3 s (the read cache is at least 512 MiB), which rides out the seconds-long stalls
  shares have; the seek-bar preview, the black-bar sampler and the backward decoder read only the blocks they need; the preview
  starts the first hover thumbnail immediately. Further cold previews start at most once per 250 ms by default.
  On mounted network volumes, automatic mode measures ordinary 2 MiB reads as you use the player. Responsive
  sequential reads and seeks with headroom for the current video shorten hover and visible filmstrip intervals
  to 125 or 62.5 ms. Recent opens on the same mount share these measurements. A slow read or foreground demand
  can restore the longer interval. Forced gentle mode and HTTP use 250 ms. Before you hover, the folded
  filmstrip prepares one screenful of thumbnails for a mounted file, including during playback. It waits for
  foreground frames and gives playback a 250 ms break after a thumbnail takes at least 250 ms. Auto aspect checks the first available
  8-bit SDR NV12 picture for sharp, symmetric black borders without a new file read. A check across 4 keyframes
  (instead of 10) starts after 20 s and can revise or remove the initial crop. While paused,
  FrameScrub keeps 8 s of decoded frames above the playhead and 3 s below (not what the whole `cache-size` holds), so
  the file is not read for frames nobody asked for. `FRAMESCRUB_READ_TRACE=<file>` logs every read of the file by reader.
- With a key held, the picture follows the seeks with the frames that are ready on the way; the backward
  decoder starts 250 ms after a jump, once the frame you jumped to is shown.
- Frames nothing refers to are not decoded when they would be thrown away: in the run-up from a keyframe to an
  exact seek target, and when fast scrubbing has already moved past them. With B-frames this is about half the
  work, so long GOPs land sooner and a 4K H.264 file keeps up with scrubbing at ~240 frames per second.
- `hwdec=auto` (General tab > Video decoding) decodes H.264 and HEVC (MP4, MOV, MKV) through FrameScrub's own
  asynchronous VideoToolbox session, paused, scrubbing and playing alike. FFmpeg's VideoToolbox hwaccel waits for
  every frame (4K H.264 at ~150 fps on an M4 Max); keeping several frames in flight gives ~640 fps for 4K H.264 and
  ~730 for 4K HEVC, close to FFmpeg's software decoder (~820 / ~650) at ~0.4 ms of CPU per frame instead of ~13.
  Other codecs use FFmpeg's hwaccel where VideoToolbox has one, else software. If VideoToolbox cannot open a file
  or fails in the middle of it, decoding goes on in software from the same frame. `yes` is the same as `auto`;
  `no` decodes everything in software. The stats (`i`) show the decoder: `h264 (VideoToolbox)`,
  `av1 (FFmpeg VideoToolbox)` or `h264 (software)`.
- `i` adds three lines: `Seek:` (last seek and the median of the last ten), `Read:` (MB read from the file,
  share of reads served from the cache, current rate) and `Index:` (`container`, `scanning N%`, `scan` or
  `approximate`).

### Everything search

Release builds include Everything search in Home. Enable the Everything HTTP server on the Windows computer
holding the index, then save its address and any credentials in Network Everything for macOS. Add path mappings
there so FrameScrub can open the same files and folders from your Mac. [Network Everything setup](https://github.com/ampire5/EverythingMac#connect-to-a-server)

Select **Everything** in Home’s sidebar and enter a search. Open a video result to play it, or open a folder
result to browse it in File View.

For folder results directly in the tree, show the sidebar and press **Shift-/** or choose **Everything**
in the folder search field. **Size** shows the largest indexed folders first. Click again for the smallest.
The second line shows the parent path and the size supplied by the index. A dash in Size order means
the server supplied no size. The sidebar shows up to 100 distinct mapped folders from one result page.
Use ↑ and ↓ to choose a folder, Return to open it or Escape to return to the tree. Plain **/** searches
only the loaded branches and does not contact Everything.

### Stash

With `stash-url` set (Settings → Stash), Home's sidebar gets **Stash › Library**: the
[Stash](https://github.com/stashapp/stash) WebUI in the window, made the first time you go to it (a launch with a
file never loads it) and kept, so going back finds the same page.

- On a scene's page the Stash player is replaced by the scene's cover with ▶ and the file's path; ▶ opens the file in
  FrameScrub **straight from its share**, not as a stream. Drive letters go to the PC's admin shares mounted on this Mac
  (`S:\Media\a.mp4` → `/Volumes/S$/Media/a.mp4`, the server most `?$` shares come from), `\\server.local\share\…` to that
  share (`.local` and case do not matter). A share that is not mounted is mounted as the Finder would (password from
  the keychain). Rules in `stash-path-map` (`stashPrefix=localPrefix;…`) come first.
- It starts where FrameScrub left the file, else at Stash's resume point.
- The title and the OSD name the scene (`Title — Studio · date`), and the stats panel (`i`) gets a Stash section
  with its details: performers, tags, rating, plays, watched time, resume point, markers, StashDB ids, description…
- Opened from a Stash list (a filter, a performer, a tag, a search), `<` `>`, PgUp / PgDn and autoadvance go through
  that list in its order, across its pages; "End of the Stash list" at its end. A scene opened without a list steps
  through its folder.
- ⌘W or the ‹ Stash button in the top left corner goes back to the same Stash page.
- In the Stash page the browser keys work: ⌘[ / ⌘] (and ⌘← / ⌘→ outside text fields) back and forward, ⌘R reload,
  the mouse's back and forward buttons, and a two-finger swipe. Stash's own keys are listed by `?` on its pages.
  Links to other sites open in the default browser.
- Watched time, the resume point and plays go back to Stash as Stash's own player sends them (Stash's
  `trackActivity` and `minimumPlayPercent` are followed).
- ⌘⌫ asks, then has Stash delete the scene, its file and its generated files; the next scene of the list opens.
- **Check** in Settings → Stash asks Stash for its version and shows where its first scene's file is on this Mac.
- A file on no share this Mac can reach (no mount, no rule, or the share will not mount) plays as **Stash's stream**
  (`<stash-url>/scene/<id>/stream`, read with Range requests like a file, the API key sent along). `stash-stream=never`
  fails instead as before; `always` streams every scene. The plugin bridge's `fileopened` and `info` say which with
  `source: "file" | "stream"`; for a stream `fileopened` gives the URL as `url` and `path: null`, and `info` adds
  `url`.
- A Stash stream opens in the background: the previous file stops at once, "Opening the
  stream…" shows until it plays, and the window stays responsive. Another open or ⌘W abandons it. Its bytes are used
  as they arrive, so it plays once the start of the file is in, not after a whole 2 MiB block.
- `framescrub://open?scene=<id>&t=&seg=` opens a scene by its Stash id: the file paths are asked of Stash, then found
  on the shares (or streamed) as for ▶. A plugin page's `open({scene})` without `paths` does the same.

### Sharp frames

"Only sharp frames" in the `S` sheet keeps, of every N frames (or 1/F s, or each frame with "All frames"), the
one with the most fine detail, and skips it when it is still blurrier than `export-sharp-threshold` % of the
median of the `export-sharp-neighbours` windows around it — a shaken or out-of-focus stretch leaves no file,
a dark scene is only compared with its neighbours. One pass over the range, as without it. `i` shows
"Sharpness: N" of the shown frame to help choose the threshold.

### Colour memory

Auto colour and vibrance are remembered where they were changed, as in Loupe: `c`, `v` and the strength step
(MX panel + wheel) set them for the open file only; the next video of the folder keeps its own. Each of
`auto-color`, `auto-color-strength`, `vibrance-on` and `vibrance` is taken from the first of: the file, its folder,
the nearest folder above it that has the key (on a share, not above `/Volumes/<share>`), `framescrub.conf`, the
built-in default. ⌥C / ⌥V save what is on screen for the folder (its subfolders inherit it), ⇧C / ⇧V make it the
default in `framescrub.conf`; values below that would now be the same are dropped, so the picture never changes on a
save. Playback > Colour has the same and Reset File Colour / Reset Folder Colour (enabled when there is something to
reset). Settings > Colour edits the defaults; a row whose key the open video or its folder sets shows that level
(«This file», «This folder», «Folder <name>») with «Use Default», which drops it there. A file's values are kept in its entry in
`~/Library/Application Support/FrameScrub/positions.json` (also with `resume-playback=no`), the folders' in
`~/Library/Application Support/FrameScrub/folder-colors.json` (up to 1000 folders, the least recently changed
dropped first); nothing is written next to the videos. Renaming or moving a file or folder loses its colour. Saved
and copied frames (`save-color=yes`) get the file's colour.

### Image quality

- On a large monitor the frame is enlarged with MetalFX (Lanczos when MetalFX is unavailable, bilinear with
  `scale=bilinear`) and reduced with Lanczos (bilinear with `scale=bilinear`). `i` shows "Scaling: …" (the scaler in use) and "Skipped frames: N".
  Skipped frames includes source frames bypassed during continuous 1× playback and delivered pictures
  replaced before Metal submission. The count resets on open and measures frame numbers, independently of
  screen refresh intervals or repeated imagery in the file.
- HDR video is tone-mapped to the display: on a screen without HDR headroom it is shown as SDR.
- Apple low-latency Super Resolution (`ll-sr=auto|1.5|2|4`, off by default) processes native SDR frames,
  including paused frames. Automatic selects a supported factor for the window size; any remaining enlargement
  uses the screen scaler. Unsupported sizes/factors keep the original, with the reason shown in Picture stats.
  There is no source downsampling to meet the model's size limit. HDR bypasses these effects.
- Apple low-latency interpolation (`ll-interpolation=2|4`, default 1/off) creates intermediate pictures only
  during forward playback at normal speed, using the next consecutive cached frame and the existing playback
  clock. Interpolation does not change source frame numbers, scrubbing, audio, or saved frames. Missing or late
  results show the original. Match display refresh uses original pictures. Display settings and View > Apple
  Low Latency control both effects.
- `temporal-noise=yes` enables Apple's Temporal Noise Filter at native resolution, including supported 4K and
  10-bit HDR. The default `temporal-noise-mode=paused` processes after the frame stays still for 120 ms;
  `always` also attempts playback processing, which currently misses 4K presentation deadlines. Strength is `temporal-noise-strength=0…1` (default 0.5). It uses up to one previous and two next cached
  original frames; at least one reference is required. On pause or after scrubbing it refines once when a neighbor
  becomes available; it never starts another decoder or holds the clock. Missing/late/unsupported results keep the
  original. Noise reduction is not a dedicated deblocking algorithm and may smooth textures. Frame interpolation is
  explicitly bypassed while this experiment is enabled. Settings > Display or View > Apple Low Latency controls it.
- ⇧D (`toggle-deinterlace`) switches automatic deinterlacing on or off globally. Settings → Display
  → Picture → Deinterlacing method chooses Field Match (default), BWDIF Metal for
  interlaced motion, BWDecomb Metal for mixed material or YADIF Metal. Only Field Match can turn off
  use of the previous frame. All Metal methods need the previous and next frames in
  cache. Field Match covers missing neighbours and pending results, including while
  scrubbing. On pause the picture updates when the neighbours arrive. All three retain
  the source frame rate. Press `i` and check Picture → Deinterlacing for the active method. The artifact filter
  switch (`n`) leaves this setting alone. On interlaced sources automatic
  deinterlacing takes priority over Apple low-latency effects.
- `u` toggles Apple LL SR off/automatic; `U` cycles off/automatic/1.5/2/4. Additional scaling sharpening is
  bypassed for Apple-processed output to avoid sharpening twice.
- Colour correction (`v`, `c`) is applied on screen only, after HDR tone mapping and before scaling ; on a 4K frame it costs about 0.3 ms of GPU time per frame, and `c` analyses
  the frame once in ~0.1 s. Saved and copied frames keep the original colour unless `save-color=yes` (Display tab >
  Colour). The automatic adjustments do not include face balance or red-eye, which would carry one frame's skin
  tone onto every other. Of what `c` finds, `auto-color-filters` keeps the tone curve (`curve`, contrast),
  shadows and highlights (`shadows`) and/or its own vibrance (`vibrance`); `auto-color-strength` mixes the result
  with the original (0.5 = half the correction). Apple's analysis picks a weak vibrance (about 0.06…0.15 on
  typical 4K footage, against 0.5 for `v`); `auto-color-vibrance-gain` multiplies it (capped at 1), keeping it
  relative to how dull each scene is. Both apply at once to the correction already computed. `i` shows
  `Colour: …` (vibrance, auto strength, the frame it was computed from and its parts, and whether files get it;
  ` · file` / ` · folder` at the end when the file or a folder sets them).
  With `auto-color-interval=N` the auto colour (once on with `c`) is computed again in the background whenever the
  frame on screen is N seconds of video or more from the analysed one — every N s while playing, and at once after
  a jump to another scene — and the new correction fades in over 0.5 s. `auto-color-interval` does not recompute a paused frame. Saved
  frames get the correction in effect when they are saved; an A-B export keeps the one it started with.
  `c` is remembered for the file ([Colour memory](#colour-memory)). While it is on, every scene is checked by itself: shown
  frames (up to 30 a second) are compared with the previous one at 64×36 pixels, and a scene cut, a jump or the first
  frame of a file has the frame on screen 0.25 s after the last cut analysed in the background (so a dissolve is over,
  and fast scrubbing waits until it slows down). The correction is applied only if, in full, it changes that frame by
  at least `auto-color-threshold` (mean difference over R, G, B, 0…255; default 6, 0 = every scene); otherwise the
  scene fades back to its own colours. Above the threshold the strength ramps up with Δ: a scene at the threshold
  gets almost none, one at `auto-color-full` (default 12) or more gets the whole `auto-color-strength` (Δ 9 with the
  defaults: half), so scenes that barely need it are barely touched and nothing jumps at the threshold;
  `auto-color-full=0` gives the whole strength at once. Clean, contrasty footage usually measures 2…5, flat or washed-out scenes 7…15.
  The decision does not depend on `auto-color-strength`, `-filters` or `-vibrance-gain`, and a new threshold applies
  at once. Nearly black frames (a fade-in, a title on black) are skipped and keep the previous state; the frame on
  screen is tried again every second of video until it has a picture. `i` shows `Δ` and, when the scene is left
  alone, `needs none`. `c` itself analyses the frame on screen, whatever it is, and applies the same threshold.
- `save-scale` / `export-scale` set the size of saved frames (`s`, A-B export): a factor `1`, `2`, `4`
  (`name_x2.jpg`), `fit` (into the pixel size of the screen the window is on) or `width:N` / `height:N`
  (one side in pixels, `16…16384`). The aspect ratio is kept and the long side never exceeds 16384 px. Files that
  are not factors get the size in the name (`name_3840x2160.jpg`). Frames larger than the target are reduced with
  Lanczos; enlarged ones also use Lanczos. HEIC/PNG/TIFF keep HDR. Apple display effects do not alter exports.
- Under system memory pressure the frame cache budget is cut and restored afterwards.

Frames go to a folder named after the video, next to it. If that folder cannot be written,
they go to `~/Pictures/FrameScrub/<video name>/`.

### Media cache and thumbnail encoding

The disposable SQLite catalog opens on demand, queries only requested files and checks path, volume/device, inode,
size and modification time. A replaced file cannot reuse the old facts or picture. Missing fields in a completed
probe are remembered too. File Information… on a Home video card displays available card values immediately, then
reads the catalog and, when needed, the file off the main thread. Closing/switching the inspector cancels its pending
work. One bounded worker probes at a time; an in-flight filesystem read can finish on the operating system's schedule.

The default thumbnail codec is JPEG through ImageIO, quality 80 (shared photo/video measurement:
`docs/bench/2026-10-30-thumbnail-codecs.md`). Settings → Performance → Thumbnail storage exposes format, quality, poster/last-frame pixel sizes and the storage limit (16–65536 MiB, default 256). Changes take effect after relaunch. The equivalent UserDefaults are:
`thumbnail-format` (`jpeg`, `heic`, `avif`) and `thumbnail-quality` (10…100, default 80). An unavailable encoder falls
back to JPEG. These are application defaults, not keys in framescrub.conf. Cache keys include the actual format,
quality, dimensions and picture version. Different encoders' quality numbers are not interchangeable.
The same settings page shows image/metadata counts and disk usage. File → Clear Thumbnail Cache… clears image
payloads; Clear Media Cache… also removes disposable metadata. Clean Up Media Cache removes stale entries only on
currently mounted local volumes, skipping offline/network volumes. Explicit clears reclaim database space in bounded
steps. All commands keep viewing history, positions, marks, loops and colour settings.

No old JSON or JPEG cache is imported or automatically deleted. After verifying the new version, the obsolete
JPEGs under `Application Support/FrameScrub/thumbnails` and its `posters` subdirectory, plus `facts.json` and any old
`durations.json` there, can be removed. Keep `positions.json` and its `.lock` coordination file: they are user state, not obsolete cache. The JSON contains user positions, marks, loops and colour
settings. Its optional `lastViewedAt` records actual displayed player frames, independently of colour edits or the resume-playback switch. The first visible displayed frame is queued for a utility write; later observed frame times are saved on leaving. Returning from Home or revealing an occluded player records another actual visit even when paused. Hidden or minimized rendering does not count. Closing a video hidden behind Home does not invent a new viewing time. File rows expose this separately as Last Viewed; absence stays unknown. Old user
records stay readable and do not invent viewing times from their update dates.

### Experimental Filter Lab (SDR)

View → Experimental Filters contains independent anti-ringing (luma/edges, after MetalFX),
four-sample/two-pass deband, and chroma bilateral3×3/bilateral5×5/median3×3. All modes
default off. Strength controls and optional fixed output dither are in Settings → Display.
Enable Filters for This Video controls processing for the open video and keeps the shared filter parameters.
Split view keeps the original scaled image on the left and the processed image on the right. Presets include
Smooth Gradients and Combined Mild. Colour noise filtering is off by default
and in all presets; enable it manually when needed.
MetalFX anti-ringing is off in all presets and can be enabled manually.
HDR bypasses the lab.
These are spatial experiments, not guaranteed codec restoration or temporal noise removal.
See [implementation and measurements](bench/player-filter-lab.md).

Adaptive Gradients uses a local texture guard plus symmetric samples, with independent
threshold, radius and strength. Directional Cleanup filters small variations along a
locally selected direction and rejects strong color edges. Both are research-inspired
experiments, not reproductions of AdaDeband or normative AV1 CDEF. Modes remain spatial
and SDR-only; fine monotone texture can still be smoothed.

Cleanup order: deband and chroma filters run before the selected display upscaler, at its
input resolution. MetalFX anti-ringing and optional output dither run after scaling.
Threshold/radius therefore refer to scaler-input pixels for debanding. Split and Changed
Pixels compare final scaled images and can cost more than normal playback because they
also generate an unfiltered upscale. Red in Changed Pixels shows actual changes, not a
validated artifact detection mask. Reference Deband preset uses upstream threshold/radius/
iterations (0.765 RGB8 codes, 16 pixels, one iteration), strength 1, with grain disabled.

### Compact filter controls

N and the Forward side button in the Viewing mouse profile toggle experimental filters for the open video.
The panel and View menu show when it uses the default or has its own setting. Streams without a saved
identity keep their setting while open. Use **Use On as Filter Default** or **Use Off as Filter Default**
in the View menu to save the open video's switch as the default. Shift-N, Shift-Forward and Shift-clicking
the panel checkbox do the same. A successful save returns the open video to the default if its setting
is still current.
Hold Forward and turn the vertical wheel to change Overall effect by 5 percentage points per notch
(`add artifact-strength ±0.05`). Option-N opens the Filters tab in the shared side slot. The commands
are remappable (`toggle-artifact-filters`, `save-artifact-filters`, `toggle-artifact-filter-panel`).
The panel, View menu and Settings share comparison and filter parameters across videos. Use **Show Processed**
beside Compare to end a comparison, including Bypass filters. Both cleanup presets also turn filters on by
default. Sliders commit on release.

Start with Adaptive Window, strength 0.5, threshold 9, radius 24, texture protection 1.
It shrinks its neighbourhood near colour changes and protects local alternating detail.
Adaptive Samples uses four distant samples with the same local texture guard and may
leave more banding. Four Samples omits that guard; Two Passes repeats smoothing and can
remove more weak detail. libplacebo Logic is a separate thresholded-sampling alternative,
without the explicit texture guard, and is not bit-exact mpv. Its starting threshold is
0.765, radius 16, strength 1, one iteration. Threshold numbers are not interchangeable
measures of effect strength across algorithms. The starting-settings button resets the controls used by
the selected debanding method. Switching methods preserves your values.
No mode is universally best. Earlier controlled/real-clip comparisons favour mild Window
as the starting point, not as a proven best filter for every scene.

`preview=no` disables the floating hover picture only. Filmstrip thumbnails remain
available and are loaded under their existing visibility/foreground-work gates.

The Filters slot panel groups the controls for Compare, Deband, Colour Noise, Edge Cleanup and Grain.
Controls for inactive methods are dimmed. Their help names the methods that use them. Colour Noise
and Edge Cleanup strengths remain available from Off because a positive strength enables the filter.
Raising Edge Cleanup strength from Off selects Coherent edges, which requires MetalFX upscaling.
Directional cleanup works with any scaler. Numeric fields accept exact values. Invalid input restores
the last accepted value.
Mild/Strong Cleanup buttons preserve grain and dither, enable processing, and select processed
comparison. Both disable MetalFX anti-ringing. Strong uses Window strength .95, threshold12,
radius32 and texture protection1. Mild uses Window .5/9/24. Both disable colour noise filtering. These are stronger settings of existing shaders, not a new restoration model.

## Virtual cuts

A configured plugin can list cuts in File View. Open a card to play its
ranges on one timeline. Use the seek bar or ⌘G for a time in the cut.
The filmstrip opens in overview mode, with a divider at each join and
the current fragment number next to the cut time. Hover over the strip
to see the fragment number, cut time and original time range. A source editor can
mark ranges on the original's own filmstrip with unlocked segments.
Previous and Next move between ranges. The A–B action toggles looping
the whole cut. On a missing source, Return retries and Next skips.
The cut remembers its own position. The card's **Edit Cut** action
returns to the plugin editor.

Click a fragment number on the filmstrip to select its row in the
editor. **Edit This Fragment** in the timeline's context menu works
where numbers are too close to display. With a supporting editor,
**Show original context** opens the source at the selected frame.
Drag either amber handle at the bottom of the filmstrip to adjust
the selected fragment. The picture follows the handle. Escape cancels
the drag. **Save cut** saves the draft, and **Return to cut** loads
that revision and keeps the frame when it still belongs to the fragment.

### Provider contract

A page loaded from a configured plugin slot calls
`framescrub.cutCatalog({id, title, endpoint})`. The endpoint is an HTTP(S)
URL on the page's own origin. A page can unregister with
`framescrub.cutCatalog(null)`. FrameScrub does not follow redirects. The
provider keeps its own authorization, analysis jobs, drafts, catalog
and revisions. Opening a card hands the player one snapshot of the
cut. FrameScrub resolves and validates the sources, owns the timeline,
caches and transport, and plays the snapshot even if the plugin
catalog becomes unavailable. A saved edit takes effect on the next
open. The plugin can still issue explicit player commands.

- `GET <endpoint>` returns up to 2,000 cards as an array of
  `{id, title, revision, duration}`. Card IDs contain only ASCII
  letters, digits, dashes and underscores. Durations are seconds.
- `GET <endpoint>/<id>` returns `{id, title, revision, ranges}`.
  Each range is `{id, source, start, end}`, with a stable range ID
  and a positive, exclusive time interval in seconds.
- `source` is `{kind, locator, version}`. Use kind `scene` with a
  configured Stash scene ID, `file` with an allowed absolute video path,
  or `stream` with an HTTP(S) media URL. Version is the lowercase
  OpenSubtitles fingerprint of the exact media bytes. A cut can hold
  up to 2,000 ranges. Intersecting ranges of the same source and
  version play once, at the first occurrence in the authored order.
- `GET <endpoint>/<id>/preview` returns a JPEG. Build a mosaic on the
  provider if a card has several representative frames.
- **Edit Cut** emits `editvirtualcut` with `{id}` to the registering page.
  `framescrub.openOriginalFragment()` opens the source at the current
  frame. `framescrub.returnToVirtualCut()` returns to the cut.
- In original context, `framescrub.cutEditRange(rangeID, start, end)`
  shows handles for one authored range. Call `framescrub.cutEditRange()`
  to clear them. A completed drag emits `cutedgecommit` to the owning
  editor with `{rangeID, edge, frame, time}` in source coordinates.
  The editor applies it to its draft and decides when to save.

### Live analysis providers

For an opened original file, `fileopened` and player state include an opaque
`sourceID`. A configured plugin can call
`await framescrub.analysisSourceVersion(sourceID)` to get the open file's
OpenSubtitles fingerprint and match it to the provider's result.

`framescrub.analysisTimeline(sourceID, snapshot)` updates the analysis
layer. A snapshot contains `{jobID, covered, fragments}`. Set the optional
`running` boolean while a job is pending. While the video window is visible,
the host sends `analysisrefresh` with `{sourceID}` to the owning page. The page
can poll the provider in response, even when its panel is hidden. Coverage is a list
of `[start, end]` pairs. Findings are `{id, start, end, refined}` objects
with stable IDs. Times are seconds on the original, and each list can hold
up to 2,000 entries. Pass `null` to clear the layer. A source change also
clears it and retires the source ID.

A click on a finding emits `analysisfragment` with
`{id, refined, start}` to the page that published the layer. The plugin
can select its row and seek. The layer and the existing segment playback
commands are independent, so coverage can advance while the user watches.
