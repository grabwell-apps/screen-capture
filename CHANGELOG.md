# Changes

## 0.1.0 (23 December 2026)

The first release of Grabwell Capture, a free menu bar app for the Mac (macOS 14 or later, Apple silicon).

- **Screenshots** copied to the clipboard and saved to a file the moment you choose the area (⌃⇧4), with a check that
  the copy worked. macOS's own ⇧⌘3 / ⇧⌘4 screenshots can be copied at once too.
- **Grab Text** (⌃⇧2): the text in an area, read on the Mac with no internet, goes straight to the clipboard. QR codes
  and barcodes too; it says so clearly when nothing is found.
- **Screen recordings** (⌃⇧5) in small files: about 7 MB a minute for typical screen work, against about 200 MB with
  macOS's recorder. Crash-safe, with pause, GIF, sound only, camera bubble, clicks and keys. Shrink a Video makes
  existing recordings smaller.
- Capture history, an annotation editor, backgrounds and hiding sensitive information, colour picker, measure, QR and
  image tools.
- A recording editor: trim, cut, speed, automatic zoom where you clicked, backgrounds, export.
- `grabwell-capture://` commands for scripts and Shortcuts; uploads to your own services (ShareX `.sxcu` files),
  S3-compatible storage and link shorteners. Nothing is uploaded until you choose where.
