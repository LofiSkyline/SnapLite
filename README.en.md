<p align="center">
  <img src="Resources/SnapLite.icon/Assets/SnapLite.png" alt="SnapLite" width="104">
</p>
<h1 align="center">SnapLite</h1>
<p align="center">A native Mac menu bar utility for screenshots, scrolling captures and on-device text recognition.</p>
<p align="center"><a href="README.md">简体中文</a> · macOS 15+ · Swift 6 · <a href="LICENSE">MIT</a></p>

Capture a region, press Return to copy it, or press ⌘O to extract text. SnapLite uses ScreenCaptureKit and Apple Vision. The current interface is in Simplified Chinese.

![A sample workshop notice with detected lines on the left and editable text on the right](docs/images/ocr.png)

## Build and run

Use macOS 15 or later with Xcode 16 or later and Swift 6. From the root of the source checkout or extracted ZIP, run the following commands.

```bash
./scripts/bundle_app.sh release
open dist/SnapLite.app
```

Select the viewfinder icon in the menu bar. When prompted, allow SnapLite under **System Settings → Privacy & Security → Screen & System Audio Recording** and reopen the app. Run `swift test -c release` to run the tests.

## Shortcuts

| Shortcut | Action |
| --- | --- |
| ⌘⇧1 | Select a region across displays. Tab cycles through suggested regions. |
| ⌘⇧2 | Copy a composite of all displays. |
| ⌘⇧O | Recognize Chinese or English text and edit it alongside the image. |
| ⌘⇧S | Scroll in either direction to extend a capture. |
| ⌘⇧R | Record a region as a GIF or silent MP4. |
| ⌘⇧P | Pin a clipboard image above other windows. |

Use **快捷键设置** to change the shortcuts. Press E after selecting an area to replace a single character. Scrolling captures and recordings work on one display at a time. Review long captures for missing content on repetitive pages or after fast scrolling.

## Privacy and distribution

Recognition runs locally. Selecting a region starts OCR in the background. Opening the OCR window may copy text to the clipboard. Copying an image also writes a local PNG cache in `~/Library/Caches/SnapLite/`. The session history disappears on quit, but cached files can remain. See [privacy details](docs/privacy.md).

The preview archive is ad hoc signed and has not been notarized. Building from source is recommended. See [release instructions](docs/releasing.md), [contribution guidelines](CONTRIBUTING.md), [security reporting](SECURITY.md) and [third-party notices](THIRD_PARTY_NOTICES.md).
