# Peekalong plan

A small Mac menu bar recorder whose view gently follows your cursor. Press Record, do the thing, stop, save.

This is an independent, clean-room project. It is based on publicly documented behaviour of screen recorders in general. It uses no code, assets, text or interface designs from any commercial product.

## Scope

**v1**
- Popup: source (display or window), zoom strength, microphone, Mac audio, Record
- Timer and stop control while recording, plus a global shortcut
- Zooms generated from clicks and from the cursor working in one area
- Redrawn, smoothed cursor
- Editor: preview, trim, move/remove/add zooms, frame and backdrop, save as MP4 or copy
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
- Limits are eroded over a time window, then smoothed with a kernel of the same width. The smoothed path therefore still respects the limits, and the cursor stays in view.
- The camera holds still while the cursor is inside a central dead zone.
- Broad, sustained movement keeps the camera zoomed out.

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
