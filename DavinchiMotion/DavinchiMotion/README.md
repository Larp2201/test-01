# Davinchi Motion

A layer-based video editor for iPhone. Version 0.2.

## What's in this build

- Multi-layer timeline: video, image, text, rectangle and ellipse layers
- Alight-style layout: preview on top, a timeline with a fixed playhead in the centre, tools in the box at the bottom
- Drag a selected clip to move it, drag its white handles to trim, split at the playhead, duplicate, reorder, hide, mute, delete
- 2D keyframes on position, scale, rotation, opacity and the colour controls, with Linear, Smooth and Hold easing
- Colour: exposure, contrast, saturation, temperature and tint per layer
- Drag on the preview to move the selected layer, pinch to scale it
- Undo and redo, and autosave
- Canvas presets (9:16, 16:9, 1:1, 4:5), 24/30/60 fps, black or white background
- Export to MP4 at full resolution, saved to Photos and shareable

## Building the IPA

You never need your certificate for this. GitHub builds an unsigned IPA and Feather signs it on your phone.

1. Create a new repository on GitHub. Public repos get free macOS build time without a cap; private repos have a limited monthly allowance.
2. Upload everything in this folder, keeping the folder structure. On github.com: **Add file → Upload files**, then drag the folder contents in.
3. Check that `.github/workflows/build.yml` made it. Some systems hide folders that start with a dot. If it's missing, use **Add file → Create new file**, type `.github/workflows/build.yml` as the name, and paste in the file's contents.
4. Open the **Actions** tab. A build starts on every upload. You can also pick "Build IPA" and press **Run workflow**.
5. When it goes green, open the run and download **DavinchiMotion-ipa** at the bottom. It's a zip with the `.ipa` inside.
6. On your phone, unzip it in the Files app, then import the `.ipa` into Feather and sign/install it with your certificate.

## If the build fails

Open the failed run. The summary page shows a **Compile errors** box. Copy everything in it and paste it to Claude.

## Project layout

- `Sources/Model` – project, layers, keyframes
- `Sources/Engine` – renderer, custom video compositor, composition builder
- `Sources/Editor` – editor state, undo, playback, import and export
- `Sources/UI` – the screens
- `project.yml` – XcodeGen project definition
- `.github/workflows/build.yml` – the cloud build
