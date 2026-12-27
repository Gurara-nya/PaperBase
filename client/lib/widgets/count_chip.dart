import 'package:flutter/widgets.dart';

import '../ui/ui.dart';
import 'marks.dart';

/// A chip with a count. Its fill changes over and its count rolls.
class CountChip extends StatelessWidget {
  const CountChip({
    super.key,
    required this.label,
    this.count,
    this.color,
    this.level = SurfaceLevel.card,
    this.isBare = false,
    required this.selected,
    required this.onPressed,
  });

  final String label;
  final int? count;

  /// A collection's, shown as a dot.
  final int? color;
  final SurfaceLevel level;

  /// Has no fill of its own until it is picked, for a chip on a [Plate].
  final bool isBare;
  final bool selected;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return SpringBuilder(
      value: selected ? 1 : 0,
      spring: Springs.fade,
      builder: (context, value, _) {
        final share = value.clamp(0.0, 1.0);
        final ink = Color.lerp(
          colorScheme.onSurface,
          colorScheme.onPrimary,
          share,
        )!;
        return PressSurface(
          fill: Color.lerp(
            isBare
                ? colorScheme.primary.withValues(alpha: 0)
                : level.colorOf(colorScheme),
            colorScheme.primary,
            share,
          )!,
          shape: isBare
              ? AppShape.all(ReadingLayout.insetRadius)
              : AppShape.full,
          minimum: isBare
              ? const BoxConstraints(minHeight: listRowMinHeight)
              : const BoxConstraints(),
          onPressed: onPressed,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 7,
              children: [
                if (color case final color?)
                  Stack(
                    children: [
                      CollectionDot(color: color),
                      Opacity(
                        opacity: share,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: colorScheme.onPrimary,
                            shape: BoxShape.circle,
                          ),
                          child: const SizedBox.square(dimension: 9),
                        ),
                      ),
                    ],
                  ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  spacing: 7,
                  children: [
                    SwapText(
                      label,
                      style: AppTextStyle.footnote
                          .of(context, emphasized: true)
                          .copyWith(color: ink),
                    ),
                    if (count case final count?)
                      RollingNumber(
                        '$count',
                        style: AppTextStyle.caption1
                            .of(context)
                            .toTabular
                            .copyWith(color: ink.withValues(alpha: 0.7)),
                      ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
