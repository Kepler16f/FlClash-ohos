import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:path/path.dart' as p;
import 'package:setup_hooks/src/build.dart';
import 'package:setup_hooks/src/core_builder.dart';
import 'package:setup_hooks/src/error.dart';
import 'package:setup_hooks/src/target.dart';
import 'package:test/test.dart';

void main() {
  late Directory repository;
  late Directory packageRoot;
  late Directory outputShared;
  late Uri ohosClang;

  setUp(() {
    repository = Directory.systemTemp.createTempSync('setup_core_builder_');
    repository = Directory(repository.resolveSymbolicLinksSync());
    File(p.join(repository.path, 'pubspec.yaml'))
        .writeAsStringSync('name: x\n');
    Directory(p.join(repository.path, 'core')).createSync();
    packageRoot = Directory(p.join(repository.path, 'plugins', 'setup'))
      ..createSync(recursive: true);
    outputShared = Directory(p.join(repository.path, 'out'))..createSync();
    ohosClang = Uri.file(
      p.join(
        repository.path,
        'ndk',
        'llvm',
        'bin',
        'aarch64-unknown-linux-ohos-clang',
      ),
    );
  });

  tearDown(() {
    repository.deleteSync(recursive: true);
  });

  BuildInput buildInput({
    required OS os,
    required Architecture architecture,
    bool codeAssets = true,
    Uri? compiler,
    Directory? package,
    Map<String, Object?> userDefines = const {},
  }) {
    final builder = BuildInputBuilder()
      ..setupShared(
        packageRoot: (package ?? packageRoot).uri,
        packageName: 'setup',
        outputDirectoryShared: outputShared.uri,
        outputFile: repository.uri.resolve('output.json'),
        userDefines: PackageUserDefines(
          workspacePubspec: PackageUserDefinesSource(
            defines: userDefines,
            basePath: repository.uri,
          ),
        ),
      )
      ..setupBuildInput()
      ..config.setupBuild(linkingEnabled: false);
    if (codeAssets) {
      CodeAssetExtension(
        targetArchitecture: architecture,
        targetOS: os,
        linkModePreference: LinkModePreference.dynamic,
        cCompiler: compiler == null
            ? null
            : CCompilerConfig(
                compiler: compiler,
                archiver: compiler.resolve('llvm-ar'),
                linker: compiler.resolve('ld.lld'),
              ),
      ).setupBuildInput(builder);
    }
    return builder.build();
  }

  group('requestFor', () {
    test('returns null without code assets or on non-OHOS targets', () {
      const builder = CoreBuilder();

      expect(
        builder.requestFor(
          buildInput(
            os: OS.ohos,
            architecture: Architecture.arm64,
            codeAssets: false,
            compiler: ohosClang,
          ),
        ),
        isNull,
      );
      expect(
        builder.requestFor(
          buildInput(os: OS.linux, architecture: Architecture.x64),
        ),
        isNull,
      );
    });

    test('resolves the repository, target and NDK toolchain for OHOS', () {
      final request = const CoreBuilder().requestFor(
        buildInput(
          os: OS.ohos,
          architecture: Architecture.arm64,
          compiler: ohosClang,
        ),
      )!;

      expect(request.rootDir, repository.path);
      expect(request.harnessDir, p.join(packageRoot.path, 'setup_hooks'));
      expect(request.target, Target.openHarmonyArm64);
      expect(request.openHarmonyToolchain, isNotNull);
    });

    test('rejects an unsupported OHOS architecture', () {
      expect(
        () => const CoreBuilder().requestFor(
          buildInput(
            os: OS.ohos,
            architecture: Architecture.ia32,
            compiler: ohosClang,
          ),
        ),
        throwsA(isA<BuildException>()),
      );
    });

    test('fails when the package is not inside the repository', () {
      final elsewhere = Directory(
        p.join(repository.path, 'elsewhere', 'plugins', 'setup'),
      )..createSync(recursive: true);

      expect(
        () => const CoreBuilder().requestFor(
          buildInput(
            os: OS.ohos,
            architecture: Architecture.arm64,
            compiler: ohosClang,
            package: elsewhere,
          ),
        ),
        throwsA(isA<InfraError>()),
      );
    });
  });

  group('run', () {
    test(
      'reports read files and written directories as dependencies',
      () async {
        final goFile = p.join(repository.path, 'core', 'lib.go');
        final coreDir = p.join(
          repository.path,
          'libclash',
          'openharmony',
          'arm64-v8a',
        );
        BuildRequest? seen;
        final builder = CoreBuilder(
          build: (request) async {
            seen = request;
            return BuildReport(
              inputs: [goFile],
              outputs: [p.join(coreDir, 'libclash.so')],
              rebuilt: true,
            );
          },
        );
        final output = BuildOutputBuilder();

        await builder.run(
          input: buildInput(
            os: OS.ohos,
            architecture: Architecture.arm64,
            compiler: ohosClang,
          ),
          output: output,
        );

        expect(seen?.target, Target.openHarmonyArm64);
        expect(BuildOutput(output.json).dependencies, [
          Uri.file(goFile),
          Uri.directory(coreDir),
        ]);
      },
    );

    test('skips the build when build_assets is false', () async {
      var built = false;
      final builder = CoreBuilder(
        build: (_) async {
          built = true;
          throw StateError('unreachable');
        },
      );
      final output = BuildOutputBuilder();

      await builder.run(
        input: buildInput(
          os: OS.ohos,
          architecture: Architecture.arm64,
          compiler: ohosClang,
          userDefines: {'build_assets': false},
        ),
        output: output,
      );

      expect(built, isFalse);
      expect(BuildOutput(output.json).dependencies, isEmpty);
    });
  });
}
