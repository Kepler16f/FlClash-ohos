import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';

class PackageListItem extends StatelessWidget {
  final Package package;
  final bool value;
  final void Function(bool?) onChanged;

  const PackageListItem({
    super.key,
    required this.package,
    required this.value,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return ListItem.checkbox(
      leading: PackageIcon(
        packageName: package.packageName,
        size: 48,
        fallback: _PackageIconFallback(label: package.label),
      ),
      title: Text(
        package.label,
        style: const TextStyle(overflow: TextOverflow.ellipsis),
        maxLines: 1,
      ),
      subtitle: Text(
        package.packageName,
        style: const TextStyle(overflow: TextOverflow.ellipsis),
        maxLines: 1,
      ),
      value: value,
      onChanged: onChanged,
    );
  }
}

class _PackageIconFallback extends StatelessWidget {
  final String label;

  const _PackageIconFallback({required this.label});

  @override
  Widget build(BuildContext context) {
    final mark = monogramMark(label.trim());
    final body = (48 * appIconBodies.linux).roundToDouble();
    if (mark.isNotEmpty) {
      return Center(
        child: InsetWell(
          size: body,
          label: mark,
          padding: const EdgeInsets.all(6),
          style: AppTextStyle.title3.of(context, emphasized: true),
        ),
      );
    }
    final colorScheme = context.colorScheme;
    return Center(
      child: SizedBox.square(
        dimension: body,
        child: DecoratedBox(
          decoration: ShapeDecoration(
            color: SurfaceLevel.inset.colorOf(colorScheme),
            shape: AppShape.all(AppCorner.fit(body)),
          ),
          child: Center(
            child: GlyphIcon(
              AppGlyphs.appsList,
              size: 20,
              color: colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }
}
