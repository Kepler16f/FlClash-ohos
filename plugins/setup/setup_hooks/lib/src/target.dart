import 'package:code_assets/code_assets.dart';

import 'error.dart';

class Target {
  const Target({required this.goos, required this.goarch, required this.abi});

  final String goos;
  final String goarch;
  final String abi;

  static const openHarmonyArm = Target(
    goos: 'openharmony',
    goarch: 'arm',
    abi: 'armeabi-v7a',
  );
  static const openHarmonyArm64 = Target(
    goos: 'openharmony',
    goarch: 'arm64',
    abi: 'arm64-v8a',
  );
  static const openHarmonyAmd64 = Target(
    goos: 'openharmony',
    goarch: 'amd64',
    abi: 'x86_64',
  );

  static const all = [openHarmonyArm, openHarmonyArm64, openHarmonyAmd64];

  static List<Target> forPlatform(String platform) =>
      all.where((target) => target.platformDir == platform).toList();

  static Target resolve({required String platform, required String goarch}) {
    for (final target in forPlatform(platform)) {
      if (target.goarch == goarch) return target;
    }
    throw BuildException('No $platform Core target for GOARCH $goarch');
  }

  bool get isLib => goos == 'openharmony';

  String get platformDir => goos;

  String get ndkTriple => switch (abi) {
    'armeabi-v7a' => 'armv7a-unknown-linux-ohos',
    'arm64-v8a' => 'aarch64-unknown-linux-ohos',
    'x86_64' => 'x86_64-unknown-linux-ohos',
    _ => throw BuildException('Not an OpenHarmony target: $this'),
  };

  @override
  String toString() => '$goos/$goarch';
}

String rustTargetTriple(CodeConfig code) {
  final arch = switch (code.targetArchitecture) {
    Architecture.arm64 => 'aarch64',
    Architecture.x64 => 'x86_64',
    Architecture.arm when code.targetOS == OS.ohos => 'armv7',
    final other => throw BuildException('No Rust target for $other'),
  };
  return switch (code.targetOS) {
    OS.ohos => '$arch-unknown-linux-ohos',
    OS.macOS => '$arch-apple-darwin',
    OS.linux => '$arch-unknown-linux-gnu',
    OS.windows => '$arch-pc-windows-msvc',
    final other => throw BuildException('No Rust target for $other'),
  };
}
