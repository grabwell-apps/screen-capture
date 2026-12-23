# Grabwell Capture

A free menu bar app for the Mac (macOS 14 or later): screenshots that are on the clipboard and in a file the moment
you let go, text grabbed from anything on screen, and screen recordings in small files. Our own design and code.
It can also use ShareX custom uploader files (`.sxcu`) to send captures to your own services.

| Shortcut | What it does |
|---|---|
| ⌃⇧4 | Capture an area (drag) or a window (click); Space for the whole screen |
| ⌃⇧3 | Capture the screen under the pointer |
| ⌃⇧2 | Grab Text: the text in an area goes to the clipboard |
| ⌃⇧5 | Start recording an area, window or screen; again to stop |

## Build and test

```sh
./scripts/build-app.sh      # → build/Grabwell Capture.app (signed with the Grabwell Utilities certificate when present)
./scripts/selftest.sh       # unit tests + off-screen self-test (private pasteboard, scratch settings, temp folders)
"$(swift build --show-bin-path)/MacApp" --snapshot /tmp/snap   # Settings and Getting Started drawn to PNGs
"$(swift build --show-bin-path)/MacApp" --shrink file.mov      # Shrink a Video from the command line
swift scripts/encoder-trial.swift in.mov outdir 120           # compare encoder settings on a real recording
```

The product name and identifiers live only in `branding.env`. Builds run with `nice` and at most 2 compiler jobs.

## Install

Download the dmg from [Releases](https://github.com/grabwell-apps/screen-capture/releases) and follow
`INSTALL.txt`. The app isn't signed with an Apple Developer ID, so the first time you open it, use System Settings ›
Privacy & Security › "Open Anyway".

## Layout

- `Sources/CaptureCore`: no interface: settings (stored as one JSON value, missing keys take defaults), file name
  patterns, recording presets and size estimates, reading order for recognised text, area geometry.
- `Sources/MacApp`: the menu bar app. `AppController` (menu, shortcuts, capture flow, recording),
  `SelectionOverlay` (area chooser on frozen screens), `AfterCapture` (clipboard, file, sound, preview),
  `TextGrab` (Vision), `Recorder` (ScreenCaptureKit → AVAssetWriter), `Shrinker`, `Clipboard`, `Toast`,
  `SettingsWindow`, `WelcomeWindow`, `System` (everything that reaches outside the app; recording-only in tests).

## Licence

MIT: see `LICENSE`. Changes are listed in `CHANGELOG.md`.
