import 'dart:ui' show SemanticsUpdateBuilder;

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../ui/motion/spring.dart';
import 'semantics.dart';

/// Keeps what moves from jumping: every motion runs by a [FrameClock], and each
/// notch of a mouse wheel is handed on as a short glide, be it for a list, a
/// PDF or the graph. What it tells the engine of the widgets goes by a
/// [SemanticsLedger].
class AppBinding extends WidgetsFlutterBinding {
  static AppBinding? _instance;

  static WidgetsBinding ensureInitialized() => _instance ?? AppBinding();

  final _clock = FrameClock();
  final _ledger = SemanticsLedger();
  late final _glide = WheelGlide(super.handlePointerEvent);

  @override
  void initInstances() {
    super.initInstances();
    _instance = this;
  }

  @override
  void handleBeginFrame(Duration? rawTimeStamp) => super.handleBeginFrame(
    rawTimeStamp == null ? null : _clock.advance(rawTimeStamp),
  );

  /// Takes what the engine is told of the widgets.
  @protected
  SemanticsUpdateBuilder createEngineSemantics() =>
      super.createSemanticsUpdateBuilder();

  @override
  SemanticsUpdateBuilder createSemanticsUpdateBuilder() =>
      GuardedSemantics(createEngineSemantics(), _ledger);

  @override
  void handlePointerEvent(PointerEvent event) {
    if (event is PointerScrollEvent && _glide.take(event)) {
      return;
    }
    super.handlePointerEvent(event);
  }
}

/// The time by which all animations run, Flutter's own too. Of a frame that
/// took longer than [longestStep] it counts no more than that, so they go on
/// from where they were seen last.
class FrameClock {
  Duration? _last;
  Duration _lost = Duration.zero;

  Duration advance(Duration time) {
    if (_last case final last? when time - last > longestStep) {
      _lost += time - last - longestStep;
    }
    _last = time;
    return time - _lost;
  }
}

class WheelGlide {
  WheelGlide(this._send);

  /// Less than this, as from a fine-grained wheel, already comes smoothly.
  static const _notch = 24.0;
  static const _spring = SpringSpec(700, 1);

  final ValueChanged<PointerEvent> _send;
  final _x = SpringScalar();
  final _y = SpringScalar();
  final _clock = StepClock();
  PointerScrollEvent? _last;
  int? _frame;

  /// Whether [event] was taken in hand; its way is then sent in parts.
  bool take(PointerScrollEvent event) {
    final delta = event.scrollDelta;
    if (event.kind != PointerDeviceKind.mouse ||
        _frame == null && delta.distance < _notch ||
        WidgetsBinding
            .instance
            .platformDispatcher
            .accessibilityFeatures
            .disableAnimations) {
      return false;
    }
    _last = event;
    _x.x += delta.dx;
    _y.x += delta.dy;
    if (_frame == null) {
      _clock.reset();
      _schedule();
    }
    return true;
  }

  void _schedule() =>
      _frame = SchedulerBinding.instance.scheduleFrameCallback(_step);

  void _step(Duration time) {
    final dt = _clock.advance(time);
    final before = Offset(_x.x, _y.x);
    final moves = [
      _x.step(dt, _spring, epsilon: 0.4),
      _y.step(dt, _spring, epsilon: 0.4),
    ].contains(true);
    final event = _last!;
    _send(
      PointerScrollEvent(
        viewId: event.viewId,
        timeStamp: time,
        kind: event.kind,
        device: event.device,
        position: event.position,
        scrollDelta: before - Offset(_x.x, _y.x),
        embedderId: event.embedderId,
      ),
    );
    _frame = null;
    if (moves) {
      _schedule();
    }
  }
}
