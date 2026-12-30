import 'package:fl_clash/pages/ohos_scroll_glass.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/prism_ui.dart';

void main() {
  for (final axis in Axis.values) {
    testWidgets('OHOS glass changes only at vertical scroll edges: $axis', (
      tester,
    ) async {
      final states = <bool>[];
      var builds = 0;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: LiquidGlassScope(
            enabled: true,
            quality: LiquidGlassQuality.standard,
            child: OhosScrollGlass(
              child: Builder(
                builder: (context) {
                  builds++;
                  return Column(
                    children: [
                      Builder(
                        builder: (context) {
                          states.add(LiquidGlassScope.of(context));
                          expect(
                            LiquidGlassScope.qualityOf(context),
                            LiquidGlassQuality.standard,
                          );
                          return const SizedBox.shrink();
                        },
                      ),
                      Expanded(
                        child: ListView.builder(
                          scrollDirection: axis,
                          itemExtent: 64,
                          itemCount: 2000,
                          itemBuilder: (_, index) => Text('$index'),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      );
      final vertical = axis == Axis.vertical;
      final gesture = await tester.startGesture(const Offset(300, 400));
      for (var i = 0; i < 8; i++) {
        await gesture.moveBy(
          vertical ? const Offset(0, -32) : const Offset(-32, 0),
        );
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(states, vertical ? [true, false] : [true]);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(states, vertical ? [true, false, true] : [true]);
      expect(builds, 1);
    });
  }
}
