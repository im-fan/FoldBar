# FoldBar 折栏 · Apple Silicon Mac 菜单栏图标管理工具

**FoldBar（折栏）** 是一款原生 macOS 菜单栏管理工具。把常用应用留在顶部，把不常用的图标收进可自动换行的抽屉。按住 **⌘ 单击** 就能在两处移动图标，普通单击仍打开应用原来的菜单。

[English](README.en.md) · [下载 Apple Silicon 版](https://github.com/im-fan/FoldBar/releases/latest/download/FoldBar-macOS-arm64.zip) · [版本说明与校验文件](https://github.com/im-fan/FoldBar/releases/latest) · [从源码构建](#从源码构建) · [反馈问题](https://github.com/im-fan/FoldBar/issues)

![FoldBar 菜单栏抽屉示意图。顶部保留常用图标，抽屉中的应用可以显示数字角标和红点，按住 Command 单击可移动图标。](assets/foldbar.svg)

> **个人非商业使用免费，禁止商用。** 源码公开，使用范围见 [FoldBar 许可](LICENSE)。发布包使用自签名证书，未经 Apple 公证。下载前请阅读下方的安装说明。

## FoldBar 适合哪种 Mac？

| 项目 | v0.1.14 |
| --- | --- |
| 处理器 | Apple Silicon，M 系列芯片，原生 arm64。没有 Intel 安装包 |
| 系统 | 已在 macOS 26.7 单屏环境验证。包含 macOS 27 适配代码，尚未实机验证。多显示器未验证 |
| 操作方式 | 紧凑深色毛玻璃抽屉、⌘ 单击、拖动排序、单行或自动换行 |
| 提醒 | 读取程序坞可用的应用角标，支持数量、圆点和关闭 |
| 权限 | 整理图标需要辅助功能权限，无需屏幕录制权限 |
| 语言与启动 | 默认简体中文，可切换 English，可选登录时自动启动 |
| 实现 | Swift、AppKit、SwiftUI，无外部 SwiftPM 依赖，应用在本地运行，无需账号或联网 |

## 如何安装和启用？

1. 从 [GitHub Releases](https://github.com/im-fan/FoldBar/releases/latest) 下载 `FoldBar-macOS-arm64.zip` 和 `SHA256SUMS.txt`。在这两个文件所在的目录运行下方命令核对下载内容。
2. 解压 ZIP，把 `FoldBar.app` 移到「应用程序」并打开。折栏的入口在屏幕顶部菜单栏。如果正在使用其他菜单栏管理工具，请先退出它们。
3. 在折栏中点击「请求授权」，前往「系统设置 → 隐私与安全性 → 辅助功能」允许 FoldBar。只有在信任应用时才授权。
4. 在「整理图标」中预览分组，点「启用收纳」。可识别、可移动的第三方图标默认收入抽屉。系统图标和折栏入口固定在菜单栏。

```sh
shasum -a 256 -c SHA256SUMS.txt
```

**如果 macOS 提示无法验证开发者**，请注意此包没有 Developer ID 签名或 Apple 公证。校验和用于比对文件内容，无法证明开发者身份。可以审阅源码后自行构建。请参考 [Apple 的 App 安全说明](https://support.apple.com/zh-cn/102445) 和 [辅助功能权限说明](https://support.apple.com/zh-cn/guide/mac-help/mh43185/mac)。

## 如何隐藏、恢复和整理菜单栏图标？

| 想做什么 | 操作 |
| --- | --- |
| 隐藏一个菜单栏应用图标 | 按住 ⌘ 单击顶部的第三方应用图标，直到松开鼠标 |
| 让图标重新常驻顶部 | 打开折栏抽屉，按住 ⌘ 单击该图标 |
| 打开应用原有菜单 | 在抽屉中单击图标。右键和 Option 单击取决于原应用的支持 |
| 调整顺序 | 右键点击菜单栏的折栏入口，选择「整理图标与设置…」，拖动图标排序或点按换组。⌘Z 撤销上一步，⌘R 刷新 |
| 临时找回全部图标 | 按住 Option 单击菜单栏的折栏入口 |
| 切换抽屉布局、角标、语言和自启动 | 在设置窗口下方选择。设置窗口会在当前桌面打开 |

**使用建议**　将网速、倒计时等需要实时阅读的状态项留在顶部。只在偶尔操作时才打开的工具适合放进抽屉。图标过多时选择「自动换行」，需要横向滚动时选「单行」。

## 常见问题

### 需要录屏权限吗？折栏会读取聊天记录吗？

不需要录屏。折栏使用辅助功能来识别和移动状态项、打开菜单。图标来自本机应用和系统符号。开启角标后读取程序坞的角标标签，不读取消息正文。关闭角标即可停止角标读取。

### 为什么有的应用只显示红点，或者没有未读数？

折栏能显示的是 Dock 提供的角标。数字最多显示为 `99+`，非数字提示显示圆点，零或没有可读标记时留空。抽屉关闭后，入口只汇总显示圆点。只在应用内部或菜单栏绘制的数字可能无法读取。

### 为什么有些图标不能收进抽屉？

系统图标、折栏入口和无法唯一识别的图标不会被移动。在全屏或隐藏菜单栏的场景，屏幕外收纳失败时，折栏会尝试让分隔线短暂可见，确认图标实际隐藏后才保存分组。若仍没有可用的落点，请回到普通桌面显示菜单栏，再点「刷新」。第三方应用可以有不同的菜单行为。

### 更新 FoldBar 会要求重新授权吗？

同一台 Mac 上使用相同签名身份覆盖升级，通常会保留已有授权。更换签名、从旧的临时签名版本迁移或自行编译时，可能需要再次授权。若开关已开但仍提示未授权，请确认运行的是「应用程序」里的副本，仅移除辅助功能列表中的旧 FoldBar，再添加当前副本。

### 如何退出或卸载？

右键折栏入口选择退出，或在设置窗口点击「退出折栏」。如已开启自动启动，卸载前请先关掉开关。退出后将应用移到废纸篓。macOS 可能保留先前调整过的图标顺序。

## 从源码构建

已验证的环境为 Apple Silicon、Swift 6.4、macOS 27 SDK 和 Command Line Tools。以下命令构建 [v0.1.14](https://github.com/im-fan/FoldBar/releases/tag/v0.1.14)。

```sh
git clone --branch v0.1.14 https://github.com/im-fan/FoldBar.git
cd FoldBar
./Tools/test.sh
./Tools/setup-local-signing.sh
./build.sh
```

- 初始化脚本仅首次运行时创建自签名的本机代码签名证书，私钥在默认钥匙串中不可导出。请在系统确认窗口核对钥匙名称 `FoldBar Local Code Signing` 和签名工具 `codesign`。后续构建复用原身份。
- 已有签名身份时，可跳过初始化，在构建时将 `FOLDBAR_SIGN_IDENTITY` 设为证书的 40 位指纹。不要将签名私钥、密码或证书文件提交到仓库。
- 若「应用程序」内已安装其他证书签名的 FoldBar，脚本会停止以避免无意更换身份。决定切换到自编译版时，请先退出并将旧版移出「应用程序」另行备份，首次运行新副本时可能需要重新授权。
- 输出为 `dist/FoldBar.app` 和 `dist/FoldBar-macOS-arm64.zip`。构建不会安装、启动或申请辅助功能权限。

## 项目与许可

由 [im-fan](https://github.com/im-fan) 维护。FoldBar 的原创代码、修改、文档和图形仅限个人非商业用途。商业使用需另行取得书面许可，详见 [LICENSE](LICENSE)。

菜单栏内核、窗口控制和移动逻辑基于 Kyle Zhang 的 [Frost 源码](https://github.com/frostbar/frost/tree/443ff5c640d783e631b0ed20ee26e3327f21e794)。上游代码沿用 [MIT 许可](Resources/Frost-MIT.txt)，原有权利不受 FoldBar 许可限制。

[提交问题](https://github.com/im-fan/FoldBar/issues) 时请说明 macOS 版本、芯片、显示器数量和复现步骤。请遮挡截图中的账号、通知和私人应用信息。
