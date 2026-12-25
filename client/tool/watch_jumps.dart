// Runs the app and reports whatever changes place or size, appears or is gone
// within a single frame, while the app is being used:
//
//   flutter run -d windows -t tool/watch_jumps.dart
//
// A moving thing changes over many frames. One frame that differs from both
// of its neighbours is a jump. Lines name the frame's length too, as a frame
// that took long makes any motion look like one.
// ignore_for_file: avoid_print

import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:paper_base/app/binding.dart';
import 'package:paper_base/app/routes.dart';
import 'package:paper_base/main.dart' as app;
import 'package:paper_base/pages/reader/reader_page.dart';
import 'package:prism_ui/navigator.dart' show rootNavigatorKey;

import 'jumps.dart';
import 'watch_semantics.dart';

class _WatchBinding extends AppBinding {
  @override
  ui.SemanticsUpdateBuilder createEngineSemantics() =>
      SemanticsWatch(super.createEngineSemantics());
}

Future<void> main(List<String> arguments) async {
  _WatchBinding();
  await app.main(arguments);
  SchedulerBinding.instance.addTimingsCallback(_timings.addAll);
  final jumps = JumpWatch();
  final clock = Stopwatch()..start();
  SchedulerBinding.instance.addPersistentFrameCallback((_) {
    final view = RendererBinding.instance.renderViews.firstOrNull;
    if (view == null) {
      return;
    }
    final frame = jumps.frames;
    final reports = jumps.look(view, clock.elapsedMicroseconds / 1000);
    clock.reset();
    for (final line in reports.take(9)) {
      print('JUMP #$frame $line');
    }
    if (reports.length > 9) {
      print('JUMP #$frame … and ${reports.length - 9} more');
    }
  });
  print('WATCH started');
}

/// Asked from a debugger: opens a paper to read, wherever the app stands.
/// It may be asked in the middle of a frame, so it waits that out.
void read(String id) => Timer.run(
  () => pushFullPage<void>(
    rootNavigatorKey.currentContext!,
    ReaderPage(paperId: id),
  ),
);

/// Asked from a debugger: presses keys one on top of the other and lets them go
/// again, as in `chord('Control Left+Key F')`. Named as [PhysicalKeyboardKey]
/// names them.
void chord(String names) => Timer.run(() {
  final keys = [
    for (final name in names.split('+'))
      (
        PhysicalKeyboardKey.knownPhysicalKeys.firstWhere(
          (key) => key.debugName == name,
        ),
        LogicalKeyboardKey.knownLogicalKeys.firstWhere(
          (key) =>
              key.keyLabel ==
              switch (name) {
                'Equal' => '=',
                'Minus' => '-',
                _ => name.replaceFirst('Key ', '').replaceFirst('Digit ', ''),
              },
        ),
      ),
  ];
  void send(
    ui.KeyEventType type,
    (PhysicalKeyboardKey, LogicalKeyboardKey) key,
  ) => ui.PlatformDispatcher.instance.onKeyData!(
    ui.KeyData(
      timeStamp: Duration.zero,
      type: type,
      physical: key.$1.usbHidUsage,
      logical: key.$2.keyId,
      character: null,
      synthesized: true,
    ),
  );
  for (final key in keys) {
    send(ui.KeyEventType.down, key);
  }
  for (final key in keys.reversed) {
    send(ui.KeyEventType.up, key);
  }
});

final _timings = <FrameTiming>[];

/// Asked from a debugger: how long the frames since the last time took, in
/// milliseconds, to build and to draw.
String timings() {
  String spread(Duration Function(FrameTiming) of) {
    final all = [for (final frame in _timings) of(frame).inMicroseconds / 1000]
      ..sort();
    if (all.isEmpty) {
      return '-';
    }
    String at(double share) =>
        all[((all.length - 1) * share).round()].toStringAsFixed(1);
    return '${at(0.5)} (90% ${at(0.9)}, most ${at(1)})';
  }

  final said =
      '${_timings.length} frames, build ${spread((frame) => frame.buildDuration)}, '
      'raster ${spread((frame) => frame.rasterDuration)}, '
      'whole ${spread((frame) => frame.totalSpan)}';
  _timings.clear();
  return said;
}

/// Asked from a debugger: presses the mouse's back button at ([x], [y]).
void mouseBack(double x, double y) => Timer.run(() {
  final ratio = ui.PlatformDispatcher.instance.views.first.devicePixelRatio;
  ui.PointerData data(ui.PointerChange change, int buttons) => ui.PointerData(
    viewId: ui.PlatformDispatcher.instance.views.first.viewId,
    change: change,
    kind: ui.PointerDeviceKind.mouse,
    device: 77,
    physicalX: x * ratio,
    physicalY: y * ratio,
    buttons: buttons,
  );
  ui.PlatformDispatcher.instance.onPointerDataPacket!(
    ui.PointerDataPacket(
      data: [
        data(ui.PointerChange.add, 0),
        data(ui.PointerChange.hover, 0),
        data(ui.PointerChange.down, 8),
        data(ui.PointerChange.up, 0),
        data(ui.PointerChange.remove, 0),
      ],
    ),
  );
});
