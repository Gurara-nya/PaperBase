import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paper_base/app/binding.dart';
import 'package:paper_base/ui/motion/motion.dart';
import 'package:path/path.dart' as p;
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/scroll_behavior.dart';

const _frame = Duration(milliseconds: 16);
const _style = TextStyle(fontSize: 20);

/// Shows [child] by itself at the top left, no wider than [width].
Future<void> _show(
  WidgetTester tester,
  Widget child, {
  double width = 400,
  bool still = false,
}) => tester.pumpWidget(
  MediaQuery(
    data: MediaQueryData(disableAnimations: still),
    child: Directionality(
      textDirection: TextDirection.ltr,
      child: Align(
        alignment: Alignment.topLeft,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: width),
          child: child,
        ),
      ),
    ),
  ),
);

Widget _box(String name, {double width = 50, double height = 20}) =>
    SizedBox(key: ValueKey(name), width: width, height: height);

/// What [read] gives in each of the coming frames, the state now first.
Future<List<double>> _follow(
  WidgetTester tester,
  double Function() read, {
  int frames = 60,
}) async {
  final seen = [read()];
  for (var i = 0; i < frames; i++) {
    await tester.pump(_frame);
    seen.add(read());
  }
  return seen;
}

double _largestStep(List<double> course) =>
    [for (var i = 1; i < course.length; i++) (course[i] - course[i - 1]).abs()]
        .reduce((a, b) => a > b ? a : b);

void main() {
  group('a spring', () {
    testWidgets('turned around midway goes on from its place and speed', (
      tester,
    ) async {
      final value = SpringValue(
        vsync: tester,
        value: 0,
        spring: Springs.layout,
        epsilon: 0.01,
      );
      addTearDown(value.dispose);
      value.target = 100;
      final there = await _follow(tester, () => value.value, frames: 9);
      expect(there.last, inExclusiveRange(20, 95));
      final speed = there.last - there[there.length - 2];
      value.target = 0;
      final back = await _follow(tester, () => value.value, frames: 90);
      expect(back.first, there.last);
      // Slowed down, not thrown back.
      expect(back[1] - back[0], inExclusiveRange(0, speed));
      expect(back.last, 0);
    });

    testWidgets('does not skip ahead in a frame that took long', (
      tester,
    ) async {
      final value = SpringValue(
        vsync: tester,
        value: 0,
        spring: Springs.layout,
      );
      addTearDown(value.dispose);
      value.target = 100;
      await tester.pump(_frame);
      await tester.pump(_frame);
      final before = value.value;
      await tester.pump(const Duration(seconds: 1));
      expect(value.value - before, lessThan(40));
      await tester.pump(const Duration(seconds: 1));
      await _follow(tester, () => value.value, frames: 90);
      expect(value.value, 100);
    });

    testWidgets('is at once where a change nobody sees puts it', (
      tester,
    ) async {
      var told = 0;
      final value = SpringValue(vsync: tester, value: 0)
        ..addListener(() => told++);
      addTearDown(value.dispose);
      value.target = 1;
      await tester.pump(_frame);
      value.jumpTo(5);
      expect(value.value, 5);
      final before = told;
      await tester.pump(_frame);
      expect(told, before);
    });
  });

  group('time', () {
    test('of a frame that took long counts as that of a slow one', () {
      final clock = FrameClock();
      const ms = Duration(milliseconds: 1);
      expect(clock.advance(ms * 100), ms * 100);
      expect(clock.advance(ms * 116), ms * 116);
      final late = clock.advance(ms * 1116);
      expect(late, ms * 116 + longestStep);
      expect(clock.advance(ms * 1132), late + ms * 16);
    });

    testWidgets('of a steady ticker never leaps and starts anew', (
      tester,
    ) async {
      final seen = <Duration>[];
      final ticker = SteadyTickers(tester).createTicker(seen.add)..start();
      addTearDown(ticker.dispose);
      await tester.pump(_frame);
      await tester.pump(_frame);
      await tester.pump(const Duration(seconds: 2));
      await tester.pump(_frame);
      ticker.stop();
      for (var i = 1; i < seen.length; i++) {
        expect(
          seen[i] - seen[i - 1],
          lessThanOrEqualTo(const Duration(milliseconds: 34)),
        );
      }
      seen.clear();
      ticker.start();
      await tester.pump(_frame);
      expect(seen.last, lessThan(const Duration(milliseconds: 34)));
      ticker.stop();
    });

    testWidgets('a notch of the wheel goes its whole way in parts', (
      tester,
    ) async {
      final sent = <double>[];
      final glide = WheelGlide(
        (event) => sent.add((event as PointerScrollEvent).scrollDelta.dy),
      );
      PointerScrollEvent notch(double dy) => PointerScrollEvent(
        kind: PointerDeviceKind.mouse,
        scrollDelta: Offset(0, dy),
      );
      expect(glide.take(notch(4)), isFalse, reason: 'already comes smoothly');
      expect(glide.take(notch(100)), isTrue);
      for (var i = 0; i < 4; i++) {
        await tester.pump(_frame);
      }
      expect(glide.take(notch(100)), isTrue);
      for (var i = 0; i < 60; i++) {
        await tester.pump(_frame);
      }
      expect(sent.length, greaterThan(10));
      expect(sent.reduce((a, b) => a + b), moreOrLessEquals(200));
      expect(sent, everyElement(inInclusiveRange(0, 60)));
      expect(SchedulerBinding.instance.hasScheduledFrame, isFalse);
    });
  });

  group('a size', () {
    testWidgets('carries what stands below along', (tester) async {
      Widget at(double height) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SpringSize(child: SizedBox(width: 50, height: height)),
          _box('below'),
        ],
      );
      await _show(tester, at(20));
      await _show(tester, at(120));
      final course = await _follow(
        tester,
        () => tester.getTopLeft(find.byKey(const ValueKey('below'))).dy,
      );
      expect(course.first, 20, reason: 'nothing has moved yet');
      expect(course.last, 120);
      expect(_largestStep(course), lessThan(20));
    });

    testWidgets('changes at once where motion is not wanted', (tester) async {
      Widget at(double height) => SpringSize(
        child: SizedBox(key: const ValueKey('it'), width: 50, height: height),
      );
      await _show(tester, at(20), still: true);
      await _show(tester, at(120), still: true);
      expect(tester.getSize(find.byType(SpringSize)).height, 120);
    });

    testWidgets('of a line of text ends where its room does', (tester) async {
      Widget line(String text) => Row(
        children: [
          Flexible(child: SwapText(text, style: _style)),
          _box('after', width: 30),
        ],
      );
      await _show(tester, line('short'), width: 200);
      await _show(
        tester,
        line('much longer than there is room for'),
        width: 200,
      );
      final course = await _follow(
        tester,
        () => tester.getTopRight(find.byKey(const ValueKey('after'))).dx,
      );
      expect(course.last, 200);
      expect(course, everyElement(lessThanOrEqualTo(200)));
      expect(_largestStep(course), lessThan(24));
    });
  });

  group('what opens and closes', () {
    testWidgets('takes room bit by bit, and none once it has gone', (
      tester,
    ) async {
      Widget at(bool visible) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SpringReveal(visible: visible, child: _box('it', height: 100)),
          _box('below'),
        ],
      );
      double top() => tester.getTopLeft(find.byKey(const ValueKey('below'))).dy;
      await _show(tester, at(false));
      expect(find.byKey(const ValueKey('it')), findsNothing);
      await _show(tester, at(true));
      final opening = await _follow(tester, top);
      expect((opening.first, opening.last), (0, 100));
      expect(_largestStep(opening), lessThan(20));
      await _show(tester, at(false));
      final closing = await _follow(tester, top);
      expect((closing.first, closing.last), (100, 0));
      expect(find.byKey(const ValueKey('it')), findsNothing);
    });

    testWidgets('shows what it had while it closes', (tester) async {
      Widget at(String? text) => SpringReveal(
        visible: text != null,
        child: Text(text ?? '', style: _style),
      );
      await _show(tester, at('something'));
      await _show(tester, at(null));
      await tester.pump(_frame);
      expect(find.text('something'), findsOneWidget);
      await _follow(tester, () => 0);
      expect(find.text('something'), findsNothing);
    });
  });

  group('children that come and go', () {
    test('keep beside whom they stood on their way out', () {
      expect(withLeaving(['a', 'b', 'c'], ['a', 'c']), ['a', 'b', 'c']);
      expect(withLeaving(['a', 'b', 'c'], ['c', 'a']), ['c', 'a', 'b']);
      expect(withLeaving(['a', 'b'], ['x']), ['a', 'b', 'x']);
      expect(withLeaving(<String>[], ['x']), ['x']);
    });

    for (final (name, build, axis) in [
      (
        'a column',
        (List<Widget> children) => MotionColumn(gap: 10, children: children),
        Axis.vertical,
      ),
      (
        'a row',
        (List<Widget> children) => MotionRow(gap: 10, children: children),
        Axis.horizontal,
      ),
      (
        'a wrap',
        (List<Widget> children) => MotionWrap(spacing: 10, children: children),
        Axis.horizontal,
      ),
    ]) {
      testWidgets('of $name push the others along', (tester) async {
        double last() {
          final at = tester.getTopLeft(find.byKey(const ValueKey('c')).last);
          return axis == Axis.vertical ? at.dy : at.dx;
        }

        await _show(tester, build([_box('a'), _box('b'), _box('c')]));
        final rest = last();
        await _show(tester, build([_box('a'), _box('c')]));
        final going = await _follow(tester, last);
        expect(going.first, rest);
        expect(going.last, rest - (axis == Axis.vertical ? 30 : 60));
        expect(_largestStep(going), lessThan(12));
        expect(find.byKey(const ValueKey('b')), findsNothing);
        await _show(tester, build([_box('a'), _box('b'), _box('c')]));
        final coming = await _follow(tester, last);
        expect((coming.first, coming.last), (going.last, rest));
        expect(_largestStep(coming), lessThan(12));
      });
    }

    testWidgets('change places at a glide', (tester) async {
      Widget of(List<String> names) => MotionColumn(
        children: [for (final name in names) _box(name, height: 40)],
      );
      double top(String name) =>
          tester.getTopLeft(find.byKey(ValueKey(name))).dy;
      await _show(tester, of(['a', 'b', 'c']));
      await _show(tester, of(['c', 'a', 'b']));
      final course = await _follow(tester, () => top('c'), frames: 90);
      expect((course.first, course.last), (80, 0));
      expect(_largestStep(course), lessThan(16));
      expect((top('a'), top('b')), (40, 80));
    });

    testWidgets('go to the next line at a glide', (tester) async {
      Widget of(double width) => MotionWrap(
        spacing: 0,
        runSpacing: 0,
        children: [
          _box('a', width: width),
          _box('b'),
        ],
      );
      Offset second() => tester.getTopLeft(find.byKey(const ValueKey('b')));
      await _show(tester, of(50), width: 120);
      expect(second(), const Offset(50, 0));
      await _show(tester, of(100), width: 120);
      final course = await _follow(tester, () => second().dy);
      expect((course.first, course.last), (0, 20));
      expect(_largestStep(course), lessThan(6));
      expect(second(), const Offset(0, 20));
    });
  });

  group('a rolling number', () {
    testWidgets('stands on the line of the text beside it', (tester) async {
      await _show(
        tester,
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: const [
            RollingNumber('128', style: TextStyle(fontSize: 34)),
            Text('篇', style: _style),
          ],
        ),
      );
      double lineOf(Finder text) {
        final box = tester.renderObject<RenderBox>(text);
        return tester.getTopLeft(text).dy +
            box.getDryBaseline(box.constraints, TextBaseline.alphabetic)!;
      }

      expect(
        lineOf(find.byType(RollingNumber)),
        moreOrLessEquals(lineOf(find.text('篇')), epsilon: 0.6),
      );
    });

    testWidgets('stands on the line of words that take a taller font', (
      tester,
    ) async {
      final fonts = p.join(
        Platform.environment['FLUTTER_ROOT']!,
        'bin/cache/artifacts/material_fonts',
      );
      await tester.runAsync(() async {
        for (final (family, file) in [
          ('Digits', 'roboto-regular.ttf'),
          ('Words', 'materialicons-regular.otf'),
        ]) {
          final data = File(p.join(fonts, file)).readAsBytesSync();
          await (FontLoader(
            family,
          )..addFont(Future.value(ByteData.sublistView(data)))).load();
        }
      });
      // An icon stands for a letter that the font of the digits lacks.
      const word = '\ue145\ue145';
      const style = TextStyle(
        fontFamily: 'Digits',
        fontFamilyFallback: ['Words'],
        fontSize: 40,
      );
      await _show(tester, const RollingText('${word}12', style: style));
      double lineOf(Finder text) {
        final box = tester.renderObject<RenderBox>(text);
        return tester.getTopLeft(text).dy +
            box.getDryBaseline(box.constraints, TextBaseline.alphabetic)!;
      }

      final words = find.text(word);
      final number = find.byType(RollingNumber);
      expect(
        tester.getSize(words).height,
        isNot(moreOrLessEquals(tester.getSize(number).height, epsilon: 2)),
        reason: 'the fonts differ',
      );
      expect(lineOf(number), moreOrLessEquals(lineOf(words), epsilon: 0.6));
    });

    testWidgets('makes room for one more place bit by bit', (tester) async {
      await _show(tester, const RollingNumber('99', style: _style));
      double width() => tester.getSize(find.byType(RollingNumber)).width;
      final context = tester.element(find.byType(RollingNumber));
      expect(width(), RollingNumber.widthOf(context, 2, _style));
      await _show(tester, const RollingNumber('100', style: _style));
      final course = await _follow(tester, width);
      expect(course.first, RollingNumber.widthOf(context, 2, _style));
      expect(course.last, RollingNumber.widthOf(context, 3, _style));
      expect(_largestStep(course), lessThan(6));
    });

    testWidgets('leaves the words around it alone, however fast it runs', (
      tester,
    ) async {
      final words = find.text('正在复制 ');
      double shown() => tester
          .widget<FadeTransition>(
            find.ancestor(of: words, matching: find.byType(FadeTransition)),
          )
          .opacity
          .value;
      for (var done = 1; done < 40; done++) {
        await _show(tester, RollingText('正在复制 $done / 400', style: _style));
        await tester.pump(_frame);
        expect(shown(), 1);
      }
    });

    testWidgets('has the longest words cut short where a line has no room', (
      tester,
    ) async {
      Future<double> widthIn(double room) async {
        await _show(
          tester,
          const RollingText('还有 12 篇等待后端接入后索引', style: _style),
          width: room,
        );
        return tester.getSize(find.text(' 篇等待后端接入后索引')).width;
      }

      final whole = await widthIn(700);
      expect(await widthIn(200), lessThan(whole));
      expect(tester.takeException(), isNull);
      expect(tester.getSize(find.text('还有 ')).width, greaterThan(40));
    });
  });

  testWidgets('a glyph that becomes another fades over to it', (tester) async {
    double shownOf(Glyph glyph) => tester
        .widget<FadeTransition>(
          find
              .ancestor(
                of: find.byWidgetPredicate(
                  (widget) => widget is GlyphIcon && widget.glyph == glyph,
                ),
                matching: find.byType(FadeTransition),
              )
              .first,
        )
        .opacity
        .value;
    Future<void> show(Glyph glyph) => _show(
      tester,
      IconTheme(
        data: const IconThemeData(size: 24, color: Color(0xFF000000)),
        child: ChangingGlyph(glyph),
      ),
    );
    await show(Glyphs.search);
    expect(shownOf(Glyphs.search), 1);
    await show(Glyphs.more);
    expect(shownOf(Glyphs.search), 1);
    expect(shownOf(Glyphs.more), 0);
    final course = await _follow(tester, () => shownOf(Glyphs.more));
    expect(_largestStep(course), lessThan(0.4));
    expect(course.last, 1);
    expect(find.byType(GlyphIcon), findsOneWidget);
  });

  testWidgets('a page that gets shorter than where it stands glides back', (
    tester,
  ) async {
    Widget of(double height) => SizedBox(
      width: 200,
      height: 300,
      child: ScrollConfiguration(
        behavior: const HiddenBarScrollBehavior(),
        child: PageScroll(
          padding: EdgeInsets.zero,
          child: _box('it', height: height),
        ),
      ),
    );
    await _show(tester, of(1000));
    await tester.drag(find.byType(PageScroll), const Offset(0, -600));
    await tester.pumpAndSettle();
    double top() => tester.getTopLeft(find.byKey(const ValueKey('it'))).dy;
    expect(top(), -600);
    await _show(tester, of(800));
    expect(top(), lessThan(-560), reason: 'not put back in one go');
    await tester.pumpAndSettle();
    expect(top(), -500);
  });
}
