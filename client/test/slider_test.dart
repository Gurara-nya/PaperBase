/// The sliders, whose thumbs are only painted: no walk through the app sees
/// them jump.
library;

import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paper_base/state/state.dart';
import 'package:paper_base/ui/ui.dart';

import 'app.dart';
import 'support.dart';

Finder _paintOf(Finder slider) => find.descendant(
  of: slider,
  matching: find.byWidgetPredicate(
    (widget) => widget is CustomPaint && widget.painter != null,
  ),
);

/// The shapes so [high] that [slider] paints.
List<RSuperellipse> _shapes(WidgetTester tester, Finder slider, double high) {
  final paint = tester.renderObject<RenderCustomPaint>(_paintOf(slider));
  final canvas = TestRecordingCanvas();
  paint.painter!.paint(canvas, paint.size);
  return [
    for (final call in canvas.invocations)
      if (call.invocation.memberName == #drawRSuperellipse)
        if (call.invocation.positionalArguments.first
            case final RSuperellipse shape when shape.height == high)
          shape,
  ];
}

/// Where the thumbs of [slider] are painted, from its left edge.
List<double> _thumbs(WidgetTester tester, Finder slider) => [
  for (final thumb in _shapes(tester, slider, 44))
    (thumb.left + thumb.right) / 2,
];

/// The rings of the keys around them.
List<double> _rings(WidgetTester tester, Finder slider) => [
  for (final ring in _shapes(tester, slider, 51)) (ring.left + ring.right) / 2,
];

/// The longest way [read] goes within a frame in the coming [milliseconds].
Future<double> _longestStep(
  TestApp app,
  double Function() read,
  int milliseconds,
) async {
  var last = read();
  var longest = 0.0;
  for (var at = 0; at < milliseconds; at += 16) {
    await app.run(16);
    longest = math.max(longest, (read() - last).abs());
    last = read();
  }
  return longest;
}

void main() {
  setUpAll(loadFonts);

  testWidgets('the thumb of a slider glides to a new value', (tester) async {
    final app = await TestApp.open(tester);
    await app.openTool('主题');
    final slider = find.byType(Slider);
    double thumb() => _thumbs(tester, slider).single;
    // The larger the text, the narrower the slider beside it.
    double width() => tester.getSize(slider).width;
    final notifier = app.state.read(settingsProvider.notifier);

    notifier.change((own) => own.copyWith(textScale: 1.4));
    final way = width() - thumb();
    expect(await _longestStep(app, thumb, 700), lessThan(way * 0.35));
    expect(thumb(), moreOrLessEquals(width() - 2, epsilon: 0.5));

    // Pressed somewhere else on its track.
    final pressed = tester.getRect(slider).centerLeft;
    final finger = await tester.startGesture(pressed);
    expect(await _longestStep(app, thumb, 500), lessThan(width() * 0.35));
    expect(thumb(), moreOrLessEquals(2, epsilon: 0.5));
    expect(app.state.read(settingsProvider).textScale, 0.8);

    // One digit more in the text over it does not push its bubble wide.
    double bubble() => _shapes(tester, slider, 32).single.width;
    final narrow = bubble();
    await finger.moveTo(tester.getRect(slider).centerRight);
    expect(await _longestStep(app, bubble, 500), lessThan(6));
    expect(bubble(), greaterThan(narrow + 6));
    expect(app.state.read(settingsProvider).textScale, 1.4);
    // However large the text gets, it stays under the finger.
    final track = tester.getRect(slider);
    expect(pressed.dy, inInclusiveRange(track.top, track.bottom));
    await finger.up();
    await app.close();
  });

  testWidgets('the years of a filter are pulled at either end', (tester) async {
    final app = await TestApp.open(tester);
    await app.go(AppTab.library);
    await app.tap('筛选');
    final years = {
      for (final paper in app.state.library.works) ?paper.year,
    }.toList()..sort();
    final last = years.length - 1;
    final slider = find.byType(SpanSlider);
    final track = tester.getRect(_paintOf(slider));
    Offset place(num at) =>
        Offset(track.left + 2 + (track.width - 4) * at / last, track.center.dy);
    (int?, int?) span() {
      final filter = app.state.read(filterProvider);
      return (filter.fromYear, filter.toYear);
    }

    Future<void> pull(
      num from,
      num to, [
      PointerDeviceKind kind = PointerDeviceKind.touch,
    ]) async {
      final finger = await tester.startGesture(place(from), kind: kind);
      await app.run(120);
      const steps = 24;
      for (var step = 1; step <= steps; step++) {
        await finger.moveTo(place(from + (to - from) * step / steps));
        await app.run(16);
      }
      await finger.up();
      await app.run(500);
    }

    expect(span(), (null, null));
    app.forget();
    await pull(0, 2);
    expect(span(), (years[2], null));
    final shown = app.state.read(visiblePapersProvider);
    expect(shown, isNotEmpty);
    expect(shown.every((paper) => paper.year! >= years[2]), isTrue);

    // Past the other end, which comes along.
    await pull(last, 1);
    expect(span(), (years[1], years[1]));
    // Both in one place now: the way the finger goes tells which is meant.
    await pull(1, 3);
    expect(span(), (years[1], years[3]));
    await pull(3, 1);
    expect(span(), (years[1], years[1]));
    await pull(1, 0);
    expect(span(), (null, years[1]));
    await pull(1, 3, PointerDeviceKind.mouse);
    expect(span(), (null, years[3]));
    // From somewhere on the track, where no end stands.
    await pull(4.2, 2, PointerDeviceKind.mouse);
    expect(span(), (null, years[2]));
    // Beside the end at the very edge.
    await pull(2, last);
    expect(span(), (null, null));
    final beyond = 15 / (track.width - 4) * last;
    await pull(last + beyond, 3);
    expect(span(), (null, years[3]));
    app.expectSmooth('what stands around the slider');

    // A finger that comes to rest on it and then goes up scrolls the page.
    final finger = await tester.startGesture(place(1));
    await app.run(300);
    for (var step = 1; step <= 12; step++) {
      await finger.moveBy(const Offset(0, -8));
      await app.run(16);
    }
    await finger.up();
    await app.run(500);
    expect(span(), (null, years[3]));
    // One that only taps means the place.
    await tester.tapAt(place(2));
    await app.run(500);
    expect(span(), (null, years[2]));

    // The keys move the end they are on, and only that one shows them.
    Future<void> focus(Finder Function(Finder) which) async {
      final handle = which(
        find.descendant(
          of: slider,
          matching: find.byType(FocusableActionDetector),
        ),
      );
      Focus.of(
        tester.element(
          find.descendant(of: handle, matching: find.byType(SizedBox)),
        ),
      ).requestFocus();
      await app.run(300);
    }

    await focus((handles) => handles.last);
    await app.press(LogicalKeyboardKey.arrowRight);
    expect(span(), (null, years[3]));
    expect(_rings(tester, slider), [_thumbs(tester, slider).last]);
    await focus((handles) => handles.first);
    await app.press(LogicalKeyboardKey.arrowRight);
    expect(span(), (years[1], years[3]));
    expect(_rings(tester, slider), [_thumbs(tester, slider).first]);

    // Let go of, both ends go back to where all is shown.
    await app.tester.tap(app.named('清除'));
    final step = await _longestStep(
      app,
      () => _thumbs(tester, slider).last,
      700,
    );
    expect(span(), (null, null));
    expect(_thumbs(tester, slider), [
      moreOrLessEquals(2, epsilon: 0.5),
      moreOrLessEquals(track.width - 2, epsilon: 0.5),
    ]);
    expect(step, inExclusiveRange(0, track.width * 0.3));
    await app.close();
  });
}
