import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';

class OhosScrollGlass extends StatefulWidget {
  const OhosScrollGlass({super.key, required this.child});

  final Widget child;

  @override
  State<OhosScrollGlass> createState() => _OhosScrollGlassState();
}

class _OhosScrollGlassState extends State<OhosScrollGlass> {
  bool _moving = false;

  bool _onScroll(ScrollNotification notification) {
    if (notification.metrics.axis != Axis.vertical) return false;
    if (notification is ScrollUpdateNotification &&
        notification.scrollDelta != 0 &&
        !_moving) {
      setState(() => _moving = true);
    } else if (notification is ScrollEndNotification && _moving) {
      setState(() => _moving = false);
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final enabled = LiquidGlassScope.of(context);
    return NotificationListener<ScrollNotification>(
      onNotification: enabled || _moving ? _onScroll : null,
      child: LiquidGlassScope(
        enabled: enabled && !_moving,
        quality: LiquidGlassScope.qualityOf(context),
        child: widget.child,
      ),
    );
  }
}
