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
    return SafeArea(
      right: false,
      child: SpringBuilder(
        value: expanded ? 1 : 0,
        spring: Springs.size,
        builder: (context, value, _) {
          final t = value.clamp(0.0, 1.0);
          final width = lerpDouble(84, 180, t)!;
          final compact = 66 + 16 * (scale - 1).clamp(0, 0.4);
          final pitch = lerpDouble(compact, ReadingLayout.stripHeight, t)!;
          final height = pitch * AppTab.primary.length;
          return SizedBox(
            width: width,
            child: Padding(
              padding: EdgeInsetsDirectional.only(
                start: context.listInsets.margin,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    height: pageToolbarHeight,
                    child: _Header(progress: t, onToggle: onToggle),
                  ),
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, box) {
                        // When the keyboard or split screen shortens the rail,
                        // a vertical swipe reveals tabs instead of changing one.
                        const padding = EdgeInsets.symmetric(
                          vertical: ReadingLayout.gap,
                        );
                        final fits = box.maxHeight >= height + padding.vertical;
                        return SingleChildScrollView(
                          primary: false,
                          clipBehavior: fits ? Clip.none : Clip.hardEdge,
                          physics: fits
                              ? const NeverScrollableScrollPhysics()
                              : const ClampingScrollPhysics(),
                          padding: padding,
                          child: SizedBox(
                            height: height,
                            child: FloatingNavigationBar.vertical(
                              panelRadius: ReadingLayout.cardRadius,
                              selectionInset: ReadingLayout.controlInset,
                              destinations: [
                                for (final tab in AppTab.primary)
                                  NavigationDockDestination(
                                    glyph: tab.glyph,
                                    label: tab.label,
                                  ),
                              ],
                              selectedIndex: selected,
                              onSelected: onSelected,
                              allowSlide: fits,
                              itemBuilder: (context, index, color) =>
                                  _TabletItem(
                                    tab: AppTab.primary[index],
                                    progress: t,
                                    color: color,
                                  ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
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
        final size = lerpDouble(35, 28, t)!;
        return Stack(
          clipBehavior: Clip.hardEdge,
          children: [
            Positioned(
              left: lerpDouble((width - size) / 2, 0, t),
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
              left: 34,
              top: 0,
              bottom: 0,
              width: 77,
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
              right: lerpDouble((width - 48) / 2, 0, t),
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

/// A single icon/label layout interpolates between the two rail widths. The
/// same positions are used for normal and refracted content.
class _TabletItem extends StatelessWidget {
  const _TabletItem({
    required this.tab,
    required this.progress,
    required this.color,
  });

  final AppTab tab;
  final double progress;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final t = progress;
    final icon = lerpDouble(27, 24, t)!;
    final label = lerpDouble(13, 16, t)!;
    final style = AppTextStyle.custom(
      context,
      size: label,
      leading: label + 4,
      weight: FontWeight.w600,
    ).copyWith(color: color);
    return CustomMultiChildLayout(
      delegate: _ItemLayout(t, Directionality.of(context)),
      children: [
        LayoutId(
          id: _Piece.icon,
          child: GlyphIcon(tab.glyph, size: icon, color: color, fill: 1),
        ),
        LayoutId(
          id: _Piece.label,
          child: Text(tab.label, maxLines: 1, softWrap: false, style: style),
        ),
      ],
    );
  }
}

enum _Piece { icon, label }

/// Center the measured pair as a unit. Spread horizontally before closing
/// the vertical gap, so the two boxes never cross even when reversed.
class _ItemLayout extends MultiChildLayoutDelegate {
  _ItemLayout(this.progress, this.direction);

  final double progress;
  final TextDirection direction;

  @override
  void performLayout(Size size) {
    final loose = BoxConstraints.loose(size);
    final icon = layoutChild(_Piece.icon, loose);
    final label = layoutChild(_Piece.label, loose);
    final x =
        Curves.easeOutQuart.transform(progress) *
        (direction == TextDirection.ltr ? 1 : -1);
    final y = 1 - Curves.easeInQuart.transform(progress);
    positionChild(
      _Piece.icon,
      Offset(
        (size.width - icon.width - (label.width + 10) * x) / 2,
        (size.height - icon.height - (label.height + 3) * y) / 2,
      ),
    );
    positionChild(
      _Piece.label,
      Offset(
        (size.width - label.width + (icon.width + 10) * x) / 2,
        (size.height - label.height + (icon.height + 3) * y) / 2,
      ),
    );
  }

  @override
  bool shouldRelayout(_ItemLayout oldDelegate) =>
      oldDelegate.progress != progress || oldDelegate.direction != direction;
}
