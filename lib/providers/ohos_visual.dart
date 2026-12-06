import 'dart:async';

import 'package:fl_clash/common/common.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

enum OhosGlassStyle { immersiveLight, liquidGlass }

@immutable
class OhosVisualProps {
  const OhosVisualProps({
    this.style = OhosGlassStyle.immersiveLight,
    this.immersiveControls = false,
  });

  final OhosGlassStyle style;
  final bool immersiveControls;

  OhosVisualProps copyWith({
    OhosGlassStyle? style,
    bool? immersiveControls,
  }) => OhosVisualProps(
    style: style ?? this.style,
    immersiveControls: immersiveControls ?? this.immersiveControls,
  );

  Map<String, Object?> toJson() => {
    'style': style.name,
    'immersiveControls': immersiveControls,
  };

  factory OhosVisualProps.fromJson(
    Map<String, Object?>? json, {
    required bool defaultImmersiveControls,
  }) {
    if (json == null) {
      return OhosVisualProps(
        style: OhosGlassStyle.immersiveLight,
        immersiveControls: defaultImmersiveControls,
      );
    }
    final rawStyle = json['style'];
    final style = rawStyle == OhosGlassStyle.liquidGlass.name
        ? OhosGlassStyle.liquidGlass
        : OhosGlassStyle.immersiveLight;
    final rawControls = json['immersiveControls'];
    final immersiveControls = rawControls is bool
        ? rawControls
        : defaultImmersiveControls;
    return OhosVisualProps(
      style: style,
      immersiveControls: immersiveControls,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is OhosVisualProps &&
      other.style == style &&
      other.immersiveControls == immersiveControls;

  @override
  int get hashCode => Object.hash(style, immersiveControls);
}

class OhosVisualSettingNotifier extends Notifier<OhosVisualProps> {
  OhosVisualSettingNotifier([this._initial = const OhosVisualProps()]);

  final OhosVisualProps _initial;

  @override
  OhosVisualProps build() => _initial;

  void update(OhosVisualProps Function(OhosVisualProps state) cb) {
    final next = cb(state);
    if (next == state) {
      return;
    }
    state = next;
    unawaited(preferences.saveOhosVisual(next.toJson()));
  }
}

final ohosVisualSettingProvider =
    NotifierProvider<OhosVisualSettingNotifier, OhosVisualProps>(
      OhosVisualSettingNotifier.new,
    );
