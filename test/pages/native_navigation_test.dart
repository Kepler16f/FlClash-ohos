import 'dart:convert';

import 'package:fl_clash/common/app_ports.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/pages/home.dart';
import 'package:fl_clash/plugins/native_navigation.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/views/navigation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/prism_ui.dart';

import '../helpers/test_app.dart';

class _FakeNativeNavigationHost implements NativeNavigationHost {
  final payloads = <Map<String, Object?>>[];
  void Function(PageLabel label)? onTabSelected;
  void Function(double inset)? onBarMetrics;

  Map<String, Object?> get latest => payloads.last;

  @override
  Future<void> syncState(String payload) async {
    payloads.add(jsonDecode(payload) as Map<String, Object?>);
  }

  @override
  Future<void> setColorMode(String mode) async {}

  @override
  Future<NativeNavigationCapabilities> getCapabilities() async =>
      const NativeNavigationCapabilities(
        sdkApiVersion: 23,
        supportsImmersiveMaterial: true,
      );

  @override
  void setHandler({
    required void Function(PageLabel label) onTabSelected,
    required void Function(double inset) onBarMetrics,
  }) {
    this.onTabSelected = onTabSelected;
    this.onBarMetrics = onBarMetrics;
  }

  @override
  void clearHandler() {
    onTabSelected = null;
    onBarMetrics = null;
  }
}

void main() {
  late _FakeNativeNavigationHost host;
  late ProviderContainer container;

  setUp(() {
    navigationPort = navigation;
    addTearDown(() => navigationPort = null);
    host = _FakeNativeNavigationHost();
    nativeNavigation.resetForTesting(host);
    addTearDown(() => nativeNavigation.resetForTesting(null));
    container = ProviderContainer(
      overrides: [
        navigationItemsStateProvider.overrideWithValue(
          NavigationItemsState(
            value: [
              NavigationItem(
                glyph: AppGlyphs.dashboard,
                label: PageLabel.dashboard,
                builder: (_) => const _InsetProbe(),
              ),
              NavigationItem(
                glyph: AppGlyphs.proxies,
                label: PageLabel.proxies,
                builder: (_) => const SizedBox.shrink(),
              ),
              NavigationItem(
                glyph: AppGlyphs.profiles,
                label: PageLabel.profiles,
                builder: (_) => const SizedBox.shrink(),
              ),
              NavigationItem(
                glyph: AppGlyphs.tools,
                label: PageLabel.tools,
                builder: (_) => const SizedBox.shrink(),
              ),
            ],
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    globalState.container = container;
  });

  Future<void> pumpMobileHome(WidgetTester tester) async {
    const size = Size(400, 860);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    container.read(viewSizeProvider.notifier).value = size;

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const TestApp(includeNavigatorKey: false, child: HomePage()),
      ),
    );
    await tester.pump();
  }

  testWidgets(
    'replaces Flutter bottom bar with native state sync and handles taps',
    (tester) async {
      await pumpMobileHome(tester);

      expect(find.byType(NavigationDock), findsNothing);
      expect(find.byType(NavigationBar), findsNothing);
      expect(host.payloads, isNotEmpty);
      expect(host.latest['visible'], isTrue);
      expect(host.latest['floating'], isTrue);
      expect(host.latest['glassMode'], 'none');
      expect(host.latest['currentIndex'], 0);
      expect((host.latest['items'] as List).length, 4);

      host.onTabSelected?.call(PageLabel.profiles);
      await tester.pumpAndSettle();

      expect(container.read(currentPageLabelProvider), PageLabel.profiles);
      expect(host.latest['currentIndex'], 2);
    },
  );

  testWidgets(
    'syncs native immersive light tier, floating mode, and bar inset',
    (tester) async {
      await pumpMobileHome(tester);

      container
          .read(themeSettingProvider.notifier)
          .update(
            (state) => state.copyWith(liquidGlass: LiquidGlassMode.ultra),
          );
      await tester.pump();
      expect(host.latest['glassMode'], 'ultra');

      container
          .read(appSettingProvider.notifier)
          .update((state) => state.copyWith(floatingNavigationBar: false));
      await tester.pump();
      expect(host.latest['floating'], isFalse);

      host.onBarMetrics?.call(92);
      await tester.pump();
      expect(_InsetProbe.lastInset, 92);
    },
  );

  testWidgets('hides native bar when a route is pushed and restores on pop', (
    tester,
  ) async {
    await pumpMobileHome(tester);
    expect(host.latest['visible'], isTrue);

    final nav = Navigator.of(tester.element(find.byType(HomePage)));
    nav.push(
      PageRouteBuilder<void>(pageBuilder: (_, _, _) => const SizedBox.expand()),
    );
    await tester.pumpAndSettle();
    expect(host.latest['visible'], isFalse);

    nav.pop();
    await tester.pumpAndSettle();
    expect(host.latest['visible'], isTrue);
  });

  testWidgets('hides native bar in desktop layout', (tester) async {
    const size = Size(1200, 800);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    container.read(viewSizeProvider.notifier).value = size;

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const TestApp(includeNavigatorKey: false, child: HomePage()),
      ),
    );
    await tester.pump();

    expect(find.byType(NavigationSidebar), findsOneWidget);
    expect(host.latest['visible'], isFalse);
  });

  testWidgets('switches to Flutter liquid glass bar and syncs immersiveControls', (
    tester,
  ) async {
    await pumpMobileHome(tester);

    container
        .read(ohosVisualSettingProvider.notifier)
        .update((state) => state.copyWith(immersiveControls: true));
    await tester.pump();
    expect(host.latest['immersiveControls'], isTrue);

    container
        .read(ohosVisualSettingProvider.notifier)
        .update((state) => state.copyWith(style: OhosGlassStyle.liquidGlass));
    await tester.pumpAndSettle();

    expect(find.byType(NavigationDock), findsOneWidget);
    expect(host.latest['visible'], isFalse);
  });
}

class _InsetProbe extends StatelessWidget {
  const _InsetProbe();

  static double lastInset = -1;

  @override
  Widget build(BuildContext context) {
    lastInset = context.bottomInset;
    return const SizedBox.shrink();
  }
}
