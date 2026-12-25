// Ported from FlClash (https://github.com/chen08209/FlClash), lib/views/dashboard/widgets/card.dart
// Copyright (C) chen08209 and contributors. Licensed under GPL-3.0; see /NOTICE.

import 'dart:math' as math;
import 'dart:ui' show ClipOp;

import 'package:paper_base/ui/icons/icons.dart';

import '../motion/motion.dart';
import 'layout.dart';
import 'style.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/shapes/shapes.dart';
import 'package:prism_ui/prism_ui.dart';

class DashboardCard extends StatefulWidget {
  const DashboardCard({
    super.key,
    this.padding,
    this.onTap,
    this.semanticLabel,
    this.clipBehavior = Clip.none,
    this.side = BorderSide.none,
    required this.child,
  });

  final EdgeInsetsGeometry? padding;
  final VoidCallback? onTap;
  final String? semanticLabel;

  /// Drawn over the content, which may bleed to the card's edge.
  final BorderSide side;

  /// Off by default so a control swelling under an [ElasticPress] can paint
  /// past the card's edge; only a card whose own content bleeds clips.
  final Clip clipBehavior;
  final Widget child;

  @override
  State<DashboardCard> createState() => _DashboardCardState();
}

class _DashboardCardState extends State<DashboardCard> {
  /// Keeps what is moving in the card going as the card becomes, or stops
  /// being, one to press.
  final _content = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final DashboardCard(:semanticLabel, :clipBehavior, :side, :onTap) = widget;
    final metrics = DashMetrics.of(context);
    final shape = AppShape.all(metrics.cardRadius);
    final content = RepaintBoundary(
      key: _content,
      child: Padding(
        padding: widget.padding ?? metrics.cardPadding,
        child: widget.child,
      ),
    );
    final color = DashboardColors.of(context).card;
    final card = Container(
      clipBehavior: clipBehavior,
      decoration: ShapeDecoration(color: color, shape: shape),
      foregroundDecoration: side == BorderSide.none
          ? null
          : ShapeDecoration(shape: shape.copyWith(side: side)),
      child: onTap == null
          ? content
          : PressSurface(
              fill: Colors.transparent,
              shape: shape,
              onPressed: onTap,
              childFills: true,
              child: Semantics(label: semanticLabel, child: content),
            ),
    );
    final shadowed = CustomPaint(
      painter: _CardShadowPainter(
        shape: shape,
        shadows: DashboardShadows.e1(context),
        opaque: color.a == 1,
        textDirection: Directionality.of(context),
      ),
      child: card,
    );
    if (onTap != null) {
      return shadowed;
    }
    return Semantics(container: true, label: semanticLabel, child: shadowed);
  }
}

/// Casts [shadows] as [ShapeDecoration] does but skips what an [opaque] card
/// hides: Impeller shades all of a blurred superellipse's bounds.
class _CardShadowPainter extends CustomPainter {
  const _CardShadowPainter({
    required this.shape,
    required this.shadows,
    required this.opaque,
    required this.textDirection,
  });

  static const _fillRim = 1.0;

  final RoundedSuperellipseBorder shape;
  final List<BoxShadow> shadows;
  final bool opaque;
  final TextDirection textDirection;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.save();
    if (opaque) {
      final inset = _straightFrom(rect);
      if (inset != null) {
        canvas
          ..clipRect(
            Rect.fromLTRB(
              inset,
              _fillRim,
              size.width - inset,
              size.height - _fillRim,
            ),
            clipOp: ClipOp.difference,
          )
          ..clipRect(
            Rect.fromLTRB(
              _fillRim,
              inset,
              size.width - _fillRim,
              size.height - inset,
            ),
            clipOp: ClipOp.difference,
          );
      }
    }
    for (final shadow in shadows) {
      shape.paintInterior(
        canvas,
        rect.shift(shadow.offset).inflate(shadow.spreadRadius),
        shadow.toPaint(),
        textDirection: textDirection,
      );
    }
    canvas.restore();
  }

  /// Where the clip may start from a corner, clear of the fill's rim; null
  /// when the card is too small to hide any shadow.
  double? _straightFrom(Rect rect) {
    final outline = shape.borderRadius
        .resolve(textDirection)
        .toRSuperellipse(rect);
    final half = rect.shortestSide / 2;
    var outside = 0.0;
    var inside = half;
    if (!outline.contains(Offset(inside, _fillRim))) {
      return null;
    }
    while (inside - outside > 0.25) {
      final middle = (outside + inside) / 2;
      if (outline.contains(Offset(middle, _fillRim))) {
        inside = middle;
      } else {
        outside = middle;
      }
    }
    final from = inside + _fillRim;
    return from < half ? from : null;
  }

  @override
  bool shouldRepaint(_CardShadowPainter oldDelegate) =>
      oldDelegate.shape != shape ||
      !listEquals(oldDelegate.shadows, shadows) ||
      oldDelegate.opaque != opaque ||
      oldDelegate.textDirection != textDirection;
}

class DashboardCardHeader extends StatelessWidget {
  const DashboardCardHeader({
    super.key,
    this.glyph,
    required this.title,
    this.leading = const [],
    this.trailing = const [],
    this.chevron = false,
    this.scalesDown = false,
  });

  static const height = 24.0;
  static const glyphSize = 18.0;

  final Glyph? glyph;
  final String title;

  /// Sits right after the title, before the space that pushes [trailing] out.
  final List<Widget> leading;
  final List<Widget> trailing;
  final bool chevron;

  /// A title and [leading] too wide for the row shrink together, where
  /// otherwise the title alone is cut short.
  final bool scalesDown;

  @override
  Widget build(BuildContext context) {
    final metrics = DashMetrics.of(context);
    final colorScheme = context.colorScheme;
    final iconColor = colorScheme.onSurfaceVariant;
    final style = TextStyle.lerp(
      DashboardText.cardTitle(context),
      DashboardText.mobileCardTitle(context),
      metrics.phone,
    )!;
    final end = [
      ...trailing,
      if (chevron)
        GlyphIcon(
          AppGlyphs.chevronForward,
          size: 18,
          color: colorScheme.onSurfaceVariant,
        ),
    ];
    Widget start = Row(
      mainAxisSize: scalesDown ? MainAxisSize.min : MainAxisSize.max,
      spacing: 8,
      children: [
        Flexible(
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: style,
          ),
        ),
        ...leading,
      ],
    );
    if (scalesDown) {
      start = FittedBox(
        fit: BoxFit.scaleDown,
        alignment: AlignmentDirectional.centerStart,
        child: start,
      );
    }
    return SizedBox(
      height: metrics.pick(height, height, 26) * metrics.scale,
      child: Row(
        spacing: 8,
        children: [
          if (glyph case final glyph?)
            GlyphIcon(glyph, size: glyphSize, color: iconColor),
          Expanded(
            child: end.isEmpty
                ? start
                : DashboardCappedRow(
                    start: start,
                    end: Row(
                      mainAxisSize: MainAxisSize.min,
                      spacing: 8,
                      children: end,
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

/// Lays [end] out first at its own width, up to [share] of the row and scaled
/// down past that, so long translations or large text never overflow; [start]
/// takes what is left.
class DashboardCappedRow extends StatelessWidget {
  const DashboardCappedRow({
    super.key,
    required this.start,
    required this.end,
    this.share = 0.5,
    this.spacing = 8,
  });

  final Widget start;
  final Widget end;
  final double share;
  final double spacing;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) => Row(
        spacing: spacing,
        children: [
          Expanded(child: start),
          ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: math.max(0, constraints.maxWidth - spacing) * share,
            ),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: AlignmentDirectional.centerEnd,
              child: SizedBox(
                height: constraints.hasBoundedHeight
                    ? constraints.maxHeight
                    : null,
                child: end,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

enum DashboardChipTone { idle, ok, warn, error }

class DashboardChip extends StatelessWidget {
  const DashboardChip({
    super.key,
    required this.label,
    this.tone = DashboardChipTone.idle,
    this.dot = false,
    this.large = false,
  });

  final String label;
  final DashboardChipTone tone;
  final bool dot;
  final bool large;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final colors = DashboardColors.of(context);
    final (background, foreground) = switch (tone) {
      DashboardChipTone.idle => (colors.tone, colorScheme.onSurfaceVariant),
      DashboardChipTone.ok => (colors.okFill, colors.onOkFill),
      DashboardChipTone.warn => (colors.warnFill, colors.onWarnFill),
      DashboardChipTone.error => (
        colorScheme.errorFill,
        colorScheme.onErrorFill,
      ),
    };
    return Container(
      height: large ? 28 : 24,
      padding: EdgeInsets.symmetric(horizontal: large ? 12 : 10),
      decoration: ShapeDecoration(color: background, shape: AppShape.full),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 6,
        children: [
          if (dot)
            DecoratedBox(
              decoration: ShapeDecoration(
                color: foreground,
                shape: AppShape.circle,
              ),
              child: const SizedBox.square(dimension: 6),
            ),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyle.caption1
                  .of(context, emphasized: true)
                  .toTabular
                  .copyWith(color: foreground),
            ),
          ),
        ],
      ),
    );
  }
}

/// A block inside a card, one tone off the card itself.
class DashboardBlock extends StatelessWidget {
  const DashboardBlock({
    super.key,
    required this.radius,
    this.color,
    this.padding = EdgeInsets.zero,
    this.onTap,
    this.semanticLabel,
    required this.child,
  });

  final double radius;
  final Color? color;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;
  final String? semanticLabel;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final shape = AppShape.all(radius);
    final content = Padding(padding: padding, child: child);
    final fill = color ?? DashboardColors.of(context).tone;
    final onTap = this.onTap;
    if (onTap == null) {
      return DecoratedBox(
        decoration: ShapeDecoration(color: fill, shape: shape),
        child: content,
      );
    }
    return PressSurface(
      fill: fill,
      shape: shape,
      onPressed: onTap,
      childFills: true,
      child: Semantics(label: semanticLabel, child: content),
    );
  }
}

/// An M3 Expressive shape, filled, with [child] centered on it.
class ShapeBadge extends StatelessWidget {
  const ShapeBadge({
    super.key,
    required this.shape,
    required this.color,
    required this.size,
    this.child,
  });

  final RoundedPolygon shape;
  final Color color;
  final double size;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      painter: ShapePainter(path: shapePathOf(shape), color: color),
      child: SizedBox.square(
        dimension: size,
        child: child == null ? null : Center(child: child),
      ),
    );
  }
}

final _shapePaths = Expando<Path>();

Path shapePathOf(RoundedPolygon shape) => _shapePaths[shape] ??= shape.toPath();

/// Paints a path laid out in the unit square, the space [MaterialShapes]
/// are normalized to.
class ShapePainter extends CustomPainter {
  const ShapePainter({required this.path, required this.color});

  final Path path;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas
      ..save()
      ..scale(size.width, size.height)
      ..drawPath(path, Paint()..color = color)
      ..restore();
  }

  @override
  bool shouldRepaint(ShapePainter oldDelegate) =>
      oldDelegate.path != path || oldDelegate.color != color;
}

/// Strokes [side] along a unit-square [path] drawn at [extent], placing it by
/// [BorderSide.strokeAlign] with a scale about the center rather than an offset.
void strokeUnitShape(Canvas canvas, Path path, double extent, BorderSide side) {
  final scale = 1 + side.width * side.strokeAlign / extent;
  canvas
    ..save()
    ..translate(0.5, 0.5)
    ..scale(scale)
    ..translate(-0.5, -0.5)
    ..drawPath(path, side.toPaint()..strokeWidth = side.width / extent / scale)
    ..restore();
}

class DashboardSwitch extends StatelessWidget {
  const DashboardSwitch({
    super.key,
    required this.value,
    required this.onChanged,
    this.semanticLabel,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final String? semanticLabel;

  /// A switch lays out past its track, which would set every row's height.
  static const trackWidth = Switch.trackWidth;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: trackWidth,
      height: Switch.trackHeight,
      child: OverflowBox(
        maxWidth: double.infinity,
        maxHeight: double.infinity,
        child: Switch(
          value: value,
          onChanged: onChanged,
          semanticLabel: semanticLabel,
        ),
      ),
    );
  }
}

/// A row holding one setting behind a switch: a cookie-6 icon container while
/// it is on, a plain circle while it is off.
class DashboardSwitchRow extends StatelessWidget {
  const DashboardSwitchRow({
    super.key,
    required this.glyph,
    required this.title,
    this.subtitle,
    required this.value,
    required this.onChanged,
    required this.iconSize,
    required this.padding,
    required this.radius,
    this.color,
    this.onTap,
    this.showIcon = true,
  });

  final Glyph glyph;
  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final double iconSize;
  final EdgeInsetsGeometry padding;
  final double radius;
  final Color? color;
  final VoidCallback? onTap;
  final bool showIcon;

  static const _gap = 12.0;

  /// Whether each of [titles] fits beside the icon in rows [width] wide, so
  /// sibling rows can drop their icons together before a title is cut short.
  static bool iconFits(
    BuildContext context, {
    required double width,
    required double iconSize,
    required EdgeInsetsGeometry padding,
    required Iterable<String> titles,
  }) {
    final style = DashboardText.rowTitle(context);
    final room =
        width -
        padding.horizontal -
        iconSize -
        _gap * 2 -
        DashboardSwitch.trackWidth;
    return titles.every(
      (title) =>
          MeasureScope.of(context)
              .computeTextSize(Text(title, style: style))
              .width <=
          room,
    );
  }

  @override
  Widget build(BuildContext context) {
    return DashboardBlock(
      radius: radius,
      color: color,
      padding: padding,
      onTap: onTap,
      semanticLabel: title,
      child: Row(
        spacing: _gap,
        children: [
          if (showIcon) MorphBadge(on: value, glyph: glyph, size: iconSize),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: DashboardText.rowTitle(context),
                ),
                if (subtitle case final subtitle?)
                  SpringSwap(
                    alignment: AlignmentDirectional.centerStart,
                    resizes: false,
                    child: Text(
                      subtitle,
                      key: ValueKey(subtitle),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: DashboardText.label(context),
                    ),
                  ),
              ],
            ),
          ),
          DashboardSwitch(
            value: value,
            onChanged: onChanged,
            semanticLabel: title,
          ),
        ],
      ),
    );
  }
}

final _badgeMorph = Morph(MaterialShapes.circle, MaterialShapes.cookie6Sided);

/// A plain circle while off that grows into the primary cookie-6 while on.
class MorphBadge extends StatelessWidget {
  const MorphBadge({
    super.key,
    required this.on,
    required this.glyph,
    required this.size,
  });

  final bool on;
  final Glyph glyph;
  final double size;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final card = DashboardColors.of(context).card;
    return SpringBuilder(
      value: on ? 1 : 0,
      spring: Springs.lively,
      builder: (context, value, _) {
        final tint = value.clamp(0.0, 1.0);
        return Transform.rotate(
          angle: value * math.pi / 3,
          child: ShapeBadgePath(
            path: _badgeMorph.toPath(progress: tint),
            color: Color.lerp(card, colorScheme.primary, tint)!,
            size: size,
            child: Transform.rotate(
              angle: -value * math.pi / 3,
              child: GlyphIcon(
                glyph,
                size: size * 0.5,
                color: Color.lerp(
                  colorScheme.onSurfaceVariant,
                  colorScheme.onPrimary,
                  tint,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class ShapeBadgePath extends StatelessWidget {
  const ShapeBadgePath({
    super.key,
    required this.path,
    required this.color,
    required this.size,
    this.child,
  });

  final Path path;
  final Color color;
  final double size;
  final Widget? child;

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: ShapePainter(path: path, color: color),
    child: SizedBox.square(
      dimension: size,
      child: child == null ? null : Center(child: child),
    ),
  );
}

/// The last [height] dp of a list that runs past its card fade out instead of
/// showing a scroll bar.
class DashboardFadeOut extends StatelessWidget {
  const DashboardFadeOut({super.key, required this.child});

  static const height = 44.0;

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ShaderMask(
      blendMode: BlendMode.dstIn,
      shaderCallback: (bounds) {
        final stop = bounds.height <= 0
            ? 1.0
            : ((bounds.height - height) / bounds.height).clamp(0.0, 1.0);
        return LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: const [Colors.black, Colors.black, Colors.transparent],
          stops: [0, stop, 1],
        ).createShader(bounds);
      },
      child: ScrollConfiguration(
        behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
        child: child,
      ),
    );
  }
}
