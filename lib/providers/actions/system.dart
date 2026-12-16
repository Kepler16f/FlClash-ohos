part of '../action.dart';

@Riverpod(keepAlive: true)
class SystemAction extends _$SystemAction {
  CoreController get _core => ref.read(coreHandlerProvider);

  SystemExitCoordinator? _exitCoordinator;

  @override
  void build() {}

  Future<List<Package>> getPackages() async {
    if (system.isOhos) {
      final accessControl = ref.read(vpnSettingProvider).accessControlProps;
      return loadOhosPackages([
        ...accessControl.acceptList,
        ...accessControl.rejectList,
      ]);
    }
    final packages = await app?.getPackages() ?? [];
    if (!listEquals(packages, ref.read(packagesProvider))) {
      ref.read(packagesProvider.notifier).value = packages;
    }
    return ref.read(packagesProvider);
  }

  List<Package> _ohosPackageListOf(Map<String, String> entries) {
    return [
      for (final entry in entries.entries)
        Package(
          packageName: entry.key,
          label: entry.value.isNotEmpty ? entry.value : entry.key,
          system: false,
          internet: true,
          lastUpdateTime: 0,
        ),
    ]..sort((a, b) => a.packageName.compareTo(b.packageName));
  }

  Map<String, String> _mergedOhosPackageMap(
    Map<String, String> saved,
    Iterable<String> extraPackageNames,
  ) {
    final merged = <String, String>{...saved};
    for (final name in extraPackageNames) {
      final trimmed = name.trim();
      if (trimmed.isNotEmpty) {
        merged.putIfAbsent(trimmed, () => trimmed);
      }
    }
    return merged;
  }

  List<Package> _syncOhosPackages(
    Map<String, String> saved,
    Iterable<String> extraPackageNames,
  ) {
    final packages = _ohosPackageListOf(
      _mergedOhosPackageMap(saved, extraPackageNames),
    );
    if (!listEquals(packages, ref.read(packagesProvider))) {
      ref.read(packagesProvider.notifier).value = packages;
    }
    return ref.read(packagesProvider);
  }

  Future<Map<String, String>> getOhosPackageMap([
    Iterable<String> extraPackageNames = const [],
  ]) async {
    final saved = await preferences.getOhosPackages();
    final merged = _mergedOhosPackageMap(saved, extraPackageNames);
    return Map<String, String>.fromEntries(
      merged.entries.toList()..sort((a, b) => a.key.compareTo(b.key)),
    );
  }

  Future<List<Package>> loadOhosPackages([
    Iterable<String> extraPackageNames = const [],
  ]) async {
    final saved = await preferences.getOhosPackages();
    return _syncOhosPackages(saved, extraPackageNames);
  }

  Future<List<Package>> pickOhosPackages([
    Iterable<String> extraPackageNames = const [],
  ]) async {
    final picked = await app?.getPackages() ?? [];
    if (picked.isEmpty) {
      return const [];
    }
    final saved = await preferences.getOhosPackages();
    final updated = <String, String>{...saved};
    for (final package in picked) {
      updated[package.packageName] = package.label.isNotEmpty
          ? package.label
          : package.packageName;
    }
    await preferences.saveOhosPackages(updated);
    _syncOhosPackages(updated, extraPackageNames);
    return picked;
  }

  Future<List<Package>> saveOhosPackages(
    Map<String, String> entries, [
    Iterable<String> extraPackageNames = const [],
  ]) async {
    final cleaned = <String, String>{};
    for (final entry in entries.entries) {
      final key = entry.key.trim();
      if (key.isEmpty) {
        continue;
      }
      final label = entry.value.trim();
      cleaned[key] = label.isNotEmpty ? label : key;
    }
    await preferences.saveOhosPackages(cleaned);
    return _syncOhosPackages(cleaned, extraPackageNames);
  }

  Future<List<String>> getChinaPackageNames() async {
    return await app?.getChinaPackageNames() ?? [];
  }

  Future<bool> isInstalledAppsPermissionGranted() async {
    return await app?.isInstalledAppsPermissionGranted() ?? true;
  }

  Future<bool> requestInstalledAppsPermission() async {
    return await app?.requestInstalledAppsPermission() ?? false;
  }

  Future<bool> requestLocalNetworkPermission() async {
    return await app?.requestLocalNetworkPermission() ?? true;
  }

  Future<bool?> openAppSettings() async {
    return app?.openAppSettings();
  }

  Future<bool?> openCertificateSettings({bool userCredentials = false}) async {
    return app?.openCertificateSettings(userCredentials: userCredentials);
  }

  Future<void> handleExit([bool needSave = true]) {
    ref.read(runClockProvider.notifier).endFeedForExit();
    final coordinator = _exitCoordinator ??= SystemExitCoordinator(
      watchdogDuration: exitWatchdogDuration,
      // sing-box's FatalStopTimeout, which bounds its whole close, the system
      // proxy reset included.
      restoreDeadline: const Duration(seconds: 10),
      restoreSystemProxy: restoreSystemProxy,
      closeWindow: closeWindow,
      closeCore: closeCore,
      exitApplication: exitApplication,
    );
    return coordinator.exit(cleanup: () => cleanupExitResources(needSave));
  }

  @protected
  Duration get exitWatchdogDuration => const Duration(seconds: 3);

  @protected
  Future<void> cleanupExitResources(bool needSave) async {
    final saveOperation = needSave ? _savePreferencesSafely() : null;
    final tray = trayPort;
    if (tray != null) {
      await tray.shutdown().onError<Object>((error, stackTrace) {
        commonPrint.log(
          'Tray shutdown failed: ${compactError(error)}',
          logLevel: LogLevel.error,
        );
      });
    }
    await Future.wait([?saveOperation, bootGuard.markClosed()]);
  }

  @protected
  Future<void> restoreSystemProxy() async {
    await systemProxyQueue?.close();
  }

  Future<void> _savePreferencesSafely() async {
    try {
      await savePreferences();
    } catch (error) {
      commonPrint.log(
        'Preferences save failed: ${compactError(error)}',
        logLevel: LogLevel.error,
      );
    }
  }

  @protected
  Future<void> savePreferences() async {
    final port = windowPort;
    if (port != null) {
      try {
        final current = ref.read(windowSettingProvider);
        final geometry = await port.captureNormalGeometry(current);
        if (geometry != null) {
          ref.read(windowSettingProvider.notifier).value = geometry;
        }
      } catch (error) {
        commonPrint.log(
          'Window geometry capture failed: ${compactError(error)}',
          logLevel: LogLevel.warning,
        );
      }
    }
    await preferences.saveConfig(ref.read(configProvider));
  }

  @protected
  Future<void> closeWindow() async {
    await windowPort?.close();
  }

  @protected
  Future<void> closeCore() async {
    await ref.read(usageActionProvider.notifier).collectLast();
    await _core.close();
    commonPrint.log('exit');
  }

  @protected
  Future<void> exitApplication() async {
    await system.exit();
    windowPort?.forceExit();
  }

  Future<void> handleClose([bool exit = true]) async {
    if (ref.read(appSettingProvider).minimizeOnExit || !exit) {
      if (system.isDesktop) {
        await _savePreferencesSafely();
      }
      await app?.moveTaskToBack();
      await windowPort?.hide();
    } else {
      await handleExit();
    }
  }

  Future<void> updateVisible() async {
    await windowPort?.toggle();
  }

  void updateTun() {
    ref
        .read(patchClashConfigProvider.notifier)
        .update((state) => state.copyWith.tun(enable: !state.tun.enable));
  }

  void updateSystemProxy() {
    ref
        .read(networkSettingProvider.notifier)
        .update((state) => state.copyWith(systemProxy: !state.systemProxy));
  }

  Future<void> copyProxyEnv() async {
    final port = ref.read(
      patchClashConfigProvider.select((state) => state.mixedPort),
    );
    await Clipboard.setData(
      ClipboardData(text: proxyEnvCommand(port, isWindows: system.isWindows)),
    );
  }

  void updateAutoLaunch() {
    ref
        .read(appSettingProvider.notifier)
        .update((state) => state.copyWith(autoLaunch: !state.autoLaunch));
  }

  /// Logs a tray the platform refuses rather than throwing, as the first
  /// show at startup has no caller to report to.
  Future<void> updateTray() async {
    try {
      await trayPort?.update(
        trayState: ref.read(trayStateProvider),
        traffic: ref.read(
          trafficsProvider.select(
            (state) => state.list.safeLast(const Traffic()),
          ),
        ),
        read: globalState.container.read,
      );
    } catch (error) {
      commonPrint.log(
        'Tray operation failed: ${compactError(error)}',
        logLevel: LogLevel.error,
      );
    }
  }

  Future<void> updateLocalIp() async {
    await Future.delayed(commonDuration);
    ref.read(localIpProvider.notifier).value = await getLocalIpAddress();
  }

  Future<Map<String, DateTime>> getFileModifiedTimes(Iterable<String> paths) {
    return app?.getFileModifiedTimes(paths) ?? Future.value(const {});
  }
}
