import 'package:flutter/widgets.dart';

import '../ui/ui.dart';

/// Comes up from the foot of a page and goes back down there.
class Rise extends StatelessWidget {
  const Rise({super.key, required this.visible, required this.child});

  final bool visible;

  /// Null leaves the last one while it goes.
  final Widget? child;

  @override
  Widget build(BuildContext context) => SpringBuilder(
    value: visible ? 1 : 0,
    spring: Springs.lively,
    builder: (context, value, child) =>
        Transform.translate(offset: Offset(0, 36 * (1 - value)), child: child),
    child: SpringFade(visible: visible, child: child),
  );
}

/// One of several that stand on top of each other at the foot of a page. It
/// takes its room, and gives it back, softly for the sake of those above it.
class StackedRise extends StatelessWidget {
  const StackedRise({super.key, required this.visible, required this.child});

  final bool visible;

  /// Null leaves the last one while it goes.
  final Widget? child;

  @override
  Widget build(BuildContext context) => SpringSize(
    clips: false,
    alignment: Alignment.bottomCenter,
    child: Rise(
      visible: visible,
      child: child == null
          ? null
          : Padding(padding: const EdgeInsets.only(bottom: 10), child: child),
    ),
  );
}

/// A floating surface for a few controls: a pane of glass, or a solid one
/// where the glass is off.
class Plate extends StatelessWidget {
  const Plate({
    super.key,
    this.padding = const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
    this.radius = 24,
    this.isPressed = false,
    required this.child,
  });

  final EdgeInsetsGeometry padding;

  /// Null rounds the ends off whole.
  final double? radius;

  /// Lights the glass up from within.
  final bool isPressed;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final level = SurfaceLevel.floatingOf(colorScheme);
    final radius = this.radius;
    final content = SurfaceScope(
      level: level,
      child: Padding(padding: padding, child: child),
    );
    if (LiquidGlassScope.of(context)) {
      return LiquidGlass(
        // Words may pass close behind the words on it, so none stays sharp.
        style: LiquidGlassStyle.pill(colorScheme).copyWith(blur: 4),
        pressed: isPressed,
        borderRadius: radius == null ? null : BorderRadius.circular(radius),
        shadows: _glassShadows,
        child: content,
      );
    }
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: level.colorOf(colorScheme),
        shape: radius == null ? const StadiumBorder() : AppShape.all(radius),
        shadows: _shadows,
      ),
      child: content,
    );
  }

  static const _shadows = [
    BoxShadow(color: Color(0x33000000), blurRadius: 28, offset: Offset(0, 10)),
  ];

  // Glass lets light through, so it throws hardly any.
  static const _glassShadows = [
    BoxShadow(color: Color(0x14000000), blurRadius: 18, offset: Offset(0, 6)),
  ];
}
