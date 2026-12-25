import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:pdfrx/pdfrx.dart';

import '../../ui/motion/motion.dart';

/// What the view shows of a paper: the place in its middle, and how large.
typedef ReaderSight = ({Offset center, double zoom});

/// Takes the view of a paper elsewhere on a spring. It sets off and arrives
/// softly, and goes on from the speed it has when the goal changes on the way.
class ReaderGlide {
  ReaderGlide({required this.viewer, required this.wake});

  /// To another place, to another size, and along with the keys.
  static const travel = SpringSpec(150, 1);
  static const sizing = SpringSpec(280, 1);
  static const keys = SpringSpec(420, 1);

  final PdfViewerController viewer;

  /// Asks for [step] on the coming frames.
  final VoidCallback wake;

  /// How far the view still is from [_goal], the zoom in powers of e.
  final _x = SpringScalar();
  final _y = SpringScalar();
  final _zoom = SpringScalar();
  var _spring = travel;
  ReaderSight _goal = (center: Offset.zero, zoom: 1);

  /// What the viewer was last given while on the way. Anything else there now
  /// is the reader's own hand, which goes first.
  Matrix4? _given;
  Completer<void>? _arrival;

  bool get isUnderway => _given != null;

  /// What the view is going to show, or shows.
  ReaderSight get goal => _given == null ? _now : _goal;

  ReaderSight get _now =>
      (center: viewer.centerPosition, zoom: viewer.currentZoom);

  /// Completes on arrival, or when something else takes the view over.
  Future<void> to(Offset center, {double? zoom, SpringSpec spring = travel}) {
    final now = _now;
    final goal = _within((center: center, zoom: zoom ?? this.goal.zoom));
    if (_given == null) {
      for (final part in [_x, _y, _zoom]) {
        part.stop();
      }
    }
    _x.x = now.center.dx - goal.center.dx;
    _y.x = now.center.dy - goal.center.dy;
    _zoom.x = math.log(now.zoom / goal.zoom);
    _goal = goal;
    _spring = spring;
    _given = viewer.value.clone();
    _arrival?.complete();
    final arrival = _arrival = Completer<void>();
    if (WidgetsBinding
        .instance
        .platformDispatcher
        .accessibilityFeatures
        .disableAnimations) {
      for (final part in [_x, _y, _zoom]) {
        part.stop();
      }
      _show();
      stop();
    } else {
      wake();
    }
    return arrival.future;
  }

  /// [sight] kept inside the paper.
  ReaderSight _within(ReaderSight sight) {
    final size = viewer.viewSize;
    final at = viewer
        .calcMatrixForClampedToNearestBoundary(
          viewer.calcMatrixFor(sight.center, zoom: sight.zoom, viewSize: size),
          viewSize: size,
        )
        .storage;
    return (
      center: Offset(
        (size.width / 2 - at[12]) / sight.zoom,
        (size.height / 2 - at[13]) / sight.zoom,
      ),
      zoom: sight.zoom,
    );
  }

  void _show() {
    viewer.value = viewer.calcMatrixFor(
      _goal.center + Offset(_x.x, _y.x),
      zoom: _goal.zoom * math.exp(_zoom.x),
      viewSize: viewer.viewSize,
    );
    _given = viewer.value.clone();
  }

  void stop() {
    _given = null;
    _arrival?.complete();
    _arrival = null;
  }

  /// True while on the way.
  bool step(double dt) {
    if (_given == null) {
      return false;
    }
    if (!viewer.isReady || viewer.value != _given) {
      stop();
      return false;
    }
    final moves = [
      _x.step(dt, _spring),
      _y.step(dt, _spring),
      _zoom.step(dt, _spring, epsilon: 0.0005),
    ].contains(true);
    _show();
    if (!moves) {
      stop();
    }
    return moves;
  }
}
