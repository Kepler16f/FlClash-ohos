import 'package:code_assets/code_assets.dart';
import 'package:setup_hooks/src/error.dart';
import 'package:setup_hooks/src/target.dart';
import 'package:test/test.dart';

void main() {
  group('resolve', () {
    test('finds OpenHarmony targets for supported GOARCH values', () {
      expect(
        Target.resolve(platform: 'openharmony', goarch: 'arm64'),
        Target.openHarmonyArm64,
      );
      expect(
        Target.resolve(platform: 'openharmony', goarch: 'arm'),
        Target.openHarmonyArm,
      );
      expect(
        Target.resolve(platform: 'openharmony', goarch: 'amd64'),
        Target.openHarmonyAmd64,
      );
    });

    test('rejects unsupported GOARCH or non-OpenHarmony platforms', () {
      expect(
        () => Target.resolve(platform: 'openharmony', goarch: 'riscv64'),
        throwsA(isA<BuildException>()),
      );
      expect(
        () => Target.resolve(platform: 'linux', goarch: 'arm64'),
        throwsA(isA<BuildException>()),
      );
    });
  });

  test('maps OpenHarmony targets to NDK triples', () {
    expect(Target.openHarmonyArm64.ndkTriple, 'aarch64-unknown-linux-ohos');
    expect(Target.openHarmonyArm.ndkTriple, 'armv7a-unknown-linux-ohos');
    expect(Target.openHarmonyAmd64.ndkTriple, 'x86_64-unknown-linux-ohos');
  });

  test('maps OpenHarmony CodeConfig to Rust target triples', () {
    final arm64 = CodeConfig(
      targetArchitecture: Architecture.arm64,
      targetOS: OS.ohos,
      linkModePreference: LinkModePreference.dynamic,
    );
    expect(rustTargetTriple(arm64), 'aarch64-unknown-linux-ohos');
  });
}
