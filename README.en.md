<p align="center">
  <img src="Resources/SnapLite.icon/Assets/SnapLite.png" alt="SnapLite" width="104">
</p>
<h1 align="center">SnapLite</h1>
<p align="center">A lightweight tool for capturing and pinning screenshots on macOS and Windows.</p>
<p align="center"><a href="README.md">简体中文</a> · macOS 15+ · Windows x64 · <a href="LICENSE">MIT</a></p>

## Windows x64 source preview

The [Windows client](Windows/README.md) uses C++20 and Win32. It supports smart selection, annotations, pinned images, offline OCR and custom shortcuts. With Visual Studio 2022 C++ desktop tools, the Windows 11 SDK and CMake tools installed, run these commands from the repository root.

```bat
Windows\build.cmd
Windows\build\SnapLite.exe
```

Press Ctrl + Alt + 1 to capture a region, Ctrl + Alt + 2 to pin a clipboard image, or Ctrl + Alt + 3 for OCR. Press P to pin a selection. Drag an annotation to move it, a corner to resize it, or the blue handle to rotate it. Hold Alt to start a new mark over an existing one.

## macOS

These instructions describe the current branch. The latest published DMG may not include direct annotation editing yet.

Press `⌘⇧1` and drag to select a region. Press Return to copy it or `⌘P` to pin it above other windows for reference.

Hover over text to preview a paragraph. Scroll to select a single line or expand to a message with its avatar or illustration when the layout allows. Click to confirm, or drag to draw your own region.

Click outside the selected region to extend it while keeping your annotations in place. Drag from the dimmed area to start a new selection. Press Escape to exit the entire capture, even while dragging or typing.

Hover over an annotation to reveal its handles. Drag the annotation to move it, a corner to resize it proportionally, or the blue handle to rotate it. Hold Shift to snap to 15° increments. Click to select, then press Backspace to delete. Keep drawing in empty space or hold Option to start a new mark over an existing one. Press `H` to keep the hand tool active or Space to adjust the capture region.

Press `⌘⇧P` to pin an image from the clipboard. Scroll to zoom, hold Control and scroll to adjust opacity, or double-click to close.

### Build and run

On Apple silicon with macOS 15 or later, you can download the DMG from [GitHub Releases](https://github.com/LofiSkyline/SnapLite/releases/latest) and drag SnapLite into Applications. The preview is ad hoc signed and has not been notarized by Apple. macOS may block it on first launch.

Use macOS 15 or later with Xcode 16 or later and Swift 6. From the root of the source checkout or extracted ZIP, run the following commands.

```bash
./scripts/bundle_app.sh release
open dist/SnapLite.app
```

Select the viewfinder icon in the menu bar. The interface is in Simplified Chinese. When prompted, allow SnapLite under **System Settings → Privacy & Security → Screen & System Audio Recording** and reopen the app. Run `swift test -c release` to run the tests.

### Shortcuts

| Shortcut | Action |
| --- | --- |
| ⌘⇧1 | Hover to preview, scroll to change the suggested region, then click to select. You can also drag across displays. |
| ⌘⇧P | Pin a clipboard image above other windows. |
| ⌘⇧2 | Copy a composite of all displays. |
| ⌘⇧O | Recognize Chinese or English text and edit it alongside the image. |
| ⌘⇧S | Scroll in either direction to extend a capture. |
| ⌘⇧R | Record a region as a GIF or silent MP4. |

Use **快捷键设置** to change the shortcuts. Press E after selecting an area to replace a single character. Scrolling captures and recordings work on one display at a time. Review long captures for missing content on repetitive pages or after fast scrolling.

### Privacy and distribution

Recognition runs locally. Selecting a region starts OCR in the background. Opening the OCR window may copy text to the clipboard. Copying an image also writes a local PNG cache in `~/Library/Caches/SnapLite/`. The session history disappears on quit, but cached files can remain. See [privacy details](docs/privacy.md).

The preview archive is ad hoc signed and has not been notarized. Building from source is recommended. See [release instructions](docs/releasing.md), [contribution guidelines](CONTRIBUTING.md) and [security reporting](SECURITY.md).

## License and credits

Released under the [MIT License](LICENSE). Thanks to the [Evan](https://github.com/duyuanfu/evan-ocr) project. See [third-party notices](THIRD_PARTY_NOTICES.md) for the referenced version and its license.
