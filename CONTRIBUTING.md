# 参与 SnapLite 开发

欢迎提交问题、改进文档或发起 PR。遇到问题时，请写明触发方式、实际结果和预期结果。涉及多屏时，请注明屏幕排列和缩放比例。反馈 OCR 速度时，请分别记录首次识别和连续识别的耗时。

**保护隐私**　请用虚构文字和合成图片复现问题。公开提交前，检查附件与日志，移除真实桌面截图、剪贴板内容、个人路径、令牌和签名密钥。

## 本地验证

### Windows x64

在 Windows 命令提示符中从仓库根目录运行 `Windows\build.cmd`，完成 x64 构建和 CTest。默认测试使用合成数据，不读取实际屏幕或剪贴板。工具链和可选窗口测试见 [Windows 使用指南](Windows/README.md)。

### macOS

开发环境需要 macOS 15+ 和 Xcode 16+。在项目根目录运行以下命令即可测试、打包和启动应用。

```bash
swift test
./scripts/bundle_app.sh release
open dist/SnapLite.app
```

只改文档时可以跳过构建。打包脚本会更新 `dist/SnapLite.app`。试用新包前请退出旧版，避免两个进程抢占同一快捷键。首次截屏或更换签名后，按 [README](README.md) 的说明检查屏幕录制权限。

## 提交改动

- 图像处理和选区算法位于 `Sources/SnapLiteCore`，菜单、窗口和系统服务位于 `Sources/SnapLite`。两者都有对应的 `Tests` 子目录。
- 修复问题时，尽量加入能复现问题的测试。例如，长截图可以用带行号的合成图验证上下回滚后是否漏行或重复。
- PR 中说明改动前后的行为、做过的验证和未覆盖的场景。无需提交 `.build/`、`dist/` 或本机配置。
