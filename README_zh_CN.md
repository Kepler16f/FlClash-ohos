<div align="center">

<img src="assets/images/icon.png" alt="FlClash" width="88">

# FlClash for HarmonyOS NEXT

基于上游 [FlClash](https://github.com/chen08209/FlClash) 与 mihomo（Clash.Meta）内核的 HarmonyOS NEXT 原生移植版，简单易用，开源无广告。

[English](README.md) · **简体中文**

[![Release](https://img.shields.io/github/v/release/Kepler16f/FlClash-ohos?style=flat-square&label=release)](https://github.com/Kepler16f/FlClash-ohos/releases/latest)
[![Downloads](https://img.shields.io/github/downloads/Kepler16f/FlClash-ohos/total?style=flat-square&logo=github)](https://github.com/Kepler16f/FlClash-ohos/releases)
[![License](https://img.shields.io/github/license/Kepler16f/FlClash-ohos?style=flat-square)](LICENSE)

[下载](#下载) · [从源码构建](#从源码构建) · [上游原项目](https://github.com/chen08209/FlClash)

</div>

## 功能

- **HarmonyOS NEXT 原生适配（`ohos-arm64`）**：`VpnExtensionAbility` 虚拟网卡代理、ArkTS 原生底栏（API 23+ 沉浸光感 `HdsTabs` 与 ArkUI 降级适配）、分应用代理、订阅链接唤起与 Wi-Fi SSID 识别。
- **mihomo（Clash.Meta）内核**：基于 `GOOS=openharmony GOARCH=arm64` 编译，支持规则分流、代理组、延迟测试与 TUN 模式。
- **配置管理**：订阅链接或本地文件导入、内置编辑器、覆写脚本及自定义规则/代理/代理组。
- **实时查看**：请求时间线、连接、DNS 查询与日志筛选。
- **备份与恢复**：通过 WebDAV 或本地文件。
- **开源无广告**，以 GPL-3.0 协议发布。

## 下载

从 [GitHub Releases](https://github.com/Kepler16f/FlClash-ohos/releases/latest) 下载最新的未签名 `.hap`（`arm64-v8a`），使用 DevEco Studio / 小白调试助手 / HoKit 等工具签名后安装至 HarmonyOS NEXT 设备。

## 从源码构建

完整的 OpenHarmony SDK、Go（`GOOS=openharmony`）、Rust（`aarch64-unknown-linux-ohos`）与 Flutter-ohos 构建流程见 [.github/workflows/build-ohos.yml](.github/workflows/build-ohos.yml)。

```bash
git clone --recursive https://github.com/Kepler16f/FlClash-ohos.git
cd FlClash-ohos
flutter pub get
flutter build hap --release --target-platform ohos-arm64 --no-codesign
```

## 许可证

FlClash 以 [GPL-3.0 协议](LICENSE)发布。
