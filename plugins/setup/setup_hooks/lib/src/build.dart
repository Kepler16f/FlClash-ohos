import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;

import 'build_cache.dart';
import 'error.dart';
import 'fingerprint.dart';
import 'go_builder.dart';
import 'options.dart';
import 'target.dart';

final _log = Logger('setup_hooks');

class OpenHarmonyToolchain {
  const OpenHarmonyToolchain({required this.clangDirectory});

  final String clangDirectory;

  String clangFor(Target target) =>
      p.join(clangDirectory, '${target.ndkTriple}-clang');
}

class BuildRequest {
  const BuildRequest({
    required this.rootDir,
    required this.target,
    this.harnessDir,
    this.openHarmonyToolchain,
  });

  final String rootDir;
  final Target target;
  final String? harnessDir;
  final OpenHarmonyToolchain? openHarmonyToolchain;
}

class BuildReport {
  const BuildReport({
    required this.inputs,
    required this.outputs,
    required this.rebuilt,
  });

  final List<String> inputs;
  final List<String> outputs;
  final bool rebuilt;

  List<String> get outputDirectories =>
      {for (final output in outputs) p.dirname(output)}.toList()..sort();
}

Future<BuildReport> buildPlatform(BuildRequest request) async {
  final stopwatch = Stopwatch()..start();
  final target = request.target;
  if (request.openHarmonyToolchain == null) {
    throw BuildException('OpenHarmony target $target needs an NDK toolchain');
  }
  final rootDir = request.rootDir;
  final config = BuildConfig.load(rootDir: rootDir);
  final cache = BuildCache(rootDir: rootDir);
  final notice = BuildNotice();
  final harnessInputs = switch (request.harnessDir) {
    null => const <String>[],
    final dir => collectPackageInputs(dir),
  };

  final core = await GoBuilder(
    rootDir: rootDir,
    config: config,
    cache: cache,
    notice: notice,
    harnessInputs: harnessInputs,
    openHarmonyToolchain: request.openHarmonyToolchain,
  ).build(target);
  _log.info('Done in ${stopwatch.elapsed}: ${core.primaryOutput}');
  return BuildReport(
    inputs: core.inputs.toSet().toList()..sort(),
    outputs: core.outputs.toSet().toList()..sort(),
    rebuilt: core.rebuilt,
  );
}
