# Grabwell Capture

**Screenshots, text grab and screen recording for the Mac, free.**

Grabwell Capture lives in your menu bar and does three things quickly:

- **Screenshots that are ready at once.** Press ⌃⇧4, drag an area or click a window, and the picture is on your
  clipboard the moment you let go. It's saved as a file too, with no five-second wait.
- **Text from anything on screen.** Press ⌃⇧2 and drag over text in a picture, a video, a PDF or an app that won't let
  you select it. The text is on your clipboard, ready to paste. It's read on your Mac, with no internet needed.
- **Screen recordings in small files.** Press ⌃⇧5 to record an area, a window or the whole screen. A minute of typical
  screen work comes to about 7 MB, where macOS's own recorder writes about 200 MB.

<p align="center"><img src="docs/images/getting-started.png" width="520" alt="The Getting Started window: Screenshot ⌃⇧4, Grab Text ⌃⇧2, Record ⌃⇧5, Shrink a Video"></p>

[**Download the latest version**](https://github.com/grabwell-apps/screen-capture/releases/latest) · macOS 14 Sonoma or
later · Apple silicon

## Features

### Screenshots

- Copied and saved in one step: the clipboard is ready before the file is written. You can switch either one off.
- Choose an area with a magnifier and snapping to window edges, click a window to take just that window (with or
  without its shadow), or press Space for the whole screen.
- **All-in-One**: choose an area, adjust it with handles or the arrow keys, then take a screenshot, copy its text, pin
  it, scroll-capture it or record it from one bar.
- Scrolling capture for long pages and lists, a capture after a delay, all screens in one picture, and whole web pages.
- A preview in the corner that you can drag into any app, plus a capture history you can search, including the words
  inside your screenshots.
- Can also copy the screenshots you take with macOS's own ⇧⌘3 / ⇧⌘4 to the clipboard the moment they're saved.

<p align="center"><img src="docs/images/after-each-screenshot.png" width="560" alt="Settings: after each screenshot, copy it to the clipboard and save it to a file"></p>

### Editing and sharing pictures

- An editor with arrows, boxes, lines, pen, highlighter, text, numbered steps, blur, pixelate, spotlight, magnifier
  and crop. Every mark stays editable and every tool has a one-key shortcut.
- Backgrounds for nicer screenshots: gradients, padding, rounded corners, shadow, a watermark, and exact sizes for
  X, LinkedIn, Facebook, Instagram and YouTube.
- **Hide sensitive information** in one click: e-mail addresses, card numbers, IP addresses, keys and passwords. The
  blur is always strong enough that the text can't be read back.
- Pin any picture on top of your other windows, pick colours (with contrast check), measure anything on screen,
  make QR codes, and combine, split, resize or convert images, or remove a background.

### Text grab

- Reads text, QR codes and barcodes, and says so clearly when there's nothing to read.
- Keep the line breaks, join the lines into paragraphs, or put everything on one line.
- Teach it words to prefer (names, product terms), open a link it found, or send the text to Translate or a search.
- Grab text from a picture file, from the clipboard, or from a frame of a recording.

### Screen recording

- Small files from the start, plus **Shrink a Video** to make your existing recordings much smaller.
- Pause and resume, restart, or cancel. Recordings are crash-safe, so a power cut or crash doesn't lose them.
- Record a GIF, record sound only, or convert any video to a GIF.
- Show a camera bubble, ripples where you click, the keys you press, and draw on the screen while recording.
- Stops safely before the disk fills up, and keeps your Mac awake while recording.

### Recording editor

- Trim, cut out stretches, and speed parts up or slow them down (the sound keeps its pitch).
- **Automatic zoom where you clicked**, plus zooms you place yourself that follow the pointer.
- Backgrounds, crop and social sizes for videos, volume and mute, then export to MP4, MOV or GIF.
- Your edits are kept and come back the next time you open the recording.

### Automation and uploads

- `grabwell-capture://` links to start captures and recordings from scripts, Shortcuts or other apps.
- Upload to your own services (ShareX custom uploader `.sxcu` files work), to S3-compatible storage, or through a
  link shortener. The link is copied for you.
- Upload automatically after a screenshot or recording, or watch folders, but only when you set it up. **Nothing is
  uploaded until you choose where.**

## Getting started

1. Download the dmg from [Releases](https://github.com/grabwell-apps/screen-capture/releases/latest), open it, and
   drag Grabwell Capture into Applications.
2. The app isn't signed with an Apple Developer ID, so the first time, open it and then choose System Settings ›
   Privacy & Security › **Open Anyway**. `INSTALL.txt` on the release page walks through each step.
3. Allow **Screen Recording** when asked. Camera, Microphone and Accessibility are asked for only when you turn on
   the camera bubble, the microphone or showing your keys.
4. Look for the icon in your menu bar. Everything is there, and in Settings.

| Shortcut | What it does |
|---|---|
| ⌃⇧4 | Capture an area (drag) or a window (click); Space for the whole screen |
| ⌃⇧3 | Capture the screen under the pointer |
| ⌃⇧2 | Grab Text: the text in an area goes to the clipboard |
| ⌃⇧5 | Start recording an area, window or screen; press again to stop |

Every shortcut can be changed in Settings › Shortcuts. Settings also explains how to give ⇧⌘3, ⇧⌘4 and ⇧⌘5 over from
macOS if you'd like to use those keys instead.

## Privacy

Grabwell Capture has no account, no ads and no tracking. Text is read on your Mac. Nothing leaves your Mac unless you
upload it, or open a web service such as Translate yourself.

## Building from source

```sh
./scripts/build-app.sh      # builds "build/Grabwell Capture.app" (Swift 5.10+, Xcode command line tools)
./scripts/selftest.sh       # unit tests and an off-screen self-test
```

## Which app next?

Grabwell Utilities makes free Mac apps. Tell us which one you'd like next, or vote for other people's ideas, in
[app requests](https://github.com/grabwell-apps/app-requests).

## Licence

MIT: see [LICENSE](LICENSE). What's new in each version is in [CHANGELOG.md](CHANGELOG.md).
