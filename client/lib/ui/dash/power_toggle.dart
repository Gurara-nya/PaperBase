// Ported from FlClash (https://github.com/chen08209/FlClash), lib/views/dashboard/widgets/current_outbound_toggle.dart
// Copyright (C) chen08209 and contributors. Licensed under GPL-3.0; see /NOTICE.

import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:paper_base/ui/icons/app_glyphs.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:prism_ui/shapes/shapes.dart' hide Cubic;

import 'card.dart';

const powerMorphDuration = Duration(milliseconds: 450);
const _stateDuration = Duration(milliseconds: 150);

final _startMorph = Morph(MaterialShapes.circle, MaterialShapes.cookie9Sided);

Path _morphPath(double progress) => _startMorph.toPath(progress: progress);

double _morphTurn(double progress) => progress * 2 * math.pi / 9;

/// What the start buttons share: the tap, the name they announce, and the M3
/// state layer, which each paints inside its shape: the card's decoration
/// covers the button, so ink on the card would never show.
class _StartPress extends StatefulWidget {
  const _StartPress({
    required this.tooltip,
    required this.onPressed,
    required this.builder,
  });

  final String tooltip;
  final VoidCallback onPressed;
  final Widget Function(double overlay, BorderSide? ring) builder;

  @override
  State<_StartPress> createState() => _StartPressState();
}

class _StartPressState extends State<_StartPress> {
  var _hovered = false;
  var _focused = false;

  double get _overlay => _focused
      ? 0.1
      : _hovered
      ? 0.08
      : 0;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final ring = _focused
        ? focusRingSide(colorScheme, fill: colorScheme.primary, standsOff: true)
        : null;
    return Tooltip(
      message: widget.tooltip,
      child: Semantics(
        button: true,
        enabled: true,
        label: widget.tooltip,
        child: PressRegion(
          onTap: widget.onPressed,
          onHover: (value) => setState(() => _hovered = value),
          onFocusChange: (value) => setState(() => _focused = value),
          child: ElasticPress(
            child: TweenAnimationBuilder<double>(
              tween: Tween(end: _overlay),
              duration: context.motionDuration(_stateDuration),
              builder: (_, overlay, _) => widget.builder(overlay, ring),
            ),
          ),
        ),
      ),
    );
  }
}

/// A circle with a play glyph while stopped that grows the cookie-9 of a
/// running tunnel, the way the M3 Expressive loader morphs between shapes.
class PowerToggle extends StatefulWidget {
  const PowerToggle({
    super.key,
    required this.size,
    required this.running,
    required this.tooltip,
    required this.onPressed,
  });

  final double size;
  final bool running;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  State<PowerToggle> createState() => _PowerToggleState();
}

class _PowerToggleState extends State<PowerToggle>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: powerMorphDuration,
    value: widget.running ? 1 : 0,
  );
  late final CurvedAnimation _progress = CurvedAnimation(
    parent: _controller,
    curve: Curves.easeOutBack,
    reverseCurve: Curves.easeInCubic,
  );

  @override
  void didUpdateWidget(PowerToggle oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.running != widget.running) {
      widget.running ? _controller.forward() : _controller.reverse();
    }
  }

  @override
  void dispose() {
    _progress.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final size = widget.size;
    final fill = colorScheme.primary;
    final ink = colorScheme.onPrimary;
    final glyph = SizedBox.square(
      dimension: size,
      child: Center(
        child: TweenAnimationBuilder<double>(
          tween: Tween(end: widget.running ? 1 : 0),
          duration: powerMorphDuration,
          curve: Curves.easeOutBack,
          builder: (_, progress, _) => GlyphIcon(
            AppGlyphs.playPause(progress),
            size: size * 0.34,
            color: ink,
            fill: 1,
          ),
        ),
      ),
    );
    return _StartPress(
      tooltip: widget.tooltip,
      onPressed: widget.onPressed,
      builder: (overlay, ring) => AnimatedBuilder(
        animation: _progress,
        builder: (_, child) => CustomPaint(
          painter: _MorphPainter(
            progress: _progress.value,
            color: Color.alphaBlend(ink.withValues(alpha: overlay), fill),
            shadow: colorScheme.primary.withValues(alpha: 0.3),
            ring: ring,
          ),
          child: child,
        ),
        child: glyph,
      ),
    );
  }
}

class _MorphPainter extends CustomPainter {
  const _MorphPainter({
    required this.progress,
    required this.color,
    required this.shadow,
    required this.ring,
  });

  static const _shadowOffset = Offset(0, 6);
  static const _shadowBlur = 14.0;

  final double progress;
  final Color color;
  final Color shadow;
  final BorderSide? ring;

  @override
  void paint(Canvas canvas, Size size) {
    final path = _morphPath(progress);
    canvas
      ..save()
      ..translate(size.width / 2, size.height / 2)
      ..rotate(_morphTurn(progress))
      ..scale(size.width, size.height)
      ..translate(-0.5, -0.5);
    if (shadow.a > 0) {
      canvas
        ..save()
        ..translate(
          _shadowOffset.dx / size.width,
          _shadowOffset.dy / size.height,
        )
        ..drawPath(
          path,
          Paint()
            ..color = shadow
            ..maskFilter = MaskFilter.blur(
              BlurStyle.normal,
              _shadowBlur / 2 / size.width,
            ),
        )
        ..restore();
    }
    canvas.drawPath(path, Paint()..color = color);
    if (ring case final ring?) {
      strokeUnitShape(canvas, path, size.width, ring);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_MorphPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.color != color ||
      oldDelegate.shadow != shadow ||
      oldDelegate.ring != ring;
}
