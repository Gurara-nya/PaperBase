import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../../data/settings.dart';
import '../../ui/ui.dart';
import '../../widgets/plate.dart';
import 'tools_page.dart';

/// Picks what floating surfaces are made of, with a piece of it to try.
List<Widget> glassItems({
  required GlassLook value,
  required ValueChanged<GlassLook> onChanged,
}) => [
  const SectionRow(
    padding: EdgeInsets.fromLTRB(12, 12, 12, 8),
    child: _GlassStage(),
  ),
  for (final look in GlassLook.values)
    Semantics(
      inMutuallyExclusiveGroup: true,
      checked: look == value,
      child: DecorationListItem(
        leading: ExcludeSemantics(child: _GlassThumb(look: look)),
        title: Text(look.label),
        subtitle: Text(look.detail),
        trailing: SpringFade(
          visible: look == value,
          scale: 0.3,
          spring: Springs.lively,
          child: const SelectionCheck(),
        ),
        onPressed: () => onChanged(look),
      ),
    ),
];

/// A shelf of covers with a plate over it that can be dragged about and
/// springs back.
class _GlassStage extends StatefulWidget {
  const _GlassStage();

  @override
  State<_GlassStage> createState() => _GlassStageState();
}

class _GlassStageState extends State<_GlassStage>
    with SingleTickerProviderStateMixin {
  static const _height = 148.0;

  late final Ticker _ticker = createTicker(_tick);
  final _clock = StepClock();
  final _x = SpringScalar();
  final _y = SpringScalar();
  final _plate = GlobalKey();
  var _held = false;

  void _tick(Duration elapsed) {
    final dt = _clock.advance(elapsed);
    final moving = _x.step(dt, Springs.lively) | _y.step(dt, Springs.lively);
    if (!moving) {
      _ticker.stop();
    }
    setState(() {});
  }

  void _grab() {
    _ticker.stop();
    setState(() => _held = true);
  }

  void _drag(Offset delta, double width) {
    final plate = _plate.currentContext?.size ?? Size.zero;
    double pull(double at, double by, double room) {
      final next = at + by;
      // Past the edge it follows ever more reluctantly.
      return next.abs() <= room ? next : at + by * 0.3;
    }

    setState(() {
      _x.x = pull(_x.x, delta.dx, (width - plate.width) / 2);
      _y.x = pull(_y.x, delta.dy, (_height - plate.height) / 2);
    });
  }

  void _drop(Velocity velocity) {
    final speed = velocity.clampMagnitude(0, 2400).pixelsPerSecond;
    _x.v = speed.dx;
    _y.v = speed.dy;
    _clock.reset();
    unawaited(_ticker.start());
    setState(() => _held = false);
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return SizedBox(
      height: _height,
      child: LayoutBuilder(
        builder: (context, constraints) => ClipRSuperellipse(
          borderRadius: BorderRadius.circular(14),
          child: Stack(
            fit: StackFit.expand,
            children: [
              RepaintBoundary(
                child: CustomPaint(painter: _ShelfPainter(colorScheme)),
              ),
              Center(
                child: Transform.translate(
                  offset: Offset(_x.x, _y.x),
                  child: MouseRegion(
                    cursor: _held
                        ? SystemMouseCursors.grabbing
                        : SystemMouseCursors.grab,
                    child: GestureDetector(
                      onPanDown: (_) => _grab(),
                      onPanCancel: () => _drop(Velocity.zero),
                      onPanUpdate: (details) =>
                          _drag(details.delta, constraints.maxWidth),
                      onPanEnd: (details) => _drop(details.velocity),
                      child: Plate(
                        key: _plate,
                        radius: null,
                        isPressed: _held,
                        padding: const EdgeInsets.fromLTRB(14, 11, 20, 11),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          spacing: 9,
                          children: [
                            GlyphIcon(
                              AppGlyphs.liquidGlass,
                              size: 22,
                              color: colorScheme.onSurface,
                            ),
                            Text(
                              '拖一拖这块板子',
                              style: AppTextStyle.subheadline.of(
                                context,
                                emphasized: true,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Covers side by side in the app's colors, each with a few lines on it.
class _ShelfPainter extends CustomPainter {
  const _ShelfPainter(this.colorScheme);

  final ColorScheme colorScheme;

  static const _rises = [0.16, 0.34, 0.08, 0.26, 0.42, 0.12, 0.3, 0.2];

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = SurfaceLevel.inset.colorOf(colorScheme),
    );
    const width = 58.0;
    const gap = 10.0;
    final count = (size.width / (width + gap)).ceil() + 1;
    final left = (size.width - count * (width + gap) + gap) / 2;
    for (var i = 0; i < count; i++) {
      final color = Color(seedColors[i * 3 % seedColors.length]);
      final top = size.height * _rises[i % _rises.length];
      final cover = Rect.fromLTRB(
        left + i * (width + gap),
        top,
        left + i * (width + gap) + width,
        size.height + 12,
      );
      canvas.drawRSuperellipse(
        RSuperellipse.fromRectAndRadius(cover, const Radius.circular(8)),
        Paint()..color = color,
      );
      final line = Paint()..color = const Color(0xE6FFFFFF);
      for (final (index, share) in const [0.72, 0.5, 0.62, 0.34].indexed) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(
              cover.left + 9,
              cover.top +
                  14 +
                  index * (index == 0 ? 0 : 11) +
                  (index > 0 ? 5 : 0),
              (width - 18) * share,
              index == 0 ? 7 : 4,
            ),
            const Radius.circular(4),
          ),
          line,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_ShelfPainter oldDelegate) =>
      oldDelegate.colorScheme != colorScheme;
}

/// A plate over a few colors, small enough to lead a row.
class _GlassThumb extends StatelessWidget implements ListLeadingSpace {
  const _GlassThumb({required this.look});

  static const _size = Size(46, 32);

  final GlassLook look;

  @override
  ListLeadingFit leadingFitIn(BuildContext context) =>
      const ListLeadingFit.ink(0);

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: _size,
    painter: _ThumbPainter(look, context.colorScheme),
  );
}

class _ThumbPainter extends CustomPainter {
  const _ThumbPainter(this.look, this.colorScheme);

  final GlassLook look;
  final ColorScheme colorScheme;

  static const _bars = [
    (0.0, 12.0, 0xFFFF8D28),
    (14.0, 12.0, 0xFF007AFF),
    (28.0, 8.0, 0xFF34C759),
    (38.0, 10.0, 0xFFCB30E0),
  ];

  void _content(Canvas canvas, Size size, {double blur = 0}) {
    for (final (left, width, color) in _bars) {
      canvas.drawRect(
        Rect.fromLTWH(left, 0, width, size.height),
        Paint()
          ..color = Color(color)
          ..maskFilter = blur > 0
              ? MaskFilter.blur(BlurStyle.normal, blur)
              : null,
      );
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    final frame = RSuperellipse.fromRectAndRadius(
      Offset.zero & size,
      const Radius.circular(8),
    );
    final plate = Rect.fromCenter(
      center: size.center(Offset.zero),
      width: size.width - 12,
      height: 15,
    );
    final pill = RRect.fromRectAndRadius(plate, const Radius.circular(8));
    final ground = Paint()..color = SurfaceLevel.inset.colorOf(colorScheme);
    final solid = SurfaceLevel.floatingOf(colorScheme).colorOf(colorScheme);
    canvas
      ..save()
      ..clipRSuperellipse(frame)
      ..drawRect(Offset.zero & size, ground);
    _content(canvas, size);
    canvas
      ..save()
      ..clipRRect(pill);
    switch (look) {
      case GlassLook.opaque:
        canvas.drawRect(plate, Paint()..color = solid);
      case GlassLook.frosted:
        canvas.drawRect(plate, ground);
        _content(canvas, size, blur: 4);
        canvas.drawRect(plate, Paint()..color = solid.withValues(alpha: 0.62));
      case GlassLook.clear:
        // Bent a little, as through the thick of a lens.
        canvas
          ..save()
          ..translate(size.width / 2, 0)
          ..scale(0.8, 1)
          ..translate(-size.width / 2, 0);
        _content(canvas, size);
        canvas
          ..restore()
          ..drawRect(plate, Paint()..color = solid.withValues(alpha: 0.34));
    }
    canvas.restore();
    if (look != GlassLook.opaque) {
      canvas.drawRRect(
        pill.deflate(0.5),
        Paint()
          ..style = PaintingStyle.stroke
          ..shader = LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              Colors.white.withValues(alpha: 0.9),
              Colors.white.withValues(alpha: 0.25),
              Colors.white.withValues(alpha: 0.7),
            ],
          ).createShader(plate),
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_ThumbPainter oldDelegate) =>
      oldDelegate.look != look || oldDelegate.colorScheme != colorScheme;
}
