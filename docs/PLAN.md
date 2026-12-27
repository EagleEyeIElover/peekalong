# Peekalong plan

A small Mac menu bar recorder whose view gently follows your cursor. Press Record, do the thing, stop, save.

This is an independent, clean-room project. It is based on publicly documented behaviour of screen recorders in general. It uses no code, assets, text or interface designs from any commercial product.

## Scope

**v1**
- Popup: source (display or window), zoom strength, microphone, Mac audio, Record
- Stop control while recording, with no counter on screen, plus a global shortcut
- Option to leave the menu bar and Dock out
- Zooms generated from where the cursor settles, clicks and works
- Redrawn, smoothed cursor
- Editor: clips you can split, trim, copy, reorder, speed up and mute, with undo; zooms; captions; showcase; cursor, frame and backdrop; save as MP4 or copy

Clips are pieces of the original recording laid end to end. Zooms, captions and the cursor stay in the original recording's time, and `TimeMap` converts between that and the finished video, so moving a clip carries everything with it.
- Library: search, rename, reopen, move to Trash
- Recording written continuously, so a crash loses little

**Later:** area capture, GIF, zoom on a fixed point, portrait output, pause, notarized builds.

**Not planned:** accounts, cloud, AI, captions, webcam, music, annotations, multitrack editing.

## How it works

1. **Capture.** ScreenCaptureKit records the screen *without* a cursor to `raw.mov`. Cursor positions, click times and key-press times (never which key) go to `events.txt`. Everything shares the host clock.
2. **Plan.** `AutoZoom` turns events into a list of zoom segments. This list is what the editor edits.
3. **Camera.** `CameraTrack` precomputes the whole camera path at 120 Hz. The future is known, so the camera anticipates instead of chasing.
4. **Render.** One custom `AVVideoCompositing` compositor draws both the preview and the export, so they match.

### Camera rules

- Position is stored as an anchor from 0 to 1 per axis, not as a centre. Every anchor is in bounds at every scale, so the view can never leave the screen and never needs a clamp that would cause a jolt.
- Zooms are short: in as the cursor arrives or clicks, out about a second after it stops. Travelling never zooms by itself.
- Circling, underlining, going back and forth over or selecting something also zooms. The view then rests on the middle of that thing instead of chasing the cursor around it. One loop counts, as do three strokes; going somewhere and back doesn't, nor does anything wider than 40% of the screen.
- Clicks always earn a zoom. Pauses only do when the view has been wide for a moment, so zooms don't run together.
- Clicks close in time keep the view in and pan. Distant clicks with time between them go wide for the trip. Typing after a click keeps the view in.
- Rushing back and forth across the whole screen keeps the camera out.
- The camera holds still while the cursor is near the middle, then centres on where it is about to settle.
- If a jump is too long for the view to hold the cursor, the zoom eases out just enough.
- The drawn cursor is averaged over a wide window with no lag, and returns to its true path around clicks and drags.

The first version waited mostly for clicks and cut the zoom whenever the cursor moved quickly. On the first real recording it reached only 1.25× of a planned 1.5×, which is why it was replaced. The second stayed in for as long as the cursor kept busy, which became one endless zoom.

## Layout

| Target | Contents |
|---|---|
| `PeekalongCore` | Models, event log, zoom planning, camera and cursor tracks. No UI or media code |
| `PeekalongMedia` | Capture, renderer, exporter |
| `Peekalong` | Menu bar app and editor |
| `peekalong-cli` | Headless fixture and render, for tests |

## Main risks

| Risk | Answer |
|---|---|
| Truncated or failed recordings | Fragmented movie writing, one idempotent stop path |
| Static screens yield too few frames | Repeat the last frame periodically; render at a fixed rate |
| Audio, video and cursor drift | One host clock for everything |
| Preview differs from export | One renderer |
| Jittery or lost cursor | Property tests over random cursor paths |
| Screen permission lost on rebuild | Sign with a stable identity |
