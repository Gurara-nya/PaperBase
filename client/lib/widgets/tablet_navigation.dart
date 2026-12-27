import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/widgets.dart';

import '../state/nav.dart';
import '../ui/ui.dart';

/// Touch navigation for the tablet layout. Keep the tab's label visible in
/// both arrangements and animate the same icon, label and selected surface.
class TabletNavigation extends StatelessWidget {
  const TabletNavigation({
    super.key,
    required this.selected,
    required this.expanded,
    required this.onSelected,
    required this.onToggle,
  });

  final int selected;
  final bool expanded;
  final ValueChanged<int> onSelected;
  final VoidCallback? onToggle;

  @override
  Widget build(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context).scale(1);
    final scheme = context.colorScheme;
    return SafeArea(
      right: false,
      child: SpringBuilder(
        value: expanded ? 1 : 0,
        spring: Springs.size,
        builder: (context, value, _) {
          final t = value.clamp(0.0, 1.0);
          final width = lerpDouble(96, 208, t)!;
          final inset = lerpDouble(10, 14, t)!;
          final height =
              lerpDouble(76, 60, t)! + 18 * (scale - 1).clamp(0, 0.4);
          final stride = height + 8;
          return SizedBox(
            width: width,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  height: 82,
                  child: _Header(progress: t, onToggle: onToggle),
                ),
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: inset + 6),
                  child: Container(
                    height: 1,
                    color: scheme.outlineVariant.withValues(alpha: 0.62),
                  ),
                ),
                Expanded(
                  child: SingleChildScrollView(
                    primary: false,
                    padding: EdgeInsets.fromLTRB(inset, 18, inset, 16),
                    child: Stack(
                      children: [
                        Positioned.fill(
                          child: IgnorePointer(
                            child: SpringBuilder(
                              value: selected.toDouble(),
                              spring: Springs.page,
                              builder: (context, index, _) => Stack(
                                clipBehavior: Clip.none,
                                children: [
                                  Positioned(
                                    top: stride * index,
                                    left: 0,
                                    right: 0,
                                    height: height,
                                    child: DecoratedBox(
                                      decoration: ShapeDecoration(
                                        shape: AppShape.all(
                                          lerpDouble(23, 18, t)!,
                                        ),
                                        color: Color.alphaBlend(
                                          scheme.primary.withValues(
                                            alpha:
                                                scheme.brightness ==
                                                    Brightness.dark
                                                ? 0.21
                                                : 0.115,
                                          ),
                                          scheme.chromeSurface,
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        Column(
                          spacing: 8,
                          children: [
                            for (final (index, tab) in AppTab.primary.indexed)
                              _TabletItem(
                                tab: tab,
                                selected: index == selected,
                                progress: t,
                                height: height,
                                onPressed: () => onSelected(index),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.progress, required this.onToggle});
  final double progress;
  final VoidCallback? onToggle;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final t = progress;
    final canToggle = onToggle != null;
    return LayoutBuilder(
      builder: (context, box) {
        final width = box.maxWidth;
        final labelOpacity = ((t - 0.6) / 0.4).clamp(0.0, 1.0);
        final size = lerpDouble(40, 32, t)!;
        return Stack(
          clipBehavior: Clip.hardEdge,
          children: [
            Positioned(
              left: lerpDouble((width - size) / 2, 19, t),
              top: (box.maxHeight - size) / 2,
              width: size,
              height: size,
              child: IgnorePointer(
                child: SpringBuilder(
                  value: canToggle ? 1 : 0,
                  spring: Springs.fade,
                  builder: (_, v, child) => Opacity(
                    opacity: (1 - v * (1 - t)).clamp(0, 1),
                    child: child,
                  ),
                  child: Image.asset(
                    'assets/app_icon.png',
                    excludeFromSemantics: true,
                    gaplessPlayback: true,
                  ),
                ),
              ),
            ),
            Positioned(
              left: 59,
              top: 0,
              bottom: 0,
              width: 90,
              child: Opacity(
                opacity: labelOpacity,
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      'PaperBase',
                      maxLines: 1,
                      style: AppTextStyle.headline
                          .of(context, emphasized: true)
                          .copyWith(letterSpacing: -0.35),
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              right: lerpDouble((width - 48) / 2, 9, t),
              top: (box.maxHeight - 48) / 2,
              width: 48,
              height: 48,
              child: SpringFade(
                visible: canToggle,
                child: IconButton(
                  tooltip: t > 0.5 ? '收起导航栏' : '展开导航栏',
                  onPressed: onToggle,
                  icon: GlyphIcon(
                    Glyphs.sidebar(t),
                    size: lerpDouble(26, 22, t),
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _TabletItem extends StatelessWidget {
  const _TabletItem({
    required this.tab,
    required this.progress,
    required this.height,
    required this.selected,
    required this.onPressed,
  });
  final AppTab tab;
  final double progress;
  final double height;
  final bool selected;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final t = progress;
    return Semantics(
      button: true,
      selected: selected,
      container: true,
      child: PressSurface(
        fill: Colors.transparent,
        shape: AppShape.all(lerpDouble(23, 18, t)!),
        onPressed: onPressed,
        childFills: true,
        child: SizedBox(
          height: height,
          child: SpringBuilder(
            value: selected ? 1 : 0,
            spring: Springs.fade,
            builder: (context, activity, _) {
              final a = activity.clamp(0.0, 1.0);
              final ink = Color.lerp(
                scheme.onSurfaceVariant,
                scheme.primary,
                a,
              )!;
              final size = lerpDouble(29, 26, t)!;
              final labelSize = lerpDouble(14, 17, t)!;
              final textStyle = AppTextStyle.custom(
                context,
                size: labelSize,
                leading: labelSize + 5,
                weight: FontWeight.lerp(FontWeight.w500, FontWeight.w700, a)!,
              ).copyWith(color: ink);
              return LayoutBuilder(
                builder: (context, box) {
                  final mid = box.maxWidth / 2;
                  final labelWidth = math.min(82.0, box.maxWidth);
                  final spacing = MediaQuery.textScalerOf(context)
                      .scale(18)
                      .clamp(16.0, 26.0);
                  return Stack(
                    children: [
                      Positioned(
                        left: lerpDouble(mid - size / 2, 17, t),
                        top: lerpDouble(
                          (height - size - spacing - 6) / 2,
                          (height - size) / 2,
                          t,
                        ),
                        width: size,
                        height: size,
                        child: GlyphIcon(
                          tab.glyph,
                          size: size,
                          color: ink,
                          fill: a,
                        ),
                      ),
                      Positioned(
                        left: lerpDouble(mid - labelWidth / 2, 56, t),
                        top: lerpDouble(
                          (height + size + 6 - spacing) / 2,
                          0,
                          t,
                        ),
                        height: lerpDouble(spacing, height, t),
                        width: labelWidth,
                        child: Align(
                          alignment: Alignment(-t, 0),
                          child: Text(
                            tab.label,
                            maxLines: 1,
                            softWrap: false,
                            style: textStyle,
                          ),
                        ),
                      ),
                    ],
                  );
                },
              );
            },
          ),
        ),
      ),
    );
  }
}
