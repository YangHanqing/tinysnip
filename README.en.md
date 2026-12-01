# TinySnip Minimal Screenshot

[简体中文](README.md) | **English**

A lightweight **native macOS** menu bar screenshot tool combining region and window capture, instant annotation, redaction, and on-device OCR.

Trigger the global shortcut to select a region or snap to any window, annotate on the spot with arrows, rectangles/ellipses, freehand brush, Chinese/English text, or frosted blur and mosaic redaction. Press `Enter` to copy the image, extract text with local OCR, or save as a PNG.

## Features

- **Region & Window Capture**: Launch from the global shortcut or menu bar. Hover highlights capturable windows for one-click selection, dragging starts free-form selection at any time, and selections can be moved or resized from 8 handles. Also includes "Capture Current Screen" targeting the display under the cursor.
- **Multi-Display & Mixed-DPI**: Each display is captured independently, preserving native pixel sharpness across Retina and mixed-DPI setups.
- **On-Spot Annotation**: Arrows, shapes (rectangle / ellipse; hold `Shift` for squares and circles), freehand brush, and text (full Simplified Chinese IME composition support and re-editing). Select, move, or delete individual annotations and undo changes with `⌘Z`.
- **Dual Redaction Styles**: Real-time frosted blur and pixel mosaic effects that can be mixed on the same screenshot with pixel-identical export.
- **Flexible Delivery**: Click the checkmark or press `Enter` to copy the image, click the save icon to export a PNG, or click the text recognition icon to copy text. On-device Apple Vision OCR preserves line breaks in Simplified Chinese, English, and mixed text.
- **Interface Languages**: Simplified Chinese, Traditional Chinese, and English, based on your macOS language preferences.
- **Lightweight Menu Bar App**: Adapts to Light/Dark appearance, customizable global shortcut with conflict detection, and optional Launch at Login.

## Shortcuts

| Action | Shortcut |
| --- | --- |
| Capture region or window (customizable) | `⌃⌘A` |
| Constrain square / circle | Hold `Shift` while dragging |
| Undo last annotation change | `⌘Z` |
| Delete selected annotation | `Delete` |
| Copy image and finish | `Enter` |
| Cancel capture (preserves clipboard) | `Esc` |

> While typing text or selecting IME candidates, keyboard events go to the text field first. Press `Esc` or `⌘Enter` to finish editing text before confirming or cancelling the capture.

## Download and Install

Download the latest DMG from the [Releases](https://github.com/YangHanqing/tinysnip/releases/latest) page, open it, and drag **TinySnip** into your Applications folder.

- **System Requirements**: macOS 14.0 Sonoma or later, Universal binary supporting both Apple silicon and Intel Macs.
- **Permissions**: Screen Recording permission is requested on first capture. Manage it in `System Settings ▸ Privacy & Security ▸ Screen Recording`, and relaunch TinySnip if macOS asks you to.
- **Signing & Notarization**: Release builds are signed with Developer ID and notarized by Apple.

## Privacy and Network

TinySnip collects zero telemetry. All screen capture, annotation, redaction, and OCR happen strictly on your Mac; images and recognized text are written to the clipboard or disk only when you choose to copy or save.

The only network request is the optional update check: once every 30 days it queries GitHub's `releases/latest` endpoint to compare version numbers, without sending any identifiers or downloading installers. You can turn this off in `Settings ▸ Updates`.

## Building from Source

Install Xcode 27 (or Xcode with the macOS 14 SDK) and [XcodeGen](https://github.com/yonaskolb/XcodeGen), then run:

```sh
xcodegen generate
```

Open `TinySnip.xcodeproj` and build/run the **TinySnip** scheme.

## License

GNU General Public License v3.0 (GPL v3). See [LICENSE](LICENSE).
