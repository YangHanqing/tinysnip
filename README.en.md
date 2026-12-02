# TinySnip Minimal Screenshot

[简体中文](README.md) | **English**

A lightweight **native macOS** menu bar screenshot tool combining region and window capture, instant annotation, redaction, and on-device OCR.

Trigger the global shortcut to select a region or snap to any window, annotate on the spot with arrows, rectangles/ellipses, freehand brush, Chinese/English text, or frosted blur and mosaic redaction. Press `Enter` to copy the image, extract text with local OCR, or save as a PNG.

## Features

- **Region & Window Capture**: Launch from the global shortcut or menu bar. Hover highlights capturable windows for one-click selection, dragging starts free-form selection at any time, and selections can be moved or resized from 8 handles. Also includes "Capture Current Screen" targeting the display under the cursor.
- **Multi-Display & Mixed-DPI**: Each display is captured independently, preserving native pixel sharpness across Retina and mixed-DPI setups.
- **On-Spot Annotation**: Arrows, shapes (rectangle / ellipse; hold `Shift` for squares and circles), freehand brush, and text (full Simplified Chinese IME composition support and re-editing). Select, move, or delete individual annotations and undo changes with `⌘Z`.
- **Redaction**: Use frosted blur or pixel mosaic at three strengths, with a live preview. Text-only mode redacts recognized text inside the selection.
- **Copy and Export**: Press `Enter` to copy the image or export it as PNG. On-device Apple Vision OCR preserves line breaks in Simplified Chinese, English, and mixed text.
- **Edit and Translate Recognized Text**: Open the editor from the recognition notification to revise the text or compare the source and translation side by side. On-device System Translation is available on macOS 15 or later. Configure an OpenAI-compatible endpoint in Settings ▸ Translation to use AI Translation.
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

System Translation runs on-device, and macOS may download language packs. AI Translation sends the selected text to the endpoint you configure. API keys are stored in the macOS Keychain. Connection tests send only sample text.

Optional update checks query GitHub every 30 days without sending device identifiers or usage data. You can turn them off in Settings ▸ Updates.

## Building from Source

Install Xcode 27 (or Xcode with the macOS 14 SDK) and [XcodeGen](https://github.com/yonaskolb/XcodeGen), then run:

```sh
xcodegen generate
```

Open `TinySnip.xcodeproj` and build/run the **TinySnip** scheme.

## License

GNU General Public License v3.0 (GPL v3). See [LICENSE](LICENSE).
