import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'spring.dart';

class _Entry {
  _Entry(this.key, this.child);

  final Object key;
  Widget child;
  bool leaving = false;

  /// All of these are distances from where the entry is to end up.
  final presence = SpringScalar();
  final x = SpringScalar();
  final y = SpringScalar();

  /// Its place in the flow; one leaving keeps the last it had.
  Offset? at;

  double get share => ((leaving ? 0.0 : 1.0) + presence.x).clamp(0.0, 1.0);

  Offset get shown => at! + Offset(x.x, y.x);
}

/// A wrap of chips that may come, go and change places. The others glide into
/// the room one leaves, across lines too.
class MotionWrap extends StatefulWidget {
  const MotionWrap({
    super.key,
    this.spacing = 8,
    this.runSpacing = 8,
    this.isCentered = false,
    required this.children,
  });

  final double spacing;
  final double runSpacing;

  /// Whether a line that is not full stands in the middle.
  final bool isCentered;

  /// Every one needs a key.
  final List<Widget> children;

  @override
  State<MotionWrap> createState() => _MotionWrapState();
}

class _MotionWrapState extends State<MotionWrap>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_tick);
  final _clock = StepClock();
  final _changed = _Signal();
  final _width = SpringScalar();
  final _height = SpringScalar();
  var _entries = <_Entry>[];
  bool _first = true;

  bool get _still => MediaQuery.disableAnimationsOf(context);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_first) {
      _sync();
      _first = false;
    }
  }

  @override
  void didUpdateWidget(MotionWrap oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  void _sync() {
    final byKey = {for (final entry in _entries) entry.key: entry};
    final next = <_Entry>[];
    for (final child in widget.children) {
      final key = child.key!;
      var entry = byKey.remove(key);
      if (entry == null) {
        entry = _Entry(key, child);
        if (!_first && !_still) {
          entry.presence.x = -1;
        }
      } else {
        entry.child = child;
        if (entry.leaving) {
          entry
            ..presence.x -= 1
            ..leaving = false;
        }
      }
      next.add(entry);
    }
    if (!_still) {
      for (final entry in byKey.values) {
        if (!entry.leaving) {
          entry
            ..presence.x += 1
            ..leaving = true;
        }
      }
      // Under the ones that stay, which slide over it.
      next.insertAll(0, byKey.values.where((entry) => entry.at != null));
    }
    _entries = next;
    _wake();
  }

  bool get _moves =>
      !_width.isAtRest ||
      !_height.isAtRest ||
      _entries.any(
        (entry) =>
            !entry.presence.isAtRest || !entry.x.isAtRest || !entry.y.isAtRest,
      );

  void _wake() {
    if (!_ticker.isActive && _moves) {
      _clock.reset();
      _ticker.start();
    }
  }

  void _tick(Duration elapsed) {
    final dt = _clock.advance(elapsed);
    _width.step(dt, Springs.size, epsilon: 0.1);
    _height.step(dt, Springs.size, epsilon: 0.1);
    for (final entry in _entries) {
      entry.presence.step(dt, Springs.fade, epsilon: 0.002);
      entry.x.step(dt, Springs.layout);
      entry.y.step(dt, Springs.layout);
    }
    if (!_moves) {
      _ticker.stop();
    }
    final count = _entries.length;
    _entries.removeWhere((entry) => entry.leaving && entry.presence.isAtRest);
    if (_entries.length != count) {
      setState(() {});
    } else {
      _changed.fire();
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    _changed.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _WrapBox(
    entries: List.of(_entries),
    spacing: widget.spacing,
    runSpacing: widget.runSpacing,
    isCentered: widget.isCentered,
    width: _width,
    height: _height,
    animates: !_still,
    changed: _changed,
    onDisplaced: _wake,
  );
}

class _Signal extends ChangeNotifier {
  void fire() => notifyListeners();
}

class _WrapBox extends MultiChildRenderObjectWidget {
  _WrapBox({
    required this.entries,
    required this.spacing,
    required this.runSpacing,
    required this.isCentered,
    required this.width,
    required this.height,
    required this.animates,
    required this.changed,
    required this.onDisplaced,
  }) : super(
         children: [
           for (final entry in entries)
             KeyedSubtree(
               key: ValueKey(entry.key),
               child: IgnorePointer(
                 ignoring: entry.leaving,
                 child: entry.child,
               ),
             ),
         ],
       );

  final List<_Entry> entries;
  final double spacing;
  final double runSpacing;
  final bool isCentered;
  final SpringScalar width;
  final SpringScalar height;
  final bool animates;
  final Listenable changed;
  final VoidCallback onDisplaced;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderWrapBox(
    entries: entries,
    spacing: spacing,
    runSpacing: runSpacing,
    isCentered: isCentered,
    width: width,
    height: height,
    animates: animates,
    changed: changed,
    onDisplaced: onDisplaced,
  );

  @override
  void updateRenderObject(BuildContext context, _RenderWrapBox renderObject) {
    renderObject
      ..entries = entries
      ..spacing = spacing
      ..runSpacing = runSpacing
      ..isCentered = isCentered
      ..animates = animates
      ..markNeedsLayout();
  }
}

class _WrapParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderWrapBox extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _WrapParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _WrapParentData>
    implements FadesChildren {
  _RenderWrapBox({
    required this.entries,
    required this.spacing,
    required this.runSpacing,
    required this.isCentered,
    required this.width,
    required this.height,
    required this.animates,
    required this.changed,
    required this.onDisplaced,
  });

  List<_Entry> entries;
  double spacing;
  double runSpacing;
  bool isCentered;

  /// Eased only where nothing outside sets the width.
  final SpringScalar width;
  final SpringScalar height;
  bool animates;
  final Listenable changed;
  final VoidCallback onDisplaced;
  Size? _natural;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    changed.addListener(markNeedsLayout);
  }

  @override
  void detach() {
    changed.removeListener(markNeedsLayout);
    super.detach();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _WrapParentData) {
      child.parentData = _WrapParentData();
    }
  }

  /// Sets each entry's place and returns the size all take together.
  Size _flow(
    BoxConstraints constraints,
    Size Function(RenderBox child, BoxConstraints inner) sizeOf,
    void Function(_Entry entry, Offset at) place,
  ) {
    final inner = BoxConstraints(maxWidth: constraints.maxWidth);
    var x = 0.0;
    var y = 0.0;
    var line = 0.0;
    var widest = 0.0;
    final waiting = <(_Entry, double, double)>[];
    void closeLine() {
      final spare = isCentered && constraints.maxWidth.isFinite
          ? (constraints.maxWidth - x + spacing) / 2
          : 0.0;
      for (final (entry, x, height) in waiting) {
        place(entry, Offset(spare + x, y + (line - height) / 2));
      }
      waiting.clear();
    }

    var child = firstChild;
    for (final entry in entries) {
      final size = sizeOf(child!, inner);
      if (!entry.leaving) {
        if (x > 0 && x + size.width > constraints.maxWidth + 0.01) {
          closeLine();
          x = 0;
          y += line + runSpacing;
          line = 0;
        }
        waiting.add((entry, x, size.height));
        widest = math.max(widest, x + size.width);
        line = math.max(line, size.height);
        x += size.width + spacing;
      }
      child = childAfter(child);
    }
    closeLine();
    return Size(
      constraints.maxWidth.isFinite ? constraints.maxWidth : widest,
      y + line,
    );
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.constrain(
    _flow(constraints, (child, inner) => child.getDryLayout(inner), (_, _) {}),
  );

  @override
  void performLayout() {
    var displaced = false;
    final whole = _flow(
      constraints,
      (child, inner) {
        child.layout(inner, parentUsesSize: true);
        return child.size;
      },
      (entry, at) {
        final before = entry.at;
        entry.at = at;
        if (before != null && before != at && animates) {
          entry.x.x += before.dx - at.dx;
          entry.y.x += before.dy - at.dy;
          displaced = true;
        }
      },
    );
    var child = firstChild;
    for (final entry in entries) {
      final data = child!.parentData! as _WrapParentData;
      data.offset = entry.shown;
      child = data.nextSibling;
    }
    final before = _natural;
    _natural = whole;
    if (before != null && before != whole && animates) {
      if (!constraints.maxWidth.isFinite) {
        width.x += before.width - whole.width;
      }
      height.x += before.height - whole.height;
      displaced = true;
    }
    size = constraints.constrain(
      Size(
        math.max(0, whole.width + width.x),
        math.max(0, whole.height + height.x),
      ),
    );
    if (displaced) {
      onDisplaced();
    }
  }

  @override
  double opacityOf(RenderObject child) {
    var current = firstChild;
    for (final entry in entries) {
      if (current == child) {
        return entry.share;
      }
      current = childAfter(current!);
    }
    return 1;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    var child = firstChild;
    for (final entry in entries) {
      final data = child!.parentData! as _WrapParentData;
      final current = child;
      final share = entry.share;
      final at = offset + data.offset;
      if (share == 1) {
        context.paintChild(current, at);
      } else if (share > 0) {
        final scale = 0.7 + 0.3 * share;
        final center = current.size.center(Offset.zero);
        final transform = Matrix4.identity()
          ..translateByDouble(center.dx, center.dy, 0, 1)
          ..scaleByDouble(scale, scale, 1, 1)
          ..translateByDouble(-center.dx, -center.dy, 0, 1);
        context.pushOpacity(
          Offset.zero,
          (share * 255).round(),
          (context, _) => context.pushTransform(
            true,
            at,
            transform,
            (context, offset) => context.paintChild(current, offset),
          ),
        );
      }
      child = data.nextSibling;
    }
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    var child = firstChild;
    for (final entry in entries) {
      if (!entry.leaving) {
        visitor(child!);
      }
      child = childAfter(child!);
    }
  }
}
