import 'dart:ui' show lerpDouble;

import 'package:flutter/widgets.dart';

import '../../app/theme.dart';
import '../../ui/ui.dart';
import '../../widgets/plate.dart';

/// What the bar over a selection or a highlight can do.
class MarkAction {
  const MarkAction(this.glyph, this.label, this.onPressed);

  final Glyph glyph;
  final String label;
  final VoidCallback onPressed;

  String get shortLabel => switch (label) {
    '写批注' => '批注',
    '引用到笔记' => '笔记',
    '就这段提问' => '提问',
    '到知识库里查' => '查证',
    '删除划线' => '删除',
    _ => label,
  };
}

/// Colors and actions over a stretch of text.
class MarkBar extends StatelessWidget {
  const MarkBar({
    super.key,
    required this.selected,
    required this.onColor,
    required this.actions,
  });

  /// The color in use; null for text that has none yet.
  final int? selected;
  final ValueChanged<int> onColor;
  final List<MarkAction> actions;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Plate(
      radius: 22,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: highlightColors.length * 34.0 + 6 + actions.length * 36.0,
        ),
        child: MotionWrap(
          isCentered: true,
          spacing: 6,
          runSpacing: 4,
          children: [
            Row(
              key: const ValueKey('colors'),
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final (index, color) in highlightColors.indexed)
                  Tooltip(
                    message: '${highlightNames[index]}色划线',
                    child: PressSurface(
                      fill: Colors.transparent,
                      shape: AppShape.circle,
                      onPressed: () => onColor(index),
                      child: SizedBox.square(
                        dimension: 34,
                        child: Center(
                          child: SpringBuilder(
                            value: selected == index ? 1 : 0,
                            spring: Springs.lively,
                            builder: (context, value, _) => Container(
                              width: 18 + 4 * value,
                              height: 18 + 4 * value,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: color,
                                border: Border.all(
                                  width: 2.5 * value.clamp(0, 1),
                                  color: colorScheme.onSurface.withValues(
                                    alpha: value.clamp(0, 1),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            Wrap(
              key: const ValueKey('actions'),
              alignment: WrapAlignment.center,
              children: [
                for (final action in actions)
                  Tooltip(
                    message: action.label,
                    child: PressSurface(
                      fill: Colors.transparent,
                      shape: AppShape.all(14),
                      onPressed: action.onPressed,
                      child: SizedBox(
                        width: 36,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SizedBox(
                              height: 30,
                              child: Center(
                                child: GlyphIcon(
                                  action.glyph,
                                  size: 19,
                                  color: action.glyph == AppGlyphs.compose
                                      ? colorScheme.primary
                                      : colorScheme.onSurface,
                                ),
                              ),
                            ),
                            SpringReveal(
                              visible: context.isMobileView,
                              alignment: Alignment.center,
                              child: SizedBox(
                                height: 15,
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text(
                                    action.shortLabel,
                                    style: AppTextStyle.caption2
                                        .of(context)
                                        .copyWith(
                                          color:
                                              action.glyph == AppGlyphs.compose
                                              ? colorScheme.primary
                                              : colorScheme.onSurfaceVariant,
                                        ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(height: 4),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Puts the bar above what it is about, or below it where there is no room,
/// and always within the view.
class MarkBarLayout extends SingleChildLayoutDelegate {
  const MarkBarLayout({
    required this.anchor,
    required this.below,
    this.fringe = 0,
  });

  /// The middle of the edge the bar stands off from, in the view.
  final Offset anchor;

  /// 0 above [anchor], 1 below it, anything between on the way over.
  final double below;

  /// How far handles hang down from the lower edge.
  final double fringe;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      constraints.loosen().deflate(const EdgeInsets.all(8));

  @override
  Offset getPositionForChild(Size size, Size childSize) => Offset(
    (anchor.dx - childSize.width / 2).clamp(
      8,
      (size.width - childSize.width - 8).clamp(8, double.infinity),
    ),
    (anchor.dy + lerpDouble(-childSize.height - 10, 10 + fringe, below)!).clamp(
      8,
      (size.height - childSize.height - 8).clamp(8, double.infinity),
    ),
  );

  @override
  bool shouldRelayout(MarkBarLayout oldDelegate) =>
      anchor != oldDelegate.anchor ||
      below != oldDelegate.below ||
      fringe != oldDelegate.fringe;
}
