<div align="center">

<img src="assets/images/icon.png" alt="FlClash" width="88">

# FlClash for HarmonyOS NEXT

基于上游 [FlClash](https://github.com/concord-net/FlClash) 与 Concord 内核的 HarmonyOS NEXT 原生移植版，简单易用，开源无广告。

[English](README.md) · **简体中文**

[![Release](https://img.shields.io/github/v/release/Kepler16f/FlClash-ohos?style=flat-square&label=release)](https://github.com/Kepler16f/FlClash-ohos/releases/latest)
[![Downloads](https://img.shields.io/github/downloads/Kepler16f/FlClash-ohos/total?style=flat-square&logo=github)](https://github.com/Kepler16f/FlClash-ohos/releases)
[![License](https://img.shields.io/github/license/Kepler16f/FlClash-ohos?style=flat-square)](LICENSE)

[下载](#下载) · [使用](#使用) · [从源码构建](#从源码构建) · [上游原项目](https://github.com/concord-net/FlClash)

</div>

## 功能

- **HarmonyOS NEXT 原生适配（`ohos-arm64`）**：`VpnExtensionAbility` 虚拟网卡代理、ArkTS 原生底栏（API 23+ 沉浸光感 `HdsTabs` 与 ArkUI 降级适配）、分应用代理、订阅链接唤起与 Wi-Fi SSID 识别。
- **Concord 内核**：基于 Rust 的内核，支持规则分流、代理组、延迟测试、TUN 模式、HTTPS MITM 模块与内置 Tailscale（`libconcord_tsnet.so`）。
- **配置管理**：订阅链接或本地文件导入、内置编辑器、覆写脚本及自定义规则/代理/代理组。
- **实时查看与用量统计**：连接、请求时间线、DNS 查询、日志筛选与流量排行。
- **界面设计**：基于 [prism_ui](https://github.com/chen08209/prism_ui) 的 Material You / Apple 风格交互，支持浅深色主题、连续圆角以及手机/平板自适应布局。
- **备份与恢复**：通过 WebDAV 或本地文件。
- **开源无广告**，以 GPL-3.0 协议发布。

## 下载

从 [GitHub Releases](https://github.com/Kepler16f/FlClash-ohos/releases/latest) 下载最新的未签名 `.hap`（`arm64-v8a`）与校验文件（`SHA256SUMS` / `FlClash-*-SHA256SUMS`），使用 DevEco Studio / 小白调试助手 / HoKit 等工具签名后安装至 HarmonyOS NEXT 设备。

## 使用

**鸿蒙电脑系统托盘。** 在「工具 → 常规 → 启动与后台」中开启「退出时最小化」。状态栏出现 FlClash 图标后，点击 × 可隐藏窗口，点击图标可重新打开。要退出应用，右键点击图标并选择「退出」。

**通过链接导入配置。** 打开下面格式的链接，即可把订阅导入 FlClash。`clashmeta://` 和 `flclash://` 开头的链接同样可用。

```text
clash://install-config?url=<经过 URL 编码的订阅链接>
```

## 从源码构建

完整的复现构建流程见 [.github/workflows/build-ohos.yml](.github/workflows/build-ohos.yml)，包含：

- OpenHarmony SDK（`26.0.0.821`）与 Flutter-ohos（`oh-3.50.0-preview`）
- Rust（`aarch64-unknown-linux-ohos`）编译 Concord 内核（`libconcord.so`）
- [`DreamistW/go-ohos-port`](https://github.com/DreamistW/go-ohos-port) `v0.1.0`（`go1.27.3`，`GOOS=openharmony`）编译内置 Tailscale 运行时（`libconcord_tsnet.so`），并通过 [.github/ohos_tsnet.py](.github/ohos_tsnet.py) 校验 SHA-256 绑定与 ELF 兼容性
- 子模块补丁（`.github/patches/`）与 HAP 打包

```bash
git clone --recursive https://github.com/Kepler16f/FlClash-ohos.git
cd FlClash-ohos
flutter pub get
flutter build hap --release --target-platform ohos-arm64 --no-codesign
```

## 支持

HarmonyOS NEXT 移植版的 Bug 与功能建议请提交到 [GitHub Issues](https://github.com/Kepler16f/FlClash-ohos/issues)。上游项目文档与更新日志见 [concord-net/FlClash](https://github.com/concord-net/FlClash)。

## 许可证

FlClash 以 [GPL-3.0 协议](LICENSE)发布。
