# SnapLite 构建与发布

## 本地开发

在 macOS 上使用完整 Xcode 和 Swift 6。在仓库根目录运行以下命令。

```bash
swift test -c release
./scripts/bundle_app.sh release
open dist/SnapLite.app
```

本地开发脚本生成当前构建环境架构的应用，保留标识符 `com.snaplite.macos`。有唯一有效的 Apple Development 身份时会自动选用它。若有多个身份，显式指定 `CODE_SIGN_IDENTITY`。没有开发证书的首次构建会使用临时签名。开发证书只用于本机开发，请勿将个人开发签名版直接作为公开下载包。

切换签名身份或重新编译临时签名版后，macOS 可能要求重新授予屏幕录制权限。参见 [Apple 关于签名与应用身份的说明](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements#Designated-requirement)。

## 从已提交的源码生成预览包

1. 确认 [VERSION](../VERSION) 是三个数字组成的版本号，并更新 [CHANGELOG](../CHANGELOG.md)。确认发布分支中的文件已提交，检查将公开的作者邮箱和历史。
2. 在干净的 Git 工作区执行下面的命令。打包脚本使用当前提交创建源码 ZIP，解压后从头编译，强制使用临时签名，再验证应用 ZIP 的签名和校验和。它不上传文件，也不会覆盖本地开发版。
3. 如果只有源码 ZIP，可以执行上面的本地构建命令。创建发布包需要 Git 历史。

```bash
swift test -c release
./scripts/package_release.sh
cd "dist/releases/$(cat VERSION)"
shasum -a 256 -c SHA256SUMS
```

每个版本的目录包含源码 ZIP、名称带有架构和 `preview` 的 macOS 应用 ZIP、以及 `SHA256SUMS`。请一并提供校验和。文件名中的 arm64 代表 Apple 芯片构建。预览包使用临时签名，未经 Apple 公证，其他 Mac 下载后可能无法直接打开。首发可只提供源码和构建说明。

## 对外分发前

- 用合成内容验证菜单栏、权限提示、快捷键冲突、空白 OCR、跨屏选区、长图回看、GIF 与 MP4 的保存和取消。检查宣传截图和示例文件无真实个人数据。
- GitHub Actions 在推送和拉取请求时测试并检查打包。该工作流只读源码，不使用开发者证书，不创建 Release。
- 如需直接分发公证应用，单独在干净的工作区使用完整的 `Developer ID Application:` 签名身份名称设置 `CODE_SIGN_IDENTITY` 并执行 `./scripts/bundle_app.sh release`。此种签名会开启 Hardened Runtime 和安全时间戳。按 [Apple 公证流程](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)提交、装订并验证，重新压缩最终的 `.app` 并计算对应校验和。不要把上述临时签名预览包当作公证版。
- 签名证书、私钥、令牌和公证凭据保存在本机钥匙串或独立的凭据存储中，不放进仓库、Issue 或构建日志。
