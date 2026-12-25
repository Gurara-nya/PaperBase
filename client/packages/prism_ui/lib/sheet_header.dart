import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/context.dart';
import 'package:prism_ui/metrics.dart';
import 'package:prism_ui/scroll_behavior.dart';
import 'package:prism_ui/shape.dart';

import 'inherited.dart';
import 'sheet_navigator.dart';
import 'package:prism_ui/surface.dart';

class SheetDragHandle extends StatelessWidget {
  const SheetDragHandle({super.key});

  static const height = _topPadding + _thickness;

  static const _topPadding = 6.0;
  static const _thickness = 4.0;
  static const _width = 28.0;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: _topPadding),
      child: Container(
        alignment: Alignment.center,
        height: _thickness,
        width: _width,
        decoration: ShapeDecoration(
          color: context.colorScheme.onSurfaceVariant,
          shape: AppShape.all(_thickness / 2),
        ),
      ),
    );
  }
}

/// A drag handle, or its space, over [appBar], together exactly
/// [sheetAppBarHeight] tall.
class SheetToolBar extends StatelessWidget {
  const SheetToolBar({super.key, required this.appBar, this.dragHandle = true});

  static const _trailing =
      sheetAppBarHeight - SheetDragHandle.height - sheetToolbarHeight;

  final Widget appBar;
  final bool dragHandle;

  @override
  Widget build(BuildContext context) {
    final bar = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // A paged sheet holds its handle still over the pages it moves.
        dragHandle && !isSheetPage(context)
            ? const SheetDragHandle()
            : const SizedBox(height: SheetDragHandle.height),
        appBar,
        const SizedBox(height: _trailing),
      ],
    );
    return dragHandle
        ? GestureDetector(behavior: HitTestBehavior.opaque, child: bar)
        : bar;
  }
}

/// How much further along its fade a page's scrim is at the end of the bar than
/// at the start, where the buttons are glass: the title stands on the page's
/// color, and the buttons on what runs under them.
const double pageScrimLean = 0.62;

/// Fades the surface behind [child] toward its foot so content reads through,
/// easing out over [overhang] past the foot so the fade shows no edge. It thins
/// out toward the end as well by [lean], in heights of the fade.
class FloatingHeader extends StatelessWidget {
  const FloatingHeader({
    super.key,
    required this.backgroundColor,
    this.fadeStart = 0.5,
    this.overhang = 0,
    this.lean = 0,
    required this.child,
  });

  static const _alpha = 0.9;
  static const _fadeSteps = 8;

  final Color backgroundColor;
  final double fadeStart;
  final double overhang;
  final double lean;
  final Widget child;

  Gradient _scrimOf(Size size, TextDirection textDirection) {
    final height = size.height;
    final start = (height - overhang) * fadeStart / height;
    if (lean != 0 && !size.isEmpty) {
      return _leaningScrimOf(size, start * height, textDirection);
    }
    final stops = <double>[0];
    final colors = <Color>[backgroundColor.withValues(alpha: _alpha)];
    for (var i = 0; i <= _fadeSteps; i++) {
      final t = i / _fadeSteps;
      stops.add(start + (1 - start) * t);
      colors.add(
        backgroundColor.withValues(
          alpha: _alpha * (1 - Curves.easeInOut.transform(t)),
        ),
      );
    }
    return LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      stops: stops,
      colors: colors,
    );
  }

  /// The same fade along a line that leans toward the end: it is through at
  /// the foot at the start, and [lean] of its height sooner at the end.
  Gradient _leaningScrimOf(Size size, double start, TextDirection direction) {
    final fade = size.height - start;
    final slope = Offset(lean / size.width, 1 / fade);
    final run = slope / slope.distanceSquared;
    Alignment at(Offset place) => Alignment(
      (place.dx * 2 / size.width - 1) *
          (direction == TextDirection.ltr ? 1 : -1),
      place.dy * 2 / size.height - 1,
    );
    return LinearGradient(
      begin: at(Offset(0, start)),
      end: at(Offset(run.dx, start + run.dy)),
      colors: [
        for (var i = 0; i <= _fadeSteps; i++)
          backgroundColor.withValues(
            alpha: _alpha * (1 - Curves.easeInOut.transform(i / _fadeSteps)),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final direction = Directionality.of(context);
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          bottom: -overhang,
          child: IgnorePointer(
            child: LayoutBuilder(
              builder: (_, constraints) => DecoratedBox(
                decoration: BoxDecoration(
                  gradient: _scrimOf(constraints.biggest, direction),
                ),
              ),
            ),
          ),
        ),
        child,
      ],
    );
  }
}

/// Floats [header] over [body], fading it out so content reads through it
/// as it scrolls past; [footer] sits on its own surface.
class FloatingHeaderBody extends StatelessWidget {
  const FloatingHeaderBody({
    super.key,
    required this.backgroundColor,
    required this.header,
    required this.body,
    this.footer,
  });

  final Color backgroundColor;
  final Widget header;
  final Widget body;
  final Widget? footer;

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        RepaintBoundary(
          child: ScrollConfiguration(
            behavior: const ShowBarScrollBehavior(),
            child: body,
          ),
        ),
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: RepaintBoundary(
            child: FloatingHeader(
              backgroundColor: backgroundColor,
              child: header,
            ),
          ),
        ),
        if (footer != null)
          Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            child: RepaintBoundary(
              child: SheetOverhangLift(
                child: RepaintBoundary(
                  child: Surface.transparent(child: footer!),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Holds its child clear of the part of the sheet that hangs below the screen
/// while the sheet is dragged below its shortest detent.
class SheetOverhangLift extends SingleChildRenderObjectWidget {
  const SheetOverhangLift({super.key, super.child});

  @override
  RenderObject createRenderObject(BuildContext context) {
    return _RenderSheetOverhangLift(overhang: SheetOverhangScope.of(context));
  }

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _RenderSheetOverhangLift).overhang = SheetOverhangScope.of(
      context,
    );
  }
}

class _RenderSheetOverhangLift extends RenderTransform {
  _RenderSheetOverhangLift({required ValueListenable<double>? overhang})
    : _overhang = overhang,
      super(transform: Matrix4.identity(), transformHitTests: true) {
    _overhang?.addListener(_syncTransform);
  }

  ValueListenable<double>? _overhang;

  set overhang(ValueListenable<double>? value) {
    if (_overhang == value) {
      return;
    }
    _overhang?.removeListener(_syncTransform);
    _overhang = value;
    _overhang?.addListener(_syncTransform);
    _syncTransform();
  }

  @override
  void performLayout() {
    super.performLayout();
    _syncTransform();
  }

  @override
  void dispose() {
    _overhang?.removeListener(_syncTransform);
    super.dispose();
  }

  void _syncTransform() {
    transform = Matrix4.translationValues(0, -(_overhang?.value ?? 0), 0);
  }
}
