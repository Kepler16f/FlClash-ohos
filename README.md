<div align="center">

<img src="assets/images/icon.png" alt="FlClash" width="88">

# FlClash for HarmonyOS NEXT

HarmonyOS NEXT (OpenHarmony) port of [FlClash](https://github.com/chen08209/FlClash), powered by mihomo (Clash.Meta). Simple to use, open source and ad-free.

**English** · [简体中文](README_zh_CN.md)

[![Release](https://img.shields.io/github/v/release/Kepler16f/FlClash-ohos?style=flat-square&label=release)](https://github.com/Kepler16f/FlClash-ohos/releases/latest)
[![Downloads](https://img.shields.io/github/downloads/Kepler16f/FlClash-ohos/total?style=flat-square&logo=github)](https://github.com/Kepler16f/FlClash-ohos/releases)
[![License](https://img.shields.io/github/license/Kepler16f/FlClash-ohos?style=flat-square)](LICENSE)

[Download](#download) · [Build from source](#build-from-source) · [Upstream](https://github.com/chen08209/FlClash)

</div>

## Features

- **Native HarmonyOS NEXT support (`ohos-arm64`)**: `VpnExtensionAbility` TUN proxy, ArkTS native bottom tab bar (`HdsTabs` + Immersive Light material on API 23+ with ArkUI fallback), per-app proxy, deep links, and Wi-Fi SSID awareness.
- **mihomo (Clash.Meta) core** compiled for `GOOS=openharmony GOARCH=arm64` with gVisor TUN stack.
- **Profiles & rules**: subscription import, built-in editor, override scripts, custom rules, proxies, and proxy groups.
- **Live views**: requests, connections, DNS queries, and logs with filtering.
- **Backup and restore** through WebDAV or local files.
- **Open source and ad-free**, licensed under GPL-3.0.

## Download

Get the latest unsigned `.hap` (`arm64-v8a`) from [GitHub Releases](https://github.com/Kepler16f/FlClash-ohos/releases/latest). Sign and sideload it with DevEco Studio, HoKit, or a HarmonyOS signing utility.

## Build from source

See [.github/workflows/build-ohos.yml](.github/workflows/build-ohos.yml) for the complete OpenHarmony SDK, Go (`GOOS=openharmony`), Rust (`aarch64-unknown-linux-ohos`), and Flutter-ohos build pipeline.

```bash
git clone --recursive https://github.com/Kepler16f/FlClash-ohos.git
cd FlClash-ohos
flutter pub get
flutter build hap --release --target-platform ohos-arm64 --no-codesign
```

## License

FlClash is released under the [GPL-3.0 license](LICENSE).
