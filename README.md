<p align="center">
  <img src="Resources/SnapLite.icon/Assets/SnapLite.png" alt="SnapLite" width="104">
</p>
<h1 align="center">SnapLite</h1>
<p align="center">一款轻量、快捷的截屏与贴图工具。</p>
<p align="center">
  macOS 15+ · Windows x64 · <a href="LICENSE">MIT</a><br>
  <a href="README.en.md">English</a> · <a href="docs/usage.md">macOS 使用指南</a> · <a href="Windows/README.md">Windows 使用指南</a> · <a href="docs/privacy.md">隐私说明</a> · <a href="CHANGELOG.md">更新记录</a>
</p>

框选后按回车复制，或将截图置顶。切换窗口时，贴图会留在屏幕上，方便对照。

| 平台 | 区域截屏 | 选区贴图 | 剪贴板贴图 | 区域识字 |
| --- | --- | --- | --- | --- |
| macOS | `⌘⇧1` | `⌘P` | `⌘⇧P` | `⌘⇧O` |
| Windows x64 | `Ctrl + Alt + 1` | `P` | `Ctrl + Alt + 2` | `Ctrl + Alt + 3` |

鼠标移到批注上即可拖动。拖动角点等比缩放，拖动蓝色圆柄旋转。单击选中后按 Backspace 删除。需要在已有批注上叠画时，按住 Mac 的 Option 或 Windows 的 Alt 起笔。

## Windows x64 源码预览

[Windows 版](Windows/README.md) 使用 C++20 和 Win32，支持截屏、贴图、智能框选、批注、离线 OCR 和自定义快捷键。目标平台为 Intel 和 AMD 64 位 Windows。长截图、录屏、单字替换和美化目前仅在 macOS 版提供。

安装 Visual Studio 2022 的 C++ 桌面开发工具、Windows 11 SDK 和 C++ CMake 工具后，在仓库根目录的命令提示符中运行以下命令。

```bat
Windows\build.cmd
Windows\build\SnapLite.exe
```

## macOS

以下说明对应当前分支。已发布的 macOS 安装包可能尚未包含最新的批注交互。

在正文上稍停可预选段落。滚动鼠标滚轮或用触控板双指滑动，可以切换单行、段落和整条图文消息。单击确认，或直接拖动框选。

漏选了内容，单击框外即可扩展选区并保留批注。从框外空白处拖动可重新框选。按 `Esc` 直接退出本次截屏。

按 `H` 进入连续编辑，按空格返回选区调整。

剪贴板里已有图片时，按 `⌘⇧P` 即可贴图。滚轮缩放，按住 `⌃` 滚动调整透明度，双击关闭。

### 快速开始

使用 Apple 芯片和 macOS 15 或更高版本的 Mac，可从 [GitHub Releases](https://github.com/LofiSkyline/SnapLite/releases/latest) 下载 DMG，打开后将 SnapLite 拖到「应用程序」。预览包采用临时签名，未经 Apple 公证，系统可能阻止打开。

从源码构建需要 macOS 15 或更新版本、Xcode 16 或更新版本和 Swift 6。在下载并解压的源码目录中运行以下命令。

```bash
./scripts/bundle_app.sh release
open dist/SnapLite.app
```

应用启动后，点击屏幕顶部的取景框图标。首次截图时，请在「系统设置 → 隐私与安全性 → 屏幕与系统音频录制」中允许 SnapLite，然后按提示退出并重新打开。遇到权限问题可查看[授权与排查步骤](docs/usage.md#屏幕录制权限)。

### 默认快捷键

| 操作 | 快捷键 | 用法 |
| --- | --- | --- |
| 区域截图 | `⌘⇧1` | 悬停预览，滚轮切换范围，单击选中。也可拖动跨屏框选 |
| 剪贴板贴图 | `⌘⇧P` | 将剪贴板中的图片置顶 |
| 截取所有屏幕 | `⌘⇧2` | 按显示器位置合成整张图片并复制 |
| 文字识别 | `⌘⇧O` | 对照原图修改文字、合并断行、去中文空格 |
| 连续长截图 | `⌘⇧S` | 在选区内上下滚动，回看时保留已截范围 |
| 框选录屏 | `⌘⇧R` | 保存 GIF 或无声 MP4，可暂停和继续 |

在菜单栏面板的「快捷键设置」中可以修改或停用每个组合。框选后还可以画箭头、标序号、打马赛克、输入多行文字、按 `E` 修改单字，或通过美化编辑器调整留白、圆角和背景。

### 使用边界与隐私

- 长截图、录屏限同一块显示器。快速跳页、长空白和重复列表可能影响长图定位，请在完成前核对预览。
- 初次启动会在后台用合成文字预热 Vision。普通框选后会自动识字，供改字和 OCR 窗口复用。复杂背景与特殊字体可能影响单字替换效果。
- 截图与识字在本机处理。**复制图片会在本机缓存一份 PNG**，退出后缓存可能保留。详见[保存位置与清理方法](docs/privacy.md)。

## 开发与参与

macOS 界面使用 AppKit 和 SwiftUI。屏幕采集、图像处理和识别使用系统框架，无第三方 Swift 包依赖。

| 目录 | 内容 |
| --- | --- |
| [Windows](Windows/README.md) | Windows x64 客户端、构建脚本和测试 |
| [Sources/SnapLite](Sources/SnapLite) | 菜单栏、快捷键、选区、贴图、OCR 和录屏 |
| [Sources/SnapLiteCore](Sources/SnapLiteCore) | 智能吸附、批注、单字编辑与[长截图算法](docs/scroll-capture-design.md) |
| [Tests](Tests) | Swift Testing 与 XCTest 回归测试 |
| [Resources](Resources) | 应用图标原稿与 Icon Composer 配置 |
| [scripts](scripts) | 本地打包与发布前校验 |

运行 `swift test -c release` 执行测试。提交改动前请阅读[贡献指南](CONTRIBUTING.md)。打包、签名与校验见[发布指南](docs/releasing.md)，安全问题请参考[安全反馈说明](SECURITY.md)。

## 许可与致谢

采用 [MIT 许可证](LICENSE)。感谢 [Evan](https://github.com/duyuanfu/evan-ocr) 项目。参考版本及原许可声明见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
