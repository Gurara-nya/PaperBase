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
  Paper? _inFlightPaper;
  ThumbCache? _inFlightCache;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(PaperCover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.paper.id != widget.paper.id ||
        oldWidget.paper.file != widget.paper.file ||
        oldWidget.paper.digest != widget.paper.digest) {
      _releasePending();
      _image = null;
      _load();
    }
  }

  @override
  void dispose() {
    _releasePending();
    super.dispose();
  }

  void _releasePending() {
    final pending = _inFlightPaper;
    final cache = _inFlightCache;
    _inFlightPaper = null;
    _inFlightCache = null;
    if (pending != null && cache != null) {
      cache.release(pending);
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
    _inFlightPaper = paper;
    _inFlightCache = cache;
    unawaited(
      cache.of(paper).then((image) {
        if (identical(_inFlightPaper, paper)) {
          _inFlightPaper = null;
          _inFlightCache = null;
        }
        if (mounted &&
            image != null &&
            widget.paper.id == paper.id &&
            widget.paper.digest == paper.digest) {
          setState(() => _image = image);
        }
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_image == null && widget.paper.hasFile && _inFlightPaper == null) {
      ref.listen<int>(pdfCacheRevisionProvider, (_, _) {
        if (mounted && _image == null && _inFlightPaper == null) {
          _load();
        }
      });
    }
    final colorScheme = context.colorScheme;
    final light = colorScheme.brightness == Brightness.dark ? 0.8 : 1.0;
    final image = _image;
    final shape = AppShape.all(widget.radius);
    final borderOverlay = DecoratedBox(
      decoration: ShapeDecoration(
        shape: shape.copyWith(
          side: BorderSide(
            color: colorScheme.outlineVariant.withValues(alpha: 0.7),
            width: 0.8,
          ),
        ),
      ),
    );
    Widget sketch() => CustomPaint(
      painter: _SketchPainter(
        seed: widget.paper.id.hashCode,
        ink: colorScheme.onSurfaceVariant.withValues(alpha: 0.2),
      ),
    );

    return RepaintBoundary(
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: SurfaceLevel.inset.colorOf(colorScheme),
          shape: shape,
        ),
        child: ClipRSuperellipse(
          borderRadius: BorderRadius.circular(widget.radius),
          child: image == null
              ? Stack(
                  fit: StackFit.expand,
                  children: [sketch(), borderOverlay],
                )
              : SpringBuilder(
                  from: _instant ? null : 0,
                  value: 1,
                  spring: Springs.fade,
                  builder: (context, value, _) {
                    final alpha = value.clamp(0.0, 1.0);
                    final settled = alpha >= 0.999;
                    final directBlit = settled && light >= 0.999;
                    return Stack(
                      fit: StackFit.expand,
                      children: [
                        // Skip ~35 sketch drawRRect calls once the cover has faded in!
                        if (!settled) sketch(),
                        RawImage(
                          image: image,
                          fit: BoxFit.cover,
                          alignment: Alignment.topCenter,
                          filterQuality: FilterQuality.medium,
                          color: directBlit
                              ? null
                              : Color.from(
                                  alpha: alpha,
                                  red: light,
                                  green: light,
                                  blue: light,
                                ),
                          colorBlendMode: directBlit
                              ? null
                              : BlendMode.modulate,
                        ),
                        borderOverlay,
                      ],
                    );
                  },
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
