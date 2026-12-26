# TinySnip

**English** · [简体中文](README.zh-CN.md)

**A lightweight menu bar screenshot app for macOS.** Grab a window or a region, point out what matters, and paste the result without opening an editor. If you need the words from a dialog instead of another PNG, copy the text and translate it in the same app. macOS already takes screenshots and reads text in images; TinySnip is for when you want to go from a selection to a marked-up image or usable text in one place.

[Download for Mac](https://github.com/YangHanqing/tinysnip/releases/latest) · [Project website](https://yanghanqing.github.io/tinysnip/)

![TinySnip screenshot selection and annotation toolbar](docs/img/capture.png)

<a id="功能一览"></a>

## Features

- **Capture, mark up, copy.** Drag to select a region or click a highlighted window. Add an arrow, shape, freehand mark, or text. Press Return to copy the image, or save it as a PNG.
- **Read and translate text in place.** Click the text-scanning icon to recognize and copy text. Open the result to edit it or translate without leaving TinySnip. Apple system translation requires macOS 15 or later. Optional AI translation sends text to your configured OpenAI-compatible endpoint only when you request it.
- **Cover sensitive details.** Mosaic and Frosted Glass replace covered pixels with an opaque pattern. For sensitive text, cover the entire field and check the result before sharing.

![TinySnip’s recognized-text editor with example system and AI translations](docs/img/ocr.png)

## TinySnip 0.2.1

- In AI translation settings, choose **Thinking Mode → Minimize** to request less reasoning. TinySnip retries with the default settings if the service rejects these options.
- Choose **Settings → General → Interface Language**, then reopen TinySnip. The interface supports English, Simplified Chinese, Traditional Chinese, Japanese, Korean, German, French, and Spanish, or can follow macOS. This choice doesn’t change your OCR and translation languages.
- AI translation shows the model used and the time taken for that request.
- TinySnip’s own content windows, including the text and translation results, can be captured. Its capture overlay and floating hints stay out of screenshots.

Download the current published version from [Releases](https://github.com/YangHanqing/tinysnip/releases/latest).

<a id="下载与安装"></a>

## Download and Install

TinySnip requires **macOS 14 Sonoma or later** and supports Apple silicon and Intel. Download the signed and notarized DMG from [Releases](https://github.com/YangHanqing/tinysnip/releases/latest), open it, and drag TinySnip into Applications.

The first capture requires Screen Recording permission. If macOS asks you to restart the app, enable it under **System Settings → Privacy & Security → Screen Recording**, then reopen TinySnip.

<a id="快捷键"></a>

## Shortcuts

| Action | Shortcut |
| --- | --- |
| Capture a region or window (customizable) | `⌃⌘A` |
| Undo an annotation | `⌘Z` |
| Remove the selected annotation | `Delete` |
| Copy the image | `Return` |
| Cancel | `Esc` |

Hold Shift while drawing for a square or circle. While editing annotation text, press Esc or ⌘Return to finish editing before using the capture shortcuts.

<a id="分享截图前"></a>

## Before You Share a Screenshot

Turn off **Cover text only** for names, codes, or account numbers. OCR can miss characters. Cover the full field, leave a little extra room, and check the finished image before sharing.

<a id="隐私与联网"></a>

## Privacy and Network

Capture, markup, redaction, and OCR run on your Mac. Apple system translation may download language packs. AI translation uses your configured endpoint; its API key is stored in Keychain. Automatic GitHub update checks can be turned off in **Settings → Updates**.

<a id="从源码构建"></a>

## Building from Source

Install Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen). Run `xcodegen generate`, open `TinySnip.xcodeproj`, and run the **TinySnip** scheme.

<a id="许可证"></a>

## License

[GNU GPL v3](LICENSE).
