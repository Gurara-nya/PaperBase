import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_math_fork/flutter_math.dart' as tex;
import 'package:paper_base/app/routes.dart';
import 'package:paper_base/data/backend.dart';
import 'package:paper_base/data/openai_service.dart';
import 'package:paper_base/data/settings.dart';
import 'package:paper_base/model/model.dart';
import 'package:paper_base/pages/reader/reader_chat.dart';
import 'package:paper_base/state/state.dart';
import 'package:paper_base/ui/ui.dart';
import 'package:paper_base/widgets/academic_markdown.dart';

import 'app.dart';
import 'support.dart';

class _Replies extends OpenAiService {
  var chunks = StreamController<String>();
  @override
  Stream<String> streamChat({
    required OpenAiEndpoint endpoint,
    required List<Map<String, String>> messages,
    AiThinkingLevel thinkingLevel = AiThinkingLevel.auto,
    bool fastNoReasoning = false,
  }) => chunks.stream;
}

const _id = 'p-granularity';

Future<void> _start(TestApp app, bool single) async {
  final state = app.state;
  if (single) {
    final context = app.tester.element(find.byType(Scaffold).first);
    unawaited(
      pushPage<void>(
        context,
        Scaffold(
          title: '阅读问答',
          body: Builder(
            builder: (context) => Padding(
              padding: EdgeInsets.only(top: context.contentTopPadding),
              child: ReaderChat(paper: state.library.papers[_id]!),
            ),
          ),
        ),
      ),
    );
    await app.run(700);
    unawaited(
      state.read(chatProvider(_id).notifier).ask('How is recall measured?'),
    );
  } else {
    await app.go(AppTab.knowledge);
    unawaited(
      state
          .read(knowledgeQaProvider.notifier)
          .ask(
            'How is recall measured?',
            precomputedSearch: SearchResult(
              query: const SearchQuery(text: 'recall'),
              hits: [
                for (final item in state.read(knowledgeProvider).items.take(4))
                  SearchHit(item: item, score: 1),
              ],
            ),
          ),
    );
  }
  await app.run(780);
}

Future<void> _frames(WidgetTester tester, [int count = 60]) async {
  for (int i = 0; i < count; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

ScrollableState _timeline(WidgetTester tester) {
  final context = tester.element(find.byType(AcademicMarkdown).last);
  return Scrollable.of(context, axis: Axis.vertical);
}

Finder _button(String name) => find
    .byWidgetPredicate(
      (w) =>
          w is Semantics &&
          (w.properties.label == name || w.properties.tooltip == name),
    )
    .hitTestable();

String _lines(int start, int end) => [
  for (int i = start; i < end; i++)
    'Reading section $i, check the reported result.',
].join('\n\n');

void main() {
  setUpAll(loadFonts);
  String? copied;
  setUp(() {
    copied = null;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String?;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
  });
  for (final single in [true, false]) {
    final kind = single ? 'paper' : 'knowledge';
    testWidgets(
      '$kind preserves an older reply while the next answer is growing',
      (tester) async {
        final ai = _Replies();
        final app = await TestApp.open(
          tester,
          size: const Size(800, 1060),
          platform: TargetPlatform.android,
          mockAi: ai,
        );
        addTearDown(app.close);
        await _start(app, single);
        ai.chunks.add(_lines(0, 48));
        unawaited(ai.chunks.close());
        await _frames(tester, 120);
        final view = _timeline(tester);
        final pos = view.position;
        await tester.sendEventToBinding(
          PointerScrollEvent(
            position: tester.getCenter(find.byWidget(view.widget)),
            scrollDelta: const Offset(0, -550),
          ),
        );
        await _frames(tester, 30);
        final mark = find
            .textContaining('Reading section 25,', findRichText: true)
            .first;
        final top = tester.getTopLeft(mark).dy;
        ai.chunks = StreamController<String>();
        if (single) {
          unawaited(
            app.state.read(chatProvider(_id).notifier).ask('A second question'),
          );
        } else {
          unawaited(
            app.state
                .read(knowledgeQaProvider.notifier)
                .ask(
                  'A second question',
                  precomputedSearch: SearchResult(
                    query: const SearchQuery(text: 'second'),
                    hits: [
                      for (final item
                          in app.state.read(knowledgeProvider).items.take(3))
                        SearchHit(item: item, score: 1),
                    ],
                  ),
                ),
          );
        }
        await _frames(tester, 60);
        ai.chunks.add('Second answer\n\n${_lines(48, 70)}');
        await _frames(tester, 80);
        expect(
          tester.getTopLeft(mark).dy,
          closeTo(top, 1),
          reason: 'new turn moved the old answer',
        );
        if (!single) {
          await app.go(AppTab.notes);
          ai.chunks.add('\n\nWaiting for another reply.');
          await _frames(tester, 25);
          await app.go(AppTab.knowledge);
          expect(tester.getTopLeft(mark).dy, closeTo(top, 1));
        }
        await app.tap('滚动到底部', 1600);
        expect(pos.extentAfter, lessThan(1.0));
        ai.chunks.add('\n\nFinal remark.');
        unawaited(ai.chunks.close());
        await _frames(tester, 100);
        expect(pos.extentAfter, lessThan(1.0));
        expect(
          find
              .textContaining('Final remark.', findRichText: true)
              .hitTestable(),
          findsWidgets,
        );
      },
    );
    testWidgets(
      '$kind resumes only at the true end and cancels a pending return on user input',
      (tester) async {
        final ai = _Replies();
        final app = await TestApp.open(
          tester,
          size: const Size(390, 844),
          platform: TargetPlatform.android,
          mockAi: ai,
        );
        addTearDown(app.close);
        await _start(app, single);
        ai.chunks.add(_lines(0, 25));
        await _frames(tester, 110);
        final scroll = _timeline(tester);
        final position = scroll.position;
        final center = tester.getCenter(find.byWidget(scroll.widget));
        Future<void> wheel(double delta) async {
          await tester.sendEventToBinding(
            PointerScrollEvent(position: center, scrollDelta: Offset(0, delta)),
          );
          await _frames(tester, 5);
        }

        expect(position.extentAfter, lessThan(1));
        await wheel(-1000);
        await _frames(tester, 35);
        await tester.tap(_button('滚动到底部'));
        await _frames(tester, 5);
        await wheel(-150);
        final paused = position.pixels;
        ai.chunks.add('\n\n${_lines(25, 31)}');
        await _frames(tester, 95);
        expect(
          position.pixels,
          closeTo(paused, 1),
          reason: 'a wheel movement cancels the button animation',
        );
        await wheel(position.extentAfter - 5);
        final almost = position.pixels;
        ai.chunks.add('\n\nStill more paragraphs.');
        await _frames(tester, 90);
        expect(
          position.pixels,
          closeTo(almost, 1),
          reason: 'near the bottom is not at the bottom',
        );
        await wheel(10000);
        for (int idx = 0; idx < 12; idx++) {
          ai.chunks.add('\n\nMore text $idx');
          await _frames(tester, 3);
        }
        await _frames(tester, 100);
        expect(
          position.extentAfter,
          lessThan(1),
          reason: 'manual return resumes automatic scrolling while streaming',
        );
        unawaited(ai.chunks.close());
        await _frames(tester, 90);
        expect(position.extentAfter, lessThan(1));
      },
    );
    testWidgets(
      '$kind follows new paragraphs until a reader scrolls up, then holds position',
      (tester) async {
        final ai = _Replies();
        final app = await TestApp.open(
          tester,
          size: const Size(750, 720),
          mockAi: ai,
        );
        addTearDown(app.close);
        await _start(app, single);
        ai.chunks.add(_lines(0, 38));
        await _frames(tester, 115);
        final state = _timeline(tester);
        final pos = state.position;
        double remaining() => pos.axisDirection == AxisDirection.up
            ? pos.extentBefore
            : pos.extentAfter;
        expect(pos.maxScrollExtent, greaterThan(380));
        expect(
          remaining(),
          lessThan(1.0),
          reason: 'the latest text should be visible initially',
        );
        await tester.timedDragFrom(
          tester.getCenter(find.byWidget(state.widget)),
          const Offset(0, 242),
          const Duration(milliseconds: 600),
        );
        await _frames(tester);
        expect(remaining(), greaterThan(120));
        final anchor = find
            .textContaining('Reading section 28', findRichText: true)
            .last;
        final top = tester.getTopLeft(anchor).dy;
        ai.chunks.add('\n\n${_lines(38, 52)}');
        await _frames(tester, 85);
        expect(
          tester.getTopLeft(anchor).dy,
          closeTo(top, 1.0),
          reason: 'reading a previous paragraph must not be interrupted by more tokens',
        );
        expect(_button('滚动到底部'), findsOneWidget);
        await tester.tap(_button('滚动到底部'));
        await _frames(tester, 100);
        expect(remaining(), lessThan(1.0));
        ai.chunks.add('\n\n${_lines(52, 61)}');
        await _frames(tester, 95);
        expect(
          remaining(),
          lessThan(1.0),
          reason: 'a deliberate return to the bottom resumes following',
        );
        final center = tester.getCenter(find.byWidget(state.widget));
        await tester.sendEventToBinding(
          PointerScrollEvent(
            position: center,
            scrollDelta: const Offset(0, -54),
          ),
        );
        await _frames(tester, 20);
        expect(remaining(), greaterThan(10));
        final finalTop = tester.getTopLeft(anchor).dy;
        ai.chunks.add('\n\n${_lines(61, 65)}');
        unawaited(ai.chunks.close());
        await _frames(tester, 100);
        expect(
          tester.getTopLeft(anchor).dy,
          closeTo(finalTop, 1),
          reason: 'wheel scrolling pauses follow through completion and source layout',
        );
        expect(_button('滚动到底部'), findsOneWidget);
        await tester.sendEventToBinding(
          PointerScrollEvent(
            position: center,
            scrollDelta: const Offset(0, 9000),
          ),
        );
        await _frames(tester, 45);
        expect(_button('滚动到底部'), findsNothing);
      },
    );

    testWidgets(
      '$kind supports copying only a dragged phrase during generation',
      (tester) async {
        final ai = _Replies();
        final app = await TestApp.open(tester, size: TestApp.wide, mockAi: ai);
        addTearDown(app.close);
        await _start(app, single);
        ai.chunks.add('Before **selected words** after\n\nUnrelated response.');
        await _frames(tester, 85);
        final finder = find
            .descendant(
              of: find.byType(AcademicMarkdown),
              matching: find.byWidgetPredicate(
                (w) =>
                    w is RichText && w.text.toPlainText().startsWith('Before '),
              ),
            )
            .first;
        final para = tester.renderObject<RenderParagraph>(finder);
        final rect = para
            .getBoxesForSelection(
              const TextSelection(baseOffset: 7, extentOffset: 21),
            )
            .first
            .toRect();
        final start = para.localToGlobal(
          rect.centerLeft + const Offset(0.5, 0),
        );
        final end = para.localToGlobal(rect.centerRight - const Offset(0.5, 0));
        final mouse = await tester.startGesture(
          start,
          kind: PointerDeviceKind.mouse,
        );
        await mouse.moveTo(Offset.lerp(start, end, 0.4)!);
        await tester.pump();
        await mouse.moveTo(end);
        await mouse.up();
        await _frames(tester, 10);
        ai.chunks.add(' More generated text.');
        await _frames(tester, 15);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pump();
        expect(copied, 'selected words');
        unawaited(ai.chunks.close());
        await _frames(tester, 10);
      },
    );
  }

  testWidgets(
    'long press on a finished paper reply selects one word, with no competing message menu',
    (tester) async {
      final ai = _Replies();
      final app = await TestApp.open(
        tester,
        size: TestApp.phone,
        platform: TargetPlatform.android,
        mockAi: ai,
      );
      addTearDown(app.close);
      await _start(app, true);
      ai.chunks.add('First **selected** after');
      unawaited(ai.chunks.close());
      await _frames(tester, 95);
      final para = tester.renderObject<RenderParagraph>(
        find
            .descendant(
              of: find.byType(AcademicMarkdown),
              matching: find.byWidgetPredicate(
                (w) =>
                    w is RichText && w.text.toPlainText().startsWith('First '),
              ),
            )
            .first,
      );
      final word = para
          .getBoxesForSelection(
            const TextSelection(baseOffset: 6, extentOffset: 14),
          )
          .first
          .toRect();
      await tester.longPressAt(para.localToGlobal(word.center));
      await _frames(tester, 40);
      expect(find.text('删除这条问答').hitTestable(), findsNothing);
      await app.tap('复制');
      expect(copied?.trim(), 'selected');
    },
  );

  testWidgets(
    'math in a list, table and block is isolated from markdown, code and currencies',
    (tester) async {
      final app = await TestApp.open(tester, size: TestApp.wide);
      addTearDown(app.close);
      final context = tester.element(find.byType(Scaffold).first);
      const answer = r'''## Table
| Parameter | Formula |
|---|---|
| norm | $\left|x\right|^2$ |
| denominator | $\frac{1}{\sqrt{x^2 + y^2}}$ |

- **First** \(v^*=\frac{\sigma}{\mu}\)
- **Second** $b_i^2$

Costs $50 or $80, with `$raw$` and \$3.

```math
\int_0^1 t^2\,dt
```
\begin{align}
y &= x^2 + 3 \\
z &= \sqrt{x}
\end{align}
''';
      unawaited(
        pushPage<void>(
          context,
          const Scaffold(
            title: '公式',
            body: SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(16, 90, 16, 20),
              child: AcademicMarkdown(data: answer),
            ),
          ),
        ),
      );
      await _frames(tester);
      expect(find.byType(tex.Math), findsNWidgets(6));
      expect(
        tester
            .widgetList<tex.Math>(find.byType(tex.Math))
            .every((m) => m.parseError == null),
        isTrue,
      );
      expect(
        find.textContaining(r'Costs $50 or $80', findRichText: true),
        findsWidgets,
      );
      expect(find.textContaining(r'$raw$', findRichText: true), findsWidgets);
    },
  );

  testWidgets(
    'incomplete math stays readable and resolves once the closing token arrives',
    (tester) async {
      final ai = _Replies();
      final app = await TestApp.open(tester, size: TestApp.phone, mockAi: ai);
      addTearDown(app.close);
      await _start(app, true);
      ai.chunks.add(r'''Observed:
\[
x=\frac{1}{''');
      await _frames(tester);
      expect(find.byType(tex.Math), findsNothing);
      expect(
        find.textContaining('Observed:', findRichText: true),
        findsWidgets,
      );
      ai.chunks.add(r'''2}
\]
Next result [1]''');
      await _frames(tester);
      expect(find.byType(tex.Math), findsOneWidget);
      expect(tester.widget<tex.Math>(find.byType(tex.Math)).parseError, isNull);
      expect(
        find.textContaining('Next result', findRichText: true),
        findsWidgets,
      );
      unawaited(ai.chunks.close());
    },
  );

  testWidgets(
    'a long display pans without changing the answer position and opens its original source',
    (tester) async {
      final app = await TestApp.open(
        tester,
        size: const Size(340, 812),
        platform: TargetPlatform.android,
      );
      addTearDown(app.close);
      const expression =
          r'\frac{\sqrt{a^2+b^2}}{\sum_{i=1}^{n}x_i} + \int_{0}^{\infty} e^{-x}\,dx + \alpha + \beta + \gamma + \delta + \epsilon + \omega';
      final context = tester.element(find.byType(Scaffold).first);
      unawaited(
        pushPage<void>(
          context,
          const Scaffold(
            title: '公式',
            body: SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(18, 90, 18, 24),
              child: AcademicMarkdown(data: r'$$' + expression + r'$$'),
            ),
          ),
        ),
      );
      await _frames(tester);
      final math = find.byType(tex.Math);
      expect(tester.widget<tex.Math>(math).parseError, isNull);
      final horiz = Scrollable.of(
        tester.element(math),
        axis: Axis.horizontal,
      ).position;
      final vert = Scrollable.of(
        tester.element(math),
        axis: Axis.vertical,
      ).position;
      final before = vert.pixels;
      expect(horiz.maxScrollExtent, greaterThan(16));
      await tester.dragFrom(
        tester.getTopLeft(math) + const Offset(160, 8),
        const Offset(-95, 0),
      );
      await _frames(tester);
      expect(horiz.pixels, greaterThan(15));
      expect(vert.pixels, before);
      await app.tap('查看 LaTeX 源码');
      expect(find.text(expression), findsOneWidget);
      await app.tap('复制 LaTeX');
      expect(copied, expression);
      await app.tap('显示公式');
      expect(find.byType(tex.Math), findsOneWidget);
    },
  );

  testWidgets(
    'formula copies its exact source rather than currency, prose or the entire code block',
    (tester) async {
      final app = await TestApp.open(tester, size: TestApp.phone);
      addTearDown(app.close);
      final context = tester.element(find.byType(Scaffold).first);
      const text = r'''Price: $5.20, then $6.70.
Inline \(\alpha + x_{i}\) follows. [1]

$$\unsupportedXYZ{a}$$

```python
print("$not_math$")
```''';
      unawaited(
        pushPage<void>(
          context,
          const Scaffold(
            title: '表达式',
            body: SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(16, 90, 16, 24),
              child: AcademicMarkdown(data: text),
            ),
          ),
        ),
      );
      await _frames(tester);
      await tester.tap(find.byType(tex.Math).first);
      await _frames(tester, 25);
      expect(copied, r'\alpha + x_{i}');
      await app.tap('复制 LaTeX');
      expect(copied, r'\unsupportedXYZ{a}');
      await app.tap('复制');
      expect(copied, r'print("$not_math$")');
    },
  );

  testWidgets(
    'common math delimiters are typeset and source can be copied without a whole answer',
    (tester) async {
      final app = await TestApp.open(tester, size: TestApp.phone);
      addTearDown(app.close);
      final context = tester.element(find.byType(Scaffold).first);
      const answer = r'''A $x^2$ and \(y_i\) before [1].
\[
  \frac{\sqrt{1 + a^2}}{\sum_{k=1}^{n} k}
\]
A second display $$E=mc^2$$ follows.
```python
print("$x$")
```
''';
      unawaited(
        pushPage<void>(
          context,
          const Scaffold(
            title: '公式',
            body: SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(18, 90, 18, 24),
              child: AcademicMarkdown(data: answer),
            ),
          ),
        ),
      );
      await _frames(tester);
      expect(find.byType(tex.Math), findsNWidgets(4));
      expect(_button('复制 LaTeX'), findsWidgets);
      await tester.tap(_button('复制 LaTeX').first);
      await tester.pump();
      expect(copied, r'\frac{\sqrt{1 + a^2}}{\sum_{k=1}^{n} k}');
      expect(
        find.textContaining(r'print("$x$")', findRichText: true),
        findsWidgets,
      );
    },
  );

  testWidgets(
    'selecting across an equation copies TeX, paragraph breaks and no toolbar captions',
    (tester) async {
      final app = await TestApp.open(tester);
      addTearDown(app.close);
      final context = tester.element(find.byType(Scaffold).first);
      const text = r'''Before $x_i^2$ after.

\[\frac{1}{2}\]

Last paragraph.''';
      unawaited(
        pushPage<void>(
          context,
          const Scaffold(
            title: '复制公式和正文',
            body: Center(
              child: SizedBox(width: 360, child: AcademicMarkdown(data: text)),
            ),
          ),
        ),
      );
      await _frames(tester);
      final content = find.byType(AcademicMarkdown);
      final start = tester.getTopLeft(content) + const Offset(1, 9);
      final end = tester.getBottomRight(content) - const Offset(1, 6);
      final gesture = await tester.startGesture(
        start,
        kind: PointerDeviceKind.mouse,
      );
      await gesture.moveTo(Offset.lerp(start, end, 0.45)!);
      await tester.pump();
      await gesture.moveTo(end);
      await gesture.up();
      await _frames(tester, 8);
      await app.press(
        LogicalKeyboardKey.keyC,
        held: LogicalKeyboardKey.controlLeft,
        milliseconds: 80,
      );
      expect(copied, text);
    },
  );

  testWidgets(
    'a selected paragraph stays usable as the same response keeps growing',
    (tester) async {
      final ai = _Replies();
      final app = await TestApp.open(tester, mockAi: ai);
      addTearDown(app.close);
      await _start(app, true);
      ai.chunks.add('Read this paragraph now.');
      await _frames(tester);
      final target = find.textContaining('Read this', findRichText: true).first;
      final line = tester.getTopLeft(target) + const Offset(1, 10);
      final mouse = await tester.startGesture(
        line,
        kind: PointerDeviceKind.mouse,
      );
      await mouse.moveBy(const Offset(74, 0));
      await mouse.up();
      await _frames(tester, 8);
      ai.chunks.add('\n\nNext paragraph below.');
      await _frames(tester);
      await app.press(
        LogicalKeyboardKey.keyC,
        held: LogicalKeyboardKey.controlLeft,
        milliseconds: 50,
      );
      expect(copied, startsWith('Read'));
      expect(
        find.textContaining('Next paragraph', findRichText: true),
        findsWidgets,
      );
      unawaited(ai.chunks.close());
    },
  );

  testWidgets(
    'citations inside math and code examples are not mistaken for sources',
    (tester) async {
      const answer = r'''Compare [1] to the function $f[2]$.
\[
g[3] = \sqrt[4]{x}
\]
Example `arr[5]` vs. [6].
```py
print(a[7])
```
''';
      expect(extractCitedIndices(answer), {1, 6});
    },
  );

  testWidgets(
    'return to bottom does not cover the follow-up action on compact screens',
    (tester) async {
      final ai = _Replies();
      final app = await TestApp.open(
        tester,
        size: const Size(390, 840),
        platform: TargetPlatform.android,
        mockAi: ai,
      );
      addTearDown(app.close);
      await _start(app, false);
      ai.chunks.add(_lines(0, 24));
      await _frames(tester, 90);
      final pos = _timeline(tester).position;
      final follow = find.byKey(const ValueKey('follow-up'));
      final y = tester.getCenter(follow).dy;
      pos.jumpTo(pos.minScrollExtent);
      await _frames(tester, 55);
      expect(
        tester.getCenter(follow).dy,
        closeTo(y, 1),
        reason: 'keep follow-up and stop available while reading a long answer',
      );
      pos.jumpTo(pos.maxScrollExtent - 18);
      await _frames(tester, 50);
      expect(_button('滚动到底部'), findsOneWidget);
      final stop = find.descendant(of: follow, matching: find.text('停止'));
      expect(stop.hitTestable(), findsOneWidget);
      expect(
        tester.getRect(follow).overlaps(tester.getRect(_button('滚动到底部'))),
        isFalse,
      );
      await tester.tap(stop);
      await _frames(tester, 50);
      expect(app.state.read(knowledgeQaProvider).last.done, isTrue);
      expect(
        app.state.read(knowledgeQaProvider).last.answer,
        contains('Reading section 23'),
      );
      expect(ai.chunks.hasListener, isFalse);
      unawaited(ai.chunks.close());
    },
  );

  testWidgets(
    'math and code remain distinct for an escaped dollar, a dimension, nested expressions and lists',
    (tester) async {
      final app = await TestApp.open(
        tester,
        size: const Size(320, 760),
        platform: TargetPlatform.android,
        settings: const AppSettings(autoIndex: false, textScale: 1.4),
      );
      addTearDown(app.close);
      const data = r'''### 运算过程
1. $\dot m = \rho v A$
2. $\mathrm{kg}\,\mathrm{s}^{-1}$

3. Energy:
   \[
   E=\begin{cases}
   \frac{1}{2}m v^2 & v>0\\
   0 & v=0
   \end{cases}
   \]
4. The matrix:
\begin{bmatrix} \alpha & \beta \\ \gamma & \delta \end{bmatrix}

An escaped price \$15. Compare $x^2$.
```text
$$\sum_i x_i$$
```''';
      final context = tester.element(find.byType(Scaffold).first);
      unawaited(
        pushPage<void>(
          context,
          const Scaffold(
            title: '测试',
            body: SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(18, 90, 18, 24),
              child: AcademicMarkdown(data: data),
            ),
          ),
        ),
      );
      await _frames(tester);
      expect(find.byType(tex.Math), findsNWidgets(5));
      expect(
        tester
            .widgetList<tex.Math>(find.byType(tex.Math))
            .where((m) => m.parseError != null),
        isEmpty,
      );
      expect(
        find.textContaining(r'$$\sum_i x_i$$', findRichText: true),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'an interrupted tablet collapse and system reduced motion keep each tab reachable',
    (tester) async {
      final app = await TestApp.open(
        tester,
        size: const Size(1200, 850),
        platform: TargetPlatform.android,
      );
      addTearDown(app.close);
      app.forget();
      await app.tap('收起导航栏', 112);
      app.state
          .read(settingsProvider.notifier)
          .change((s) => s.copyWith(sidebarExpanded: true));
      await app.run(950);
      app.expectSmooth('quickly reversing the tablet rail');
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await app.tap('收起导航栏');
      await app.tap('工具');
      expect(app.state.read(navProvider), AppTab.tools);
      await app.tap('展开导航栏');
      expect(find.text('PaperBase').hitTestable(), findsWidgets);
    },
  );

  testWidgets(
    'tablet rotation and onscreen keyboard keep both answer and follow-up accessible',
    (tester) async {
      final ai = _Replies();
      final app = await TestApp.open(
        tester,
        size: const Size(1180, 800),
        platform: TargetPlatform.android,
        mockAi: ai,
        settings: const AppSettings(autoIndex: false, textScale: 1.30),
      );
      addTearDown(app.close);
      await _start(app, false);
      ai.chunks.add(_lines(0, 14));
      await _frames(tester, 105);
      final pos = _timeline(tester).position;
      for (final size in const [Size(800, 1180), Size(1180, 800)]) {
        tester.view.physicalSize = size;
        await _frames(tester, 100);
        final field = find.byKey(const ValueKey('follow-up'));
        await tester.tap(field);
        tester.view.viewInsets = const FakeViewPadding(bottom: 300);
        await _frames(tester, 80);
        expect(
          tester.getRect(field).bottom,
          lessThanOrEqualTo(size.height - 300),
        );
        ai.chunks.add('\n\nNew paragraph on this page.');
        await _frames(tester, 90);
        expect(pos.extentAfter, lessThan(1));
        tester.view.resetViewInsets();
        await _frames(tester, 75);
      }
      unawaited(ai.chunks.close());
    },
  );

  testWidgets(
    'linked source controls remain available when response and search results coexist',
    (tester) async {
      final ai = _Replies();
      final app = await TestApp.open(tester, size: TestApp.phone, mockAi: ai);
      addTearDown(app.close);
      await app.go(AppTab.knowledge);
      await tester.enterText(find.byType(EditableText).first, '段落粒度如何影响证据召回');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await _frames(tester, 80);
      ai.chunks.add('首段 [1]\n\n${_lines(0, 32)}\n\n结论 [1]');
      unawaited(ai.chunks.close());
      await _frames(tester, 130);
      final position = _timeline(tester).position;
      expect(position.extentAfter, lessThan(1));
      expect(
        find.textContaining('结论', findRichText: true).hitTestable(),
        findsWidgets,
      );
      await app.tap('已引用 1 条原文');
      expect(find.byType(AcademicCitationCard), findsOneWidget);
      await app.tap('滚动到底部');
      final result = find.textContaining('查看检索结果').hitTestable();
      await tester.tap(result);
      await _frames(tester, 60);
      expect(find.textContaining('段原文 ·'), findsWidgets);
    },
  );

  testWidgets(
    'tablet expands, collapses and keeps the same tab during a resize',
    (tester) async {
      final app = await TestApp.open(
        tester,
        size: const Size(1100, 852),
        platform: TargetPlatform.android,
      );
      addTearDown(app.close);
      await app.tap('笔记');
      app.forget();
      await app.tap('收起导航栏');
      app.expectSmooth('collapse touch navigation');
      await app.tap('展开导航栏');
      app.expectSmooth('expand touch navigation');
      await app.dragTo(760);
      app.expectSmooth('narrow tablet');
      expect(app.state.read(navProvider), AppTab.notes);
      expect(find.text('文库').hitTestable(), findsOneWidget);
      await app.dragTo(1100);
      app.expectSmooth('widen tablet');
    },
  );

  testWidgets(
    'tablet exposes sidebar navigation to screen readers even with an active page',
    (tester) async {
      final app = await TestApp.open(
        tester,
        size: const Size(1280, 800),
        platform: TargetPlatform.android,
      );
      addTearDown(app.close);
      expect(find.semantics.byLabel('文库'), findsOne);
      // The open page also has a heading with this label.
      final notes = find.semantics.byPredicate(
        (node) =>
            node.label == '笔记' &&
            node.getSemanticsData().hasAction(SemanticsAction.tap),
      );
      tester.semantics.tap(notes);
      await _frames(tester, 66);
      expect(app.state.read(navProvider), AppTab.notes);
      expect(
        notes.evaluate().single,
        isSemantics(isButton: true, isSelected: true, hasTapAction: true),
      );
      await app.tap('收起导航栏');
      tester.semantics.tap(find.semantics.byLabel('知识'));
      await _frames(tester, 66);
      expect(app.state.read(navProvider), AppTab.knowledge);
      tester.view.physicalSize = const Size(800, 1280);
      await _frames(tester, 70);
      expect(find.semantics.byLabel('文库'), findsOne);
      expect(notes.evaluate().single, isSemantics(isSelected: false));
    },
  );

  testWidgets(
    'knowledge viewport starts below the floating strip and stays aligned on wide tablets',
    (tester) async {
      final ai = _Replies();
      final app = await TestApp.open(
        tester,
        size: const Size(1440, 800),
        platform: TargetPlatform.android,
        mockAi: ai,
      );
      addTearDown(app.close);
      await _start(app, false);
      ai.chunks.add(_lines(0, 42));
      await _frames(tester, 114);
      final scroll = _timeline(tester);
      scroll.position.jumpTo(scroll.position.maxScrollExtent - 145);
      await _frames(tester);
      final strip = tester.getRect(find.text('检索').hitTestable().first);
      final viewport = tester.getRect(find.byWidget(scroll.widget));
      expect(
        viewport.top,
        greaterThanOrEqualTo(strip.bottom + 4),
        reason: 'Text and copy controls must not slide behind the segmented control',
      );
      final footer = tester.getRect(find.byKey(const ValueKey('follow-up')));
      final arrow = tester.getRect(_button('滚动到底部'));
      expect(
        arrow.right,
        inInclusiveRange(footer.right - 26, footer.right + 1),
      );
      expect(arrow.bottom, lessThan(footer.top));
      unawaited(ai.chunks.close());
    },
  );

  testWidgets(
    'tablet in portrait keeps readable labels, useful tap sizes and a visible selection',
    (tester) async {
      final app = await TestApp.open(
        tester,
        size: const Size(800, 1140),
        platform: TargetPlatform.android,
        settings: const AppSettings(autoIndex: false),
      );
      addTearDown(app.close);
      final library = find.text('文库').hitTestable();
      final knowledge = find.text('知识').hitTestable();
      expect(
        library,
        findsOneWidget,
        reason: 'icons alone make the rail difficult to scan',
      );
      expect(
        tester.getCenter(knowledge).dy - tester.getCenter(library).dy,
        greaterThanOrEqualTo(62),
      );
      expect(tester.getCenter(library).dx, inInclusiveRange(32, 76));
      await tester.tap(library);
      await _frames(tester);
      expect(app.state.read(navProvider), AppTab.library);
      expect(
        tester.getTopLeft(find.text('星标').hitTestable().first).dx,
        lessThan(245),
      );
    },
  );
}
