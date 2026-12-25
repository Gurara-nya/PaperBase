import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../model/model.dart';
import '../state/state.dart';
import '../ui/ui.dart';
import 'thumbs.dart';

final thumbCacheProvider = Provider<ThumbCache>(
  (ref) => ThumbCache(ref.watch(storeProvider)),
);

/// The first page of a paper, or a sketch of one while there is none. Fills
/// the box it is given at any size, so it can travel between a grid and a row.
class PaperCover extends ConsumerStatefulWidget {
  const PaperCover({super.key, required this.paper, this.radius = 12});

  final Paper paper;
  final double radius;

  @override
  ConsumerState<PaperCover> createState() => _PaperCoverState();
}

class _PaperCoverState extends ConsumerState<PaperCover> {
  ui.Image? _image;
  bool _instant = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(PaperCover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.paper.id != widget.paper.id ||
        oldWidget.paper.file != widget.paper.file) {
      _image = null;
      _load();
    }
  }

  void _load() {
    final paper = widget.paper;
    if (!paper.hasFile) {
      return;
    }
    final cache = ref.read(thumbCacheProvider);
    final ready = cache.peek(paper);
    if (ready != null) {
      _image = ready;
      _instant = true;
      return;
    }
    _instant = false;
    unawaited(
      cache.of(paper).then((image) {
        if (mounted && image != null && widget.paper.id == paper.id) {
          setState(() => _image = image);
        }
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final light = colorScheme.brightness == Brightness.dark ? 0.8 : 1.0;
    final image = _image;
    final shape = AppShape.all(widget.radius);
    return RepaintBoundary(
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: SurfaceLevel.inset.colorOf(colorScheme),
          shape: shape,
        ),
        child: ClipRSuperellipse(
          borderRadius: BorderRadius.circular(widget.radius),
          child: Stack(
            fit: StackFit.expand,
            children: [
              CustomPaint(
                painter: _SketchPainter(
                  seed: widget.paper.id.hashCode,
                  ink: colorScheme.onSurfaceVariant.withValues(alpha: 0.2),
                ),
              ),
              if (image != null)
                SpringBuilder(
                  from: _instant ? null : 0,
                  value: 1,
                  spring: Springs.fade,
                  builder: (context, value, _) => RawImage(
                    image: image,
                    fit: BoxFit.cover,
                    alignment: Alignment.topCenter,
                    filterQuality: FilterQuality.medium,
                    // Its opacity would not have it painted anew. White pages
                    // would glare out of a dark window.
                    color: Color.from(
                      alpha: value.clamp(0, 1),
                      red: light,
                      green: light,
                      blue: light,
                    ),
                    colorBlendMode: BlendMode.modulate,
                  ),
                ),
              // On a light card a white page would lose its edge.
              DecoratedBox(
                decoration: ShapeDecoration(
                  shape: shape.copyWith(
                    side: BorderSide(
                      color: colorScheme.outlineVariant.withValues(alpha: 0.7),
                      width: 0.8,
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

/// Lines where a title and its text would be.
class _SketchPainter extends CustomPainter {
  const _SketchPainter({required this.seed, required this.ink});

  final int seed;
  final Color ink;

  @override
  void paint(Canvas canvas, Size size) {
    final random = math.Random(seed);
    final paint = Paint()..color = ink;
    final strong = Paint()..color = ink.withValues(alpha: ink.a * 1.6);
    final unit = size.width / 24;
    void line(double top, double left, double width, double height, Paint ink) {
      if (top + height > size.height - unit) {
        return;
      }
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(left, top, width, height),
          Radius.circular(height / 2),
        ),
        ink,
      );
    }

    var top = unit * 3;
    line(top, unit * 3, unit * (14 + random.nextInt(4)), unit * 1.2, strong);
    top += unit * 2.2;
    line(top, unit * 3, unit * (7 + random.nextInt(6)), unit * 1.2, strong);
    top += unit * 3;
    line(top, unit * 3, unit * 8, unit * 0.7, paint);
    top += unit * 2.4;
    while (top < size.height) {
      for (var i = 0; i < 5; i++) {
        line(
          top,
          unit * 3,
          unit * (i == 4 ? 8 + random.nextInt(8) : 17.4 + random.nextDouble()),
          unit * 0.7,
          paint,
        );
        top += unit * 1.5;
      }
      top += unit;
    }
  }

  @override
  bool shouldRepaint(_SketchPainter oldDelegate) =>
      oldDelegate.seed != seed || oldDelegate.ink != ink;
}
