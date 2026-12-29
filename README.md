<div align="center">

<img src="assets/images/icon.png" alt="FlClash" width="88">

# FlClash for HarmonyOS NEXT

HarmonyOS NEXT (OpenHarmony) port of [FlClash](https://github.com/concord-net/FlClash), based on the Concord core. Simple to use, open source and ad-free.

**English** · [简体中文](README_zh_CN.md)

[![Release](https://img.shields.io/github/v/release/Kepler16f/FlClash-ohos?style=flat-square&label=release)](https://github.com/Kepler16f/FlClash-ohos/releases/latest)
[![Downloads](https://img.shields.io/github/downloads/Kepler16f/FlClash-ohos/total?style=flat-square&logo=github)](https://github.com/Kepler16f/FlClash-ohos/releases)
[![License](https://img.shields.io/github/license/Kepler16f/FlClash-ohos?style=flat-square)](LICENSE)

[Download](#download) · [Usage](#usage) · [Build from source](#build-from-source) · [Upstream](https://github.com/concord-net/FlClash)

</div>

## Features

- **Native HarmonyOS NEXT support (`ohos-arm64`)**: `VpnExtensionAbility` TUN proxy, ArkTS native bottom tab bar (`HdsTabs` + Immersive Light material on API 23+ with ArkUI fallback), per-app proxy, deep links, and Wi-Fi SSID awareness.
- **Concord core**: Rust-based core with rule routing, proxy groups, latency tests, TUN mode, HTTPS MITM modules, and built-in Tailscale (`libconcord_tsnet.so`).
- **Profiles**: subscription link or local file import, built-in editor, override scripts, and custom rules, proxies, and proxy groups.
- **Live views & usage**: connections, requests, DNS queries, logs, and traffic usage rankings.
- **Design**: Material You / Apple-style interaction with light and dark themes, continuous corners, and layouts adapting from phones to tablets, built on [prism_ui](https://github.com/chen08209/prism_ui).
- **Backup and restore** through WebDAV or local files.
- **Open source and ad-free**, licensed under GPL-3.0.

## Download

Get the latest unsigned `.hap` (`arm64-v8a`) and SHA-256 checksums (`SHA256SUMS` / `FlClash-*-SHA256SUMS`) from [GitHub Releases](https://github.com/Kepler16f/FlClash-ohos/releases/latest). Sign and sideload the `.hap` with DevEco Studio, HoKit, or another HarmonyOS signing utility.

## Usage

**HarmonyOS PC system tray.** With **Tools → General → Startup and background → Minimize on exit** enabled, clicking × hides the window once the FlClash icon appears in the status bar. Click the icon to reopen FlClash. To quit, right-click the icon and choose **Exit**.

**Import a profile from a link.** Opening a link in this form imports the subscription into FlClash. The `clashmeta://` and `flclash://` schemes work the same way.

```text
clash://install-config?url=<URL-encoded subscription link>
```

## Build from source

See [.github/workflows/build-ohos.yml](.github/workflows/build-ohos.yml) for the complete reproducible pipeline covering:

- OpenHarmony SDK (`26.0.0.821`) and Flutter-ohos (`oh-3.50.0-preview`)
- Rust (`aarch64-unknown-linux-ohos`) for the Concord core (`libconcord.so`)
- [`DreamistW/go-ohos-port`](https://github.com/DreamistW/go-ohos-port) `v0.1.0` (`go1.27.3`, `GOOS=openharmony`) for the bundled Tailscale runtime (`libconcord_tsnet.so`), verified for SHA-256 pinning and ELF compatibility by [.github/ohos_tsnet.py](.github/ohos_tsnet.py)
- Submodule patches (`.github/patches/`) and HAP packaging

```bash
git clone --recursive https://github.com/Kepler16f/FlClash-ohos.git
cd FlClash-ohos
flutter pub get
flutter build hap --release --target-platform ohos-arm64 --no-codesign
```

## Support

Please report HarmonyOS NEXT bugs and feature requests in [GitHub Issues](https://github.com/Kepler16f/FlClash-ohos/issues). For upstream documentation and changelog, visit [concord-net/FlClash](https://github.com/concord-net/FlClash).

## License

FlClash is released under the [GPL-3.0 license](LICENSE).
