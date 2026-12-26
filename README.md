<p align="center"><img src="RClick/Assets.xcassets/AppIcon.appiconset/AppIcon@1x.png" width="90" height="90" alt="RClick Plus"></p>

# RClick Plus

**仅限 macOS · Apple 芯片（arm64）· macOS 15.6 或更高版本**

> Windows、Linux、iOS、iPadOS、Android 和其他系统不兼容。此安装包也不支持 Intel Mac。  
> **macOS only.** Requires an Apple silicon Mac running macOS 15.6 or later. Windows and other operating systems are not supported.

[下载 macOS 安装包](https://github.com/Zdh129/RClick-Plus/releases/download/v1.0.0-icon.1/RClick-Plus-1.0.0-macOS-arm64.dmg)　·　[完整源码](https://github.com/Zdh129/RClick-Plus/releases/download/v1.0.0-icon.1/RClick-Plus-1.0.0-source.zip)　·　[版本说明与校验值](https://github.com/Zdh129/RClick-Plus/releases/tag/v1.0.0-icon.1)　·　[报告问题](https://github.com/Zdh129/RClick-Plus/issues)

RClick Plus 把新建文件、剪切粘贴、图片转换、压缩解压和截图标注放进 Mac 访达的右键菜单。主应用和访达扩展一起安装，核心功能无需订阅。

本项目由 [Zdh129](https://github.com/Zdh129) 独立维护，基于李旭（[wflixu](https://github.com/wflixu)）和贡献者的 [RClick v2.4.0](https://github.com/wflixu/RClick/tree/v2.4.0) 修改。增强版单独编号，首版为 **1.0.0**。项目沿用 [GPL-3.0](LICENSE)，详见[署名与修改说明](NOTICE.md)。

## 安装

1. 下载上方的 **DMG**。如需核对文件，在终端运行 `shasum -a 256 ~/Downloads/RClick-Plus-1.0.0-macOS-arm64.dmg`，与发布页的校验值比对。
2. 如果正在使用早期增强版，请先退出，并停用旧的访达扩展。打开磁盘映像，将 **RClick Plus.app** 拖入 **Applications**，然后推出映像。
3. 从“应用程序”打开 RClick Plus。在“系统设置”里搜索“访达扩展”，启用 **RClick Plus**。
4. 在访达里打开一个普通文件夹，右键点空白处查看“新建文件”。右键选中的文件或图片会看到不同的工具。首次操作时只授权所需目录，权限可在“通用 → 文件夹权限 → 管理”撤销。

本版使用 ad hoc 本机签名，未获 Apple 开发者 ID 签名或公证。macOS 可能阻止运行下载的应用。请核对来源，也可按下方步骤从源码构建。无需关闭系统安全防护。更新请通过[发布页](https://github.com/Zdh129/RClick-Plus/releases)手动下载。

## 在访达里使用

| 场景 | 入口和操作 |
|---|---|
| 创建文档 | 在文件夹空白处选择“新建文件”。在应用设置里添加文件类型、选择自己的空白模板，调整显示顺序。 |
| 整理文件 | 选中项目后“剪切”，再到目标位置“粘贴”。也可以选择“复制到”“移动到”、取消剪切或撤销上次移动。 |
| 常用路径 | 复制路径或文件名，在 Terminal 中打开所在目录，把文件夹加入常用目录。 |
| 图片转换 | “图片工具”支持 WebP、HEIC、JPEG、PNG、ICNS、Mac 与 iOS 图标集。可预览壁纸并选择显示器。 |
| 截图和标注 | “更多工具 → 截图并贴图标注”可选择窗口或框选区域。已有图片可直接“贴图与标注”，支持撤销和另存 PNG。无需安装 iShot。 |
| 压缩与解压 | 创建 ZIP、7z，解压到当前目录或同名目录。对加密包、链接和特殊文件有限制。 |
| 文件属性 | 查文件信息与校验值，显示或隐藏扩展名，锁定、解锁、修复乱码文件名、创建桌面替身。 |
| 文件夹管理 | 扫描目录占用、按文件名新建文件夹、解散文件夹、更换图标、批量隐藏或取消隐藏第一层项目。 |
| 打印与分享 | 支持打印预览、隔空投送和二维码。Office 可用系统快速查看，复杂分页及 WPS 专用格式请在原应用中核对并打印。 |
| 文字服务 | 在支持 macOS 服务的应用中选中文字，选择“服务”中的 RClick Plus 翻译或二维码命令。百度和 Google 翻译会在确认后向相应网站提交文字。 |

### 第一次使用

- 默认菜单可在设置中调整。常用文件夹、隐藏与取消隐藏、隔空投送及外接盘菜单可能需要手动开启。访达里看不到菜单时，请先确认应用已启动、扩展已启用，并检查是否装有其他版本的同类扩展。
- 发布包只附带上游的 XLSX 示例模板。新建 DOCX、PPTX、iWork、WPS 等文件前，请在“新建文件”设置中为相应类型指定有效的空白文件。仅修改后缀生成的空文件可能无法打开。WPS 类型可自行添加。
- 框选截图可能需要系统屏幕录制权限，也可使用系统窗口选择器。调用 iShot、WPS 等其他软件需要另行安装，第三方功能可能收费。
- “直接删除”绕过废纸篓，按住 Option 可能跳过确认。“解散文件夹”也会移出隐藏项目，不能通过增强版撤销。剪切待办和撤销记录只保留到退出时。
- 应用和扩展启用沙盒，共用当前用户的 `~/Library/Application Support/RClickLocal/`。请勿公开个人配置、目录授权、数据库或密钥。旧增强版用户请勿同时运行两个版本，升级后可能需重新授权目录。

## 从源码构建

需要 Apple 芯片 Mac、完整 Xcode 和命令行开发工具。发布版在 macOS 26.6.2、Xcode 27.3 上构建和验证。工程部署目标为 macOS 15.6，未在所有系统版本上逐一实测。

```sh
git clone https://github.com/Zdh129/RClick-Plus.git
cd RClick-Plus
git checkout v1.0.0-icon.1
zsh build.sh
zsh package.sh
```

已下载完整源码 ZIP 时，解压后在含有 `build.sh` 的目录执行最后两行即可。脚本会核验并离线编译随附的 [libwebp 1.6.0 源码](Dependencies/WebP/README.md)，构建主应用和访达扩展，然后完成本机签名与校验。打包脚本只生成磁盘映像，不会改动已安装的应用。

| 产物 | 位置 |
|---|---|
| 应用 | `Derived/Build/Products/Release/RClick Plus.app` |
| 安装包 | `dist/RClick-Plus-1.0.0-macOS-arm64.dmg` |

## 版本与版权

- [v1.0.0 的上游代码基线](https://github.com/wflixu/RClick/commit/3bf0a5b2bcdd4bd0a202c08a3f34ef7aab70af1b) · [本版修改与第三方许可](NOTICE.md) · [GNU GPL v3 全文](LICENSE)
- 反馈时请注明 macOS 版本、芯片、RClick Plus 版本和复现步骤。请隐去文件路径、私人文档、账户和密钥。
