import 'dart:async';
import 'dart:convert';
import 'dart:ui';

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

class NativeNavState {
  const NativeNavState({
    required this.visible,
    required this.floating,
    required this.glassMode,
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
  String? _lastPayload;
  double _barInset = 0;

  bool get isActive => _host != null;

  double get barInset => _barInset;

  @visibleForTesting
  void resetForTesting(NativeNavigationHost? host) {
    _host?.clearHandler();
    _host = host;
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

  Future<void> hide() async {
    final host = _host;
    if (host == null) {
      return;
    }
    const hiddenPayload =
        '{"visible":false,"floating":true,"glassMode":"none","currentIndex":0,'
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
