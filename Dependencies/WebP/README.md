# WebP 编码依赖

此目录附带 WebM Project 发布的 [libwebp 1.6.0](https://github.com/webmproject/libwebp/tree/v1.6.0) 完整源码，包含 libwebp 和 libsharpyuv。增强版用它们将图片转换为 WebP。

## 来源与核对

- [Google 官方发布包](https://storage.googleapis.com/downloads.webmproject.org/releases/webp/libwebp-1.6.0.tar.gz) 长 4,296,070 字节。此处保留原始压缩包，未改动内容。
- SHA-256 为 `e4ab7009bf0629fd11982d4c2aa83964cf244cffba7347ecd39019a9e38c4564`，与 [FreeBSD ports 记录](https://cgit.freebsd.org/ports/commit/?id=fc8a16f26fb69868f22f50b5233a50165f001cd8) 及 [Buildroot 记录](https://lists.busybox.net/pipermail/buildroot/2026-January/794888.html) 一致。可在此目录运行 `shasum -a 256 -c SHA256SUMS` 离线核对。
- [LICENSE](LICENSE) 复制自发行包中的 [COPYING](https://github.com/webmproject/libwebp/blob/v1.6.0/COPYING)，采用 BSD-3-Clause。附加专利授权见 [PATENTS](PATENTS)。这两份文件均已与上游 v1.6.0 标签逐字节核对。

## 离线构建

主构建脚本首次运行时自动执行这一步。也可以在装有 Xcode 命令行工具的 Apple 芯片 Mac 上，进入本目录运行 `bash rebuild.sh`。脚本先核对压缩包，随后在临时子目录编译，把两个动态库放入新建的 `rebuilt/`。若同名目录已经存在，请先移走或更名。脚本不会联网、安装到系统目录或替换应用正在使用的库。

应用需要同时打包 `libwebp.7.dylib` 与 `libsharpyuv.0.dylib`。脚本将两者设为相对加载，并对其作本机临时签名。编译器、SDK 和构建参数可能影响二进制内容，校验值仅对应上游源码压缩包。
