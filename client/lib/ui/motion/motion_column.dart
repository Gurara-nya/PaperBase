import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'spring.dart';

class _Entry {
  _Entry(this.key, this.child);

  final Object key;
  Widget child;
  bool leaving = false;

  /// 0 gone … 1 in place, as a distance from its target.
  final presence = SpringScalar();
  final size = SpringScalar();
  final move = SpringScalar();
  double? natural;

  double get share => ((leaving ? 0.0 : 1.0) + presence.x).clamp(0.0, 1.0);

  /// How high it stands now, on its way in, out or to another height.
  double get height => math.max(0.0, (natural ?? 0) + size.x) * share;

  bool get isAtRest => presence.isAtRest && size.isAtRest && move.isAtRest;
}

/// [next] together with those of [before] that it lacks, each of which stays
/// behind the neighbor it had.
List<T> withLeaving<T>(List<T> before, List<T> next) {
  final all = [...next];
  for (final (index, entry) in before.indexed) {
    if (next.contains(entry)) {
      continue;
    }
    var at = 0;
    for (var ahead = index - 1; ahead >= 0; ahead--) {
      final found = all.indexOf(before[ahead]);
      if (found != -1) {
        at = found + 1;
        break;
      }
    }
    all.insert(at, entry);
  }
  return all;
}

/// A column whose children may come, go, change places and change height, each
/// of which it carries out as one continuous motion. For lists short enough
/// to build whole; a library page uses a `MotionGrid`.
class MotionColumn extends StatefulWidget {
  const MotionColumn({
    super.key,
    this.gap = 0,
    this.entersAtFirst = false,
    required this.children,
  });

  final double gap;

  /// Plays the entrance on the first build too, for a result list that
  /// replaces a loading state.
  final bool entersAtFirst;

  /// Every one needs a key.
  final List<Widget> children;

  @override
  State<MotionColumn> createState() => _MotionColumnState();
}

class _MotionColumnState extends State<MotionColumn>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_tick);
  final _clock = StepClock();
  final _changed = _Signal();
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
  void didUpdateWidget(MotionColumn oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  void _sync() {
    final byKey = {for (final entry in _entries) entry.key: entry};
    final next = <_Entry>[];
    final wanted = <Object>{};
    var delay = 0.0;
    for (final child in widget.children) {
      final key = child.key!;
      wanted.add(key);
      var entry = byKey[key];
      if (entry == null) {
        entry = _Entry(key, child);
        if ((!_first || widget.entersAtFirst) && !_still) {
          // Later ones start a little further back, so a list comes in as a
          // wave instead of a block.
          entry.presence.x = -1 - math.min(delay, 0.9);
          delay += 0.12;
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
    if (_still) {
      _entries = next;
      return;
    }
    for (final entry in _entries) {
      if (!wanted.contains(entry.key) && !entry.leaving) {
        entry
          ..presence.x += 1
          ..leaving = true;
      }
    }
    _entries = withLeaving(_entries, next);
    _wake();
  }

  void _wake() {
    if (!_ticker.isActive && _entries.any((entry) => !entry.isAtRest)) {
      _clock.reset();
      _ticker.start();
    }
  }

  void _tick(Duration elapsed) {
    final dt = _clock.advance(elapsed);
    var moving = false;
    for (final entry in _entries) {
      moving = entry.presence.step(dt, Springs.size, epsilon: 0.002) || moving;
      moving = entry.size.step(dt, Springs.size, epsilon: 0.1) || moving;
      moving = entry.move.step(dt, Springs.layout) || moving;
    }
    if (!moving) {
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
  Widget build(BuildContext context) => _ColumnBox(
    entries: List.of(_entries),
    gap: widget.gap,
    animates: !_still,
    changed: _changed,
    onDisplaced: _wake,
  );
}

class _Signal extends ChangeNotifier {
  void fire() => notifyListeners();
}

class _ColumnBox extends MultiChildRenderObjectWidget {
  _ColumnBox({
    required this.entries,
    required this.gap,
    required this.animates,
    required this.changed,
    required this.onDisplaced,
  }) : super(
         children: [
           for (final entry in entries)
             KeyedSubtree(
               key: ValueKey(entry.key),
               child: RepaintBoundary(child: entry.child),
             ),
         ],
       );

  final List<_Entry> entries;
  final double gap;
  final bool animates;
  final Listenable changed;
  final VoidCallback onDisplaced;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderColumnBox(
    entries: entries,
    gap: gap,
    animates: animates,
    changed: changed,
    onDisplaced: onDisplaced,
  );

  @override
  void updateRenderObject(BuildContext context, _RenderColumnBox renderObject) {
    renderObject
      ..entries = entries
      ..gap = gap
      ..animates = animates
      ..markNeedsLayout();
  }
}

class _ColumnParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderColumnBox extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _ColumnParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _ColumnParentData>
    implements FadesChildren {
  _RenderColumnBox({
    required this.entries,
    required this.gap,
    required this.animates,
    required this.changed,
    required this.onDisplaced,
  });

  List<_Entry> entries;
  double gap;
  bool animates;
  final Listenable changed;
  final VoidCallback onDisplaced;

  /// The entries as they followed each other in the last layout.
  var _before = const <_Entry>[];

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
    if (child.parentData is! _ColumnParentData) {
      child.parentData = _ColumnParentData();
    }
  }

  /// Where each of [line] stands when they follow each other as they are now.
  Map<_Entry, double> _topsOf(List<_Entry> line) {
    final tops = <_Entry, double>{};
    var y = 0.0;
    for (final entry in line) {
      tops[entry] = y;
      y += entry.height + gap * entry.share;
    }
    return tops;
  }

  @override
  void performLayout() {
    final inner = BoxConstraints.tightFor(width: constraints.maxWidth);
    var displaced = false;
    var child = firstChild;
    for (final entry in entries) {
      child!.layout(inner, parentUsesSize: true);
      final natural = child.size.height;
      final previous = entry.natural;
      if (previous != null && previous != natural && animates) {
        entry.size.x += previous - natural;
        displaced = true;
      }
      entry.natural = natural;
      child = childAfter(child);
    }
    final tops = _topsOf(entries);
    if (animates && !listEquals(_before, entries)) {
      // One that changed places is still seen at its old one and leaves from
      // there. Coming, going and changing height move the rest by themselves.
      final stood = _topsOf(_before);
      for (final entry in entries) {
        final shift = (stood[entry] ?? tops[entry]!) - tops[entry]!;
        if (shift.abs() > 0.01) {
          entry.move.x += shift;
          displaced = true;
        }
      }
    }
    _before = entries;
    var y = 0.0;
    child = firstChild;
    for (final entry in entries) {
      final data = child!.parentData! as _ColumnParentData;
      data.offset = Offset(0, tops[entry]! + entry.move.x);
      y = tops[entry]! + entry.height + gap * entry.share;
      child = data.nextSibling;
    }
    final last = entries.isEmpty ? 0.0 : gap * _trailingShare;
    size = constraints.constrain(
      Size(constraints.maxWidth, math.max(0, y - last)),
    );
    if (displaced) {
      onDisplaced();
    }
  }

  /// The gap after the last child still counts while others follow it out.
  double get _trailingShare {
    var share = 0.0;
    for (final entry in entries) {
      share = math.max(share, entry.share);
    }
    return share;
  }

  @override
  double opacityOf(RenderObject child) {
    var current = firstChild;
    for (final entry in entries) {
      if (current == child) {
        return entry.share * entry.share;
      }
      current = childAfter(current!);
    }
    return 1;
  }

  @override
  double computeMinIntrinsicHeight(double width) => 0;

  @override
  void paint(PaintingContext context, Offset offset) {
    var child = firstChild;
    for (final entry in entries) {
      final data = child!.parentData! as _ColumnParentData;
      final current = child;
      final share = entry.share;
      if (share > 0) {
        final at = offset + data.offset;
        final height = math.max(0.0, (entry.natural ?? 0) + entry.size.x);
        final clipped = !entry.size.isAtRest;
        void paintChild(PaintingContext context, Offset at) {
          if (clipped) {
            context.pushClipRect(
              needsCompositing,
              at,
              Rect.fromLTWH(-24, -24, size.width + 48, height + 48),
              (context, at) => context.paintChild(current, at),
            );
          } else {
            context.paintChild(current, at);
          }
        }

        if (share == 1) {
          paintChild(context, at);
        } else {
          context.pushOpacity(
            Offset.zero,
            (share * share * 255).round(),
            (context, _) =>
                paintChild(context, at + Offset(0, 10 * (1 - share))),
          );
        }
      }
      child = data.nextSibling;
    }
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}
