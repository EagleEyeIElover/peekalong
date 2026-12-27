# Peekalong

A small Mac screen recorder whose view gently follows your cursor.

Press Record, do the thing, press Stop. Peekalong eases in as your cursor arrives somewhere or clicks, and eases back out once it stops. Then save an MP4, or adjust it first.

![A synthetic demo: the view eases in as the cursor clicks two targets](docs/demo.gif)

> **Early version.** The zoom, editor and export are covered by tests. Live recording has had little real use so far, so try a short one before relying on it.

## What it does

- Records a display or a single window, with optional microphone and Mac audio
- Zooms in briefly where the cursor stops or clicks, or when you circle, underline, go back and forth over or select something, in three strengths
- Smooths out wobbles and redraws the cursor, with six styles and any size from half to triple
- Keeps every recording in a library you can search, rename and reopen
- Splits, trims, cuts, copies, pastes, duplicates, reorders, speeds up and mutes clips, with undo for everything
- Writes captions from speech, on your Mac, in four styles and six animations. You can correct the words
- **Showcase** keeps what you zoomed in on clear and blurs, dims or adds noise to everything around it
- Lets you move, resize, add or remove zooms, set how close each one goes, or aim it at a fixed spot
- Can leave the menu bar and Dock out of the recording
- Sets a frame and backdrop
- Saves an MP4, or copies it ready to paste
- Keeps the original, so every edit can be changed later

There are no accounts, uploads or analytics, and nothing you record leaves your Mac. The first time you make captions in a language, macOS may download Apple's speech model for it.

## Install

**[Download Peekalong](https://github.com/EagleEyeIElover/peekalong/releases/latest/download/Peekalong.dmg)** for macOS 14 or later, on Apple silicon or Intel.

> [!IMPORTANT]
> macOS will warn people that it can't check the app. They need to go to System Settings > Privacy & Security and choose **Open Anyway**.

1. Open the download and drag Peekalong into Applications.
2. Open Peekalong. When the warning appears, choose **Done**.
3. Go to System Settings > Privacy & Security, scroll down and choose **Open Anyway**. You only do this once per version.
4. Turn Peekalong on under Screen Recording when asked, then choose **Reopen**.

The warning appears because the app isn't notarized by Apple yet.

After an update, macOS may ask for screen recording permission again. If Peekalong is already switched on there, remove it from the list and add it back.

Every download is built from this repository by [GitHub Actions](.github/workflows/release.yml).

## Use

Click the pointer icon in the menu bar, choose your settings and press **Record**. **⌃⌥R** starts and stops from anywhere. When you stop, the recording opens ready to edit.

Open the **Library** from the popup or the editor.

### Edit

Click anything in the timeline to select it, and its settings open on the right. The frame, backdrop and cursor are always below the clips. Drag a clip's edge to trim it or pull it back out, or its middle to move it. Pulling an edge over the next piece of the same recording takes that part from it, so nothing plays twice. To remove a part, split before and after it, then press Delete.

| Key | Does |
| --- | --- |
| Space | Play or pause |
| ⌘B | Split at the playhead |
| ⌘X, ⌘C, ⌘V, ⌘D | Cut, copy, paste, duplicate the selected clip |
| [ and ] | Trim the clip's start or end to the playhead |
| Delete | Remove the selected clip, zoom or caption |
| ⌘Z, ⇧⌘Z | Undo, redo |
| ← and → | Step a frame, or a second with ⇧ |

**Captions** need sound in the recording, so turn on Microphone or Mac audio first. macOS 26 gives the most accurate results.

**Showcase** is in the Zoom tab.

Recordings are kept in `~/Movies/Peekalong`. Each is a folder with the raw movie, a text log of cursor activity and your edits. The log notes *when* keys were pressed, so a zoom can stay open while you type. It never notes which keys.

## Develop

Building it yourself needs Xcode 16 or later, or Xcode 26 for the newer speech recognition. Using the download doesn't.

```sh
scripts/bundle.sh && open dist/Peekalong.app
swift test --parallel
swift run peekalong-cli fixture /tmp/demo.peekalong
swift run peekalong-cli render /tmp/demo.peekalong /tmp/demo.mp4
```

To see why a recording zooms when it does, run `peekalong-cli inspect <recording>`. To measure how well the view follows a cursor log, run `peekalong-cli score <events.txt> <seconds>`.

The CLI makes and renders a synthetic recording, so most work needs no screen permission. The [plan](docs/PLAN.md) explains the design and the camera rules.

To publish a version, push a tag such as `v0.4.0`.

## Licence

[MIT](LICENSE). Peekalong is an independent project, not affiliated with any other screen recorder.
