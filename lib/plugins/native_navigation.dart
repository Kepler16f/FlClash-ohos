import 'dart:async';
import 'dart:convert';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class NativeNavItem {
  const NativeNavItem({required this.id, required this.label});

  final String id;
  final String label;

  Map<String, Object?> toJson() => {'id': id, 'label': label};
}

class NativeNavigationCapabilities {
  const NativeNavigationCapabilities({
    this.sdkApiVersion = 0,
    this.supportsImmersiveMaterial = false,
  });

  final int sdkApiVersion;
  final bool supportsImmersiveMaterial;

  bool get isHarmonyOs7 => sdkApiVersion >= 23 && supportsImmersiveMaterial;
}

class NativeNavState {
  const NativeNavState({
    required this.visible,
    required this.floating,
    required this.glassMode,
    this.immersiveControls = false,
    required this.currentIndex,
    required this.items,
    required this.isDark,
    required this.pureBlack,
    required this.primaryColor,
    required this.surfaceColor,
    required this.unselectedColor,
  });

  final bool visible;
  final bool floating;
  final LiquidGlassMode glassMode;
  final bool immersiveControls;
  final int currentIndex;
  final List<NativeNavItem> items;
  final bool isDark;
  final bool pureBlack;
  final Color primaryColor;
  final Color surfaceColor;
  final Color unselectedColor;

  static String colorToArgbHex(Color color) {
    final hex = color
        .toARGB32()
        .toRadixString(16)
        .padLeft(8, '0')
        .toUpperCase();
    return '#$hex';
  }

  Map<String, Object?> toJson() => {
    'visible': visible,
    'floating': floating,
    'glassMode': glassMode.name,
    'immersiveControls': immersiveControls,
    'currentIndex': currentIndex,
    'items': [for (final item in items) item.toJson()],
    'isDark': isDark,
    'pureBlack': pureBlack,
    'primaryColor': colorToArgbHex(primaryColor),
    'surfaceColor': colorToArgbHex(surfaceColor),
    'unselectedColor': colorToArgbHex(unselectedColor),
  };
}

abstract interface class NativeNavigationHost {
  Future<void> syncState(String payload);

  Future<void> setColorMode(String mode);

  Future<NativeNavigationCapabilities> getCapabilities();

  void setHandler({
    required void Function(PageLabel label) onTabSelected,
    required void Function(double inset) onBarMetrics,
  });

  void clearHandler();
}

class _MethodChannelNativeNavigationHost implements NativeNavigationHost {
  _MethodChannelNativeNavigationHost()
    : _channel = const MethodChannel('$packageName/native_navigation');

  final MethodChannel _channel;
  void Function(PageLabel label)? _onTabSelected;
  void Function(double inset)? _onBarMetrics;

  @override
  Future<void> syncState(String payload) async {
    await _channel.invokeMethod<bool>('syncState', payload);
  }

  @override
  Future<void> setColorMode(String mode) async {
    await _channel.invokeMethod<bool>('setColorMode', mode);
  }

  @override
  Future<NativeNavigationCapabilities> getCapabilities() async {
    final raw = await _channel.invokeMethod<Map<Object?, Object?>>(
      'getCapabilities',
    );
    if (raw == null) {
      return const NativeNavigationCapabilities();
    }
    final sdkApiVersion = switch (raw['sdkApiVersion']) {
      final num value => value.toInt(),
      _ => 0,
    };
    final supportsImmersiveMaterial = raw['supportsImmersiveMaterial'] == true;
    return NativeNavigationCapabilities(
      sdkApiVersion: sdkApiVersion,
      supportsImmersiveMaterial: supportsImmersiveMaterial,
    );
  }

  @override
  void setHandler({
    required void Function(PageLabel label) onTabSelected,
    required void Function(double inset) onBarMetrics,
  }) {
    _onTabSelected = onTabSelected;
    _onBarMetrics = onBarMetrics;
    _channel.setMethodCallHandler(_handleCall);
  }

  @override
  void clearHandler() {
    _onTabSelected = null;
    _onBarMetrics = null;
    _channel.setMethodCallHandler(null);
  }

  Future<Object?> _handleCall(MethodCall call) async {
    switch (call.method) {
      case 'onTabSelected':
        final args = call.arguments;
        if (args is Map) {
          final id = args['id'];
          if (id is String) {
            for (final label in PageLabel.values) {
              if (label.name == id) {
                _onTabSelected?.call(label);
                break;
              }
            }
          }
        }
        return true;
      case 'onBarMetrics':
        final args = call.arguments;
        if (args is Map) {
          final inset = args['inset'];
          if (inset is num) {
            _onBarMetrics?.call(inset.toDouble());
          }
        }
        return true;
      default:
        throw MissingPluginException();
    }
  }
}

class NativeNavigation {
  NativeNavigation._();

  static final instance = NativeNavigation._();

  NativeNavigationHost? _host = system.isOhos
      ? _MethodChannelNativeNavigationHost()
      : null;
  NativeNavigationCapabilities _capabilities =
      const NativeNavigationCapabilities();
  String? _lastPayload;
  double _barInset = 0;

  bool get isActive => _host != null;

  NativeNavigationCapabilities get capabilities => _capabilities;

  bool get isHarmonyOs7 => _capabilities.isHarmonyOs7;

  double get barInset => _barInset;

  Future<NativeNavigationCapabilities> initCapabilities() async {
    final host = _host;
    if (host == null) {
      return _capabilities;
    }
    try {
      _capabilities = await host.getCapabilities();
    } on PlatformException {
      _capabilities = const NativeNavigationCapabilities();
    } on MissingPluginException {
      _capabilities = const NativeNavigationCapabilities();
    }
    return _capabilities;
  }

  @visibleForTesting
  void resetForTesting(
    NativeNavigationHost? host, {
    NativeNavigationCapabilities capabilities =
        const NativeNavigationCapabilities(),
  }) {
    _host?.clearHandler();
    _host = host;
    _capabilities = capabilities;
    _lastPayload = null;
    _barInset = 0;
  }

  void attach({
    required void Function(PageLabel label) onTabSelected,
    required void Function(double inset) onBarMetrics,
  }) {
    final host = _host;
    if (host == null) {
      return;
    }
    host.setHandler(
      onTabSelected: onTabSelected,
      onBarMetrics: (inset) {
        _barInset = inset;
        onBarMetrics(inset);
      },
    );
  }

  void detach() {
    _host?.clearHandler();
  }

  Future<void> syncState(NativeNavState state) async {
    final host = _host;
    if (host == null) {
      return;
    }
    final payload = jsonEncode(state.toJson());
    if (payload == _lastPayload) {
      return;
    }
    _lastPayload = payload;
    try {
      await host.syncState(payload);
    } on PlatformException {
      _lastPayload = null;
    } on MissingPluginException {
      _lastPayload = null;
    }
  }

  /// Syncs the effective color mode of the Flutter app to the native layer so
  /// system-rendered surfaces (e.g. the HDS immersive bottom bar material)
  /// follow the in-app theme instead of the system color mode.
  /// [mode] is one of 'system', 'light', 'dark'.
  Future<void> setColorMode(String mode) async {
    final host = _host;
    if (host == null) {
      return;
    }
    try {
      await host.setColorMode(mode);
    } on PlatformException {
      // Ignored: older native builds may not implement this method.
    } on MissingPluginException {
      // Ignored.
    }
  }

  Future<void> hide() async {
    final host = _host;
    if (host == null) {
      return;
    }
    const hiddenPayload =
        '{"visible":false,"floating":true,"glassMode":"none",'
        '"immersiveControls":false,"currentIndex":0,'
        '"items":[],"isDark":false,"pureBlack":false,"primaryColor":"#FF007AFF",'
        '"surfaceColor":"#FFF2F2F7","unselectedColor":"#FF636366"}';
    if (_lastPayload == hiddenPayload) {
      return;
    }
    _lastPayload = hiddenPayload;
    try {
      await host.syncState(hiddenPayload);
    } on PlatformException {
      _lastPayload = null;
    } on MissingPluginException {
      _lastPayload = null;
    }
  }
}

final nativeNavigation = NativeNavigation.instance;
