import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart' show Glyph;
import 'package:paper_base/ui/motion/spring.dart';
import 'package:prism_ui/liquid_glass.dart' show LiquidGlassFade;

/// Set from a debugger to print, frame by frame, where the things whose label
/// contains it are.
String? trace;

class _Seen {
  _Seen(this.label, this.rect, this.shown, this.opacity);

  final String label;
  final Rect rect;

  /// The part inside every clip and the window; empty when out of sight.
  final Rect shown;
  final double opacity;

  bool get isVisible => opacity > 0.05 && shown.width > 1 && shown.height > 1;
}

typedef _Move = ({
  double size,
  String label,
  Rect from,
  Rect to,
  double opacity,
});

/// Compares what each frame shows with the frames around it. A moving thing
/// changes over many of them: one that differs from both of its neighbours is
/// a jump.
class JumpWatch {
  /// So many frames pass before anything is reported.
  static const settling = 4;
  static const _least = 6.0;
  static const _faint = 0.4;

  Map<RenderObject, _Seen> _last = const {};
  Map<RenderObject, _Move> _moves = const {};
  Map<RenderObject, _Move> _earlier = const {};
  Map<RenderObject, _Move> _before = const {};
  Set<RenderObject> _covered = {};
  Set<RenderObject> _coveredBefore = {};

  /// The buttons that menus are coming out of.
  List<Rect> _anchors = [];
  List<Rect> _anchorsBefore = [];

  /// Where the overlay looked at stands, in which menus place themselves.
  Matrix4 _stage = Matrix4.identity();

  /// The picture of an old look that fades out over the new one.
  Object? _veil;
  Object? _veilBefore;
  var _length = 0.0;
  var _frames = 0;

  /// How many frames were looked at.
  int get frames => _frames;

  /// Forgets what it saw, as when something is meant to change at once.
  void reset() {
    _last = const {};
    _moves = _earlier = _before = const {};
    _covered = {};
    _frames = 0;
  }

  /// What jumped in the frame just laid out, which took [length] milliseconds.
  /// A step in place is known to be one a frame later only.
  List<String> look(RenderView view, double length) {
    final now = <RenderObject, _Seen>{};
    _coveredBefore = _covered;
    _covered = {};
    _anchorsBefore = _anchors;
    _anchors = [];
    _veilBefore = _veil;
    final window = Offset.zero & view.size;
    _collect(view, Matrix4.identity(), window, 1, now);
    if (trace case final wanted?) {
      for (final seen in now.values) {
        if (seen.label.contains(wanted) && seen.isVisible) {
          debugPrint(
            'TRACE #$_frames ${seen.label} ${_at(seen.rect)} at ${seen.opacity.toStringAsFixed(2)} (${length.round()}ms)',
          );
        }
      }
    }
    final reports = _compare(now, window, length);
    _last = now;
    _frames++;
    return reports;
  }

  void _collect(
    RenderObject node,
    Matrix4 transform,
    Rect clip,
    double opacity,
    Map<RenderObject, _Seen> into,
  ) {
    if (node is RenderOffstage && node.offstage) {
      return;
    }
    var alpha = opacity;
    if (node is RenderOpacity) {
      alpha *= node.opacity;
    } else if (node is RenderAnimatedOpacity) {
      alpha *= node.opacity.value;
    } else if (node is RenderSliverOpacity) {
      alpha *= node.opacity;
    } else if (node.debugCreator case DebugCreator(
      element: Element(widget: LiquidGlassFade(:final opacity)),
    )) {
      alpha *= opacity.value.clamp(0.0, 1.0);
    } else if ('${node.runtimeType}' == '_RenderPresence') {
      alpha *= _presenceOf(node);
    } else if (node.debugLayer case OpacityLayer(alpha: final own?)) {
      alpha *= own / 255;
    }
    if (alpha < 0.02) {
      return;
    }
    if (node is RenderBox && node.hasSize) {
      final label = _labelOf(node);
      if (label != null) {
        final rect = MatrixUtils.transformRect(
          transform,
          Offset.zero & node.size,
        );
        final part = rect.intersect(clip);
        into[node] = _Seen(
          label,
          rect,
          part.width > 0 && part.height > 0 ? part : Rect.zero,
          alpha * _strengthOf(node),
        );
      }
    }
    void visit(RenderObject child) {
      final placed = transform.clone();
      node.applyPaintTransform(child, placed);
      final share = node is FadesChildren
          ? (node as FadesChildren).opacityOf(child)
          : 1.0;
      var inner = clip;
      if (node.describeApproximatePaintClip(child) case final own?) {
        final cut = MatrixUtils.transformRect(transform, own);
        final both = clip.intersect(cut);
        inner = both.width > 0 && both.height > 0 ? both : Rect.zero;
      }
      _collect(child, placed, inner, alpha * share, into);
    }

    final name = '${node.runtimeType}';
    if (name == '_RenderThemeCrossFade') {
      _veil = _widgetOf(node).snapshot;
    }
    if (name == '_RenderPopupMorph') {
      // A menu paints itself out of its button, at sizes only it knows.
      _anchors.add(
        MatrixUtils.transformRect(_stage, _widgetOf(node).anchor as Rect),
      );
      return;
    }
    if (name == '_RenderTheater') {
      // Pages under one that has fully come in are not painted.
      final covered = <RenderObject>{};
      node.visitChildren(covered.add);
      final outer = _stage;
      _stage = transform;
      node.visitChildrenForSemantics((child) {
        covered.remove(child);
        visit(child);
      });
      _stage = outer;
      _covered.addAll(covered);
    } else if (node is RenderIndexedStack ||
        node is RenderSliverMultiBoxAdaptor) {
      node.visitChildrenForSemantics(visit);
    } else {
      node.visitChildren(visit);
    }
  }

  /// The widget behind a part of the kit that keeps to itself how it paints.
  static dynamic _widgetOf(RenderObject node) =>
      (node.debugCreator! as DebugCreator).element.widget;

  /// How far a button of a bar has come in.
  static double _presenceOf(RenderObject node) {
    final Animation<double> presence = _widgetOf(node).presence;
    return presence.value.clamp(0.0, 1.0);
  }

  static String? _labelOf(RenderBox node) {
    switch (node) {
      case RenderParagraph():
        final text = node.text.toPlainText().replaceAll('\n', ' ').trim();
        // One digit alone is a wheel of a rolling number, which spins by.
        return text.isEmpty || text.length == 1 && int.tryParse(text) != null
            ? null
            : '"${text.length > 26 ? '${text.substring(0, 26)}…' : text}"';
      case RenderDecoratedBox():
        return switch (node.decoration) {
          BoxDecoration(:final color?) when color.a > 0.04 => '[box]',
          ShapeDecoration(:final color?) when color.a > 0.04 => '[shape]',
          _ => null,
        };
      case RenderImage():
        return '[image]';
      case RenderCustomPaint():
        final painter = node.painter ?? node.foregroundPainter;
        if (painter == null) {
          return null;
        }
        return '${painter.runtimeType}'.endsWith('GlyphPainter')
            ? '[glyph ${_nameOf((painter as dynamic).glyph as Object)}]'
            : '[${painter.runtimeType}]';
    }
    if ('${node.runtimeType}' == '_RenderLiquidGlass') {
      return '[glass]';
    }
    return null;
  }

  /// Tells glyphs apart, for another in the place of one is another shape. One
  /// that turns into another bit by bit is made anew for each frame, and its
  /// parts are no constant list as those of the rest are.
  static String _nameOf(Object glyph) {
    if (glyph is Glyph) {
      try {
        glyph.shapes.length = glyph.shapes.length;
        return 'in motion';
      } on UnsupportedError {
        // A constant.
      }
    }
    return identityHashCode(glyph).toRadixString(36);
  }

  /// How much of its own a node shows, where that is not up to a parent.
  static double _strengthOf(RenderBox node) => switch (node) {
    RenderDecoratedBox(decoration: BoxDecoration(:final color?)) => color.a,
    RenderDecoratedBox(decoration: ShapeDecoration(:final color?)) => color.a,
    RenderParagraph(:final text) => text.style?.color?.a ?? 1,
    RenderImage(:final opacity, :final color) =>
      (opacity?.value ?? 1) * (color?.a ?? 1),
    RenderCustomPaint(:final painter?)
        when '${painter.runtimeType}' == '_BarrierScrimPainter' =>
      ((painter as dynamic).animation as Animation<double>).value.clamp(
        0.0,
        1.0,
      ),
    _ => 1,
  };

  static String _at(Rect rect) =>
      '${rect.left.round()},${rect.top.round()} ${rect.width.round()}×${rect.height.round()}';

  static double _between(Rect a, Rect b) => [
    (a.left - b.left).abs(),
    (a.top - b.top).abs(),
    (a.right - b.right).abs(),
    (a.bottom - b.bottom).abs(),
  ].reduce(math.max);

  static bool _isUnder(RenderObject node, Set<RenderObject> roots) {
    for (RenderObject? at = node; at != null; at = at.parent) {
      if (roots.contains(at)) {
        return true;
      }
    }
    return false;
  }

  /// Whether another step like its last takes a thing out of the window.
  bool _wasLeaving(RenderObject node, Rect window) {
    final step = _moves[node];
    return step != null &&
        !step.to
            .shift((step.to.center - step.from.center) * 1.3)
            .overlaps(window);
  }

  List<String> _compare(
    Map<RenderObject, _Seen> now,
    Rect window,
    double length,
  ) {
    final reports = <String>[];
    final moves = <RenderObject, _Move>{};
    now.forEach((node, seen) {
      final before = _last[node];
      if (before == null || before.label != seen.label) {
        return;
      }
      // Text cut short shows more of itself as its box grows, and long text
      // breaks its lines elsewhere: where it begins is what counts.
      final (a, b) = (before.rect, seen.rect);
      moves[node] = (
        size: node is RenderParagraph
            ? math.max(
                (a.top - b.top).abs(),
                math.min((a.left - b.left).abs(), (a.right - b.right).abs()),
              )
            : _between(a, b),
        label: seen.label,
        from: before.rect,
        to: seen.rect,
        opacity: before.isVisible || seen.isVisible
            ? math.max(before.opacity, seen.opacity)
            : 0,
      );
    });
    // The step before this one, now that both its neighbours are known.
    _moves.forEach((node, move) {
      final earlier = _earlier[node];
      final later = moves[node];
      if (earlier != null &&
          later != null &&
          move.size > _least &&
          move.opacity > 0.15 &&
          [
                earlier.size,
                later.size,
                _before[node]?.size ?? 0,
              ].reduce(math.max) <
              move.size / 4) {
        reports.add(
          'moved ${move.size.round()}px ${move.label} ${_at(move.from)} → ${_at(move.to)} (${_length.round()}ms)',
        );
      }
    });

    final gone = <_Seen>[
      for (final MapEntry(:key, :value) in _last.entries)
        if (now[key]?.label != value.label &&
            value.isVisible &&
            value.opacity > _faint &&
            !_isUnder(key, _covered) &&
            !_wasLeaving(key, window))
          value,
    ];
    final come = <_Seen>[
      for (final MapEntry(:key, :value) in now.entries)
        if (_last[key]?.label != value.label &&
            value.isVisible &&
            value.opacity > _faint &&
            !_isUnder(key, _coveredBefore))
          value,
    ];
    // Built anew in about the same place is no change to the eye.
    for (final seen in [...come]) {
      final twin = gone
          .where(
            (old) =>
                old.label == seen.label && _between(old.rect, seen.rect) < 14,
          )
          .firstOrNull;
      if (twin != null) {
        come.remove(seen);
        gone.remove(twin);
      }
    }
    // A menu takes its button along and gives it back once it has shrunk to it.
    bool isInMenu(_Seen seen) => [
      ..._anchors,
      ..._anchorsBefore,
    ].any((anchor) => anchor.inflate(6).intersect(seen.rect) == seen.rect);
    come.removeWhere(isInMenu);
    gone.removeWhere(isInMenu);
    // Glass that has come to rest is a solid shape of the same look, which
    // stood under it before it is taken away.
    bool isShapeIn(Iterable<_Seen> frame, _Seen glass) => frame.any(
      (seen) =>
          seen.label == '[shape]' &&
          seen.isVisible &&
          _between(seen.rect, glass.rect) < 14,
    );
    come.removeWhere(
      (seen) => seen.label == '[glass]' && isShapeIn(_last.values, seen),
    );
    gone.removeWhere(
      (seen) => seen.label == '[glass]' && isShapeIn(now.values, seen),
    );
    if (_frames >= settling && (_veil == null || _veil == _veilBefore)) {
      for (final seen in come) {
        reports.add(
          'appeared ${seen.label} ${_at(seen.rect)} at ${seen.opacity.toStringAsFixed(2)} (${length.round()}ms)',
        );
      }
      for (final seen in gone) {
        reports.add(
          'vanished ${seen.label} ${_at(seen.rect)} at ${seen.opacity.toStringAsFixed(2)} (${length.round()}ms)',
        );
      }
    }
    _before = _earlier;
    _earlier = _moves;
    _moves = moves;
    _length = length;
    return reports;
  }
}
