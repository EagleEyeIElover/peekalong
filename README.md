# Peekalong

A small Mac screen recorder whose view gently follows your cursor.

Press Record, do the thing, press Stop. Peekalong eases in where your cursor settles, follows it, and eases back out when you pause. Then save an MP4, or adjust it first.

![A synthetic demo: the view eases in as the cursor clicks two targets](docs/demo.gif)

> **Early version.** The zoom, editor and export are covered by tests. Live recording has had little real use so far, so try a short one before relying on it.

## What it does

- Records a display or a single window, with optional microphone and Mac audio
- Zooms in where the cursor settles, clicks or keeps working, in three strengths
- Smooths and redraws the cursor, with six styles and any size from half to triple
- Keeps every recording in a library you can search, rename and reopen
- Lets you trim, move, resize, add or remove zooms, and set a frame and backdrop
- Saves an MP4, or copies it ready to paste
- Keeps the original, so every edit can be changed later

There are no accounts, uploads or analytics. Peekalong makes no network connections.

## Install

You need macOS 14 or later and Xcode 16 or later. There is no ready-made download yet.

```sh
git clone https://github.com/EagleEyeIElover/peekalong.git
cd peekalong
scripts/bundle.sh
open dist/Peekalong.app
```

macOS asks for screen recording permission the first time. Turn Peekalong on, then choose **Reopen**.

If you have no Apple Development certificate, the app is signed ad hoc and macOS asks again after each build.

## Use

Click the pointer icon in the menu bar, choose your settings and press **Record**. **⌃⌥R** starts and stops from anywhere.

Open the **Library** from the same popup.

Recordings are kept in `~/Movies/Peekalong`. Each is a folder with the raw movie, a text log of cursor activity and your edits. The log notes *when* keys were pressed, so a zoom can stay open while you type. It never notes which keys.

## Develop

```sh
swift test --parallel
swift run peekalong-cli fixture /tmp/demo.peekalong
swift run peekalong-cli render /tmp/demo.peekalong /tmp/demo.mp4
```

To see why a recording zooms when it does, run `peekalong-cli inspect <recording>`. To measure how well the view follows a cursor log, run `peekalong-cli score <events.txt> <seconds>`.

The CLI makes and renders a synthetic recording, so most work needs no screen permission. The [plan](docs/PLAN.md) explains the design and the camera rules.

## Licence

[MIT](LICENSE). Peekalong is an independent project, not affiliated with any other screen recorder.
