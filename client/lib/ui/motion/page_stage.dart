import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'spring.dart';

/// Keeps every visited page alive and crosses from one to the next: the old
/// page gives way as the new one rides in from its side. A switch made during
/// another picks every page up where it is.
class PageStage extends StatefulWidget {
  const PageStage({
    super.key,
    required this.index,
    required this.itemCount,
    required this.axis,
    required this.pageBuilder,
    this.distance = 36,
  });

  final int index;
  final int itemCount;
  final Axis axis;
  final double distance;
  final Widget Function(BuildContext context, int index, bool isActive)
  pageBuilder;

  @override
  State<PageStage> createState() => _PageStageState();
}

class _Actor {
  _Actor({required this.shown, required double side}) : target = side;

  bool shown;

  /// Where it rests: 0 on stage, else the side it waits on.
  double target;
  final slide = SpringScalar();
  final fade = SpringScalar();

  double get position => target + slide.x;
  double get opacity => ((shown ? 1.0 : 0.0) + fade.x).clamp(0.0, 1.0);

  void moveTo({required bool shown, required double side}) {
    if (this.shown != shown) {
      fade.x += shown ? -1 : 1;
      this.shown = shown;
    }
    if (target != side) {
      // Unseen, it changes sides without crossing the stage.
      if (opacity > 0.001) {
        slide.x += target - side;
      } else {
        slide.stop();
      }
      target = side;
    }
  }
}

class _PageStageState extends State<PageStage>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_tick);
  final _clock = StepClock();
  final _actors = <int, _Actor>{};

  @override
  void initState() {
    super.initState();
    _actors[widget.index] = _Actor(shown: true, side: 0);
  }

  @override
  void didUpdateWidget(PageStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.index == widget.index) {
      return;
    }
    final entering = _actors.putIfAbsent(
      widget.index,
      () => _Actor(shown: false, side: widget.index > oldWidget.index ? 1 : -1),
    );
    if (!entering.shown && entering.opacity <= 0.001) {
      entering
        ..target = widget.index > oldWidget.index ? 1 : -1
        ..slide.stop();
    }
    for (final MapEntry(key: index, value: actor) in _actors.entries) {
      actor.moveTo(
        shown: index == widget.index,
        side: index == widget.index
            ? 0
            : (index - widget.index).sign.toDouble(),
      );
      if (index == widget.index && actor.slide.isAtRest && actor.fade.x < 0) {
        actor.slide.x = (index - oldWidget.index).sign.toDouble();
      }
    }
    if (MediaQuery.disableAnimationsOf(context)) {
      for (final actor in _actors.values) {
        actor.slide.stop();
        actor.fade.stop();
      }
      return;
    }
    if (!_ticker.isActive) {
      _clock.reset();
      _ticker.start();
    }
  }

  void _tick(Duration elapsed) {
    final dt = _clock.advance(elapsed);
    var moving = false;
    for (final actor in _actors.values) {
      moving = actor.slide.step(dt, Springs.page, epsilon: 0.002) || moving;
      moving = actor.fade.step(dt, Springs.fade, epsilon: 0.004) || moving;
    }
    if (!moving) {
      _ticker.stop();
    }
    setState(() {});
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final indexes = _actors.keys.toList()..sort();
    // The one coming in lies on top.
    indexes
      ..remove(widget.index)
      ..add(widget.index);
    return Stack(
      fit: StackFit.expand,
      children: [
        for (final index in indexes)
          _buildPage(context, index, _actors[index]!),
      ],
    );
  }

  Widget _buildPage(BuildContext context, int index, _Actor actor) {
    final active = index == widget.index;
    final opacity = actor.opacity;
    // The page leaving clears the stage before the other has fully come.
    final shown = active
        ? Curves.easeOut.transform(opacity)
        : math.max(0.0, opacity * 1.6 - 0.6);
    final travel = widget.distance * actor.position;
    final parked = !active && opacity <= 0.001;
    return _Parked(
      key: ValueKey(index),
      offstage: parked,
      child: Fade(
        opacity: shown,
        child: Transform.translate(
          offset: widget.axis == Axis.vertical
              ? Offset(0, travel)
              : Offset(travel, 0),
          child: IgnorePointer(
            ignoring: !active,
            child: _KeptMedia(
              parked: parked,
              child: widget.pageBuilder(context, index, active),
            ),
          ),
        ),
      ),
    );
  }
}

/// Gives a page the [MediaQuery] around it, or the one it was left with while
/// it is [parked]: text that gets larger bit by bit would else have every page
/// built anew each time, seen or not.
class _KeptMedia extends StatefulWidget {
  const _KeptMedia({required this.parked, required this.child});

  final bool parked;
  final Widget child;

  @override
  State<_KeptMedia> createState() => _KeptMediaState();
}

class _KeptMediaState extends State<_KeptMedia> {
  MediaQueryData? _kept;

  @override
  Widget build(BuildContext context) {
    final around = MediaQuery.of(context);
    final data = _kept = widget.parked ? _kept ?? around : around;
    return MediaQuery(data: data, child: widget.child);
  }
}

/// Keeps a page that is out of sight in the layout it was left with, as a
/// navigator does with the pages under the topmost one. Following the window,
/// it would only slow down the page that is seen, and its springs stand still.
class _Parked extends Offstage {
  const _Parked({super.key, required super.offstage, required super.child});

  @override
  RenderOffstage createRenderObject(BuildContext context) =>
      _RenderParked(offstage: offstage);
}

class _RenderParked extends RenderOffstage {
  _RenderParked({required super.offstage});

  @override
  void performLayout() {
    if (!offstage) {
      super.performLayout();
    }
  }
}
