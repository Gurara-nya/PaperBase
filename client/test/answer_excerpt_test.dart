import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paper_base/app/routes.dart';
import 'package:paper_base/data/backend.dart';
import 'package:paper_base/data/openai_service.dart';
import 'package:paper_base/widgets/answer_excerpt_selection.dart';
import 'package:paper_base/model/model.dart';
import 'package:paper_base/pages/reader/reader_chat.dart';
import 'package:paper_base/pages/reader/reader_page.dart';
import 'package:paper_base/pages/notes/memo_page.dart';
import 'package:paper_base/widgets/blocks.dart';
import 'package:paper_base/widgets/plate.dart';
import 'package:flutter/services.dart';
import 'package:paper_base/state/state.dart';
import 'package:paper_base/ui/ui.dart';
import 'package:paper_base/widgets/academic_markdown.dart';

import 'app.dart';
import 'support.dart';

class _Replies extends OpenAiService {
  final chunks = StreamController<String>();
  @override
  Stream<String> streamChat({
    required OpenAiEndpoint endpoint,
    required List<Map<String, String>> messages,
    bool fastNoReasoning = false,
    AiThinkingLevel thinkingLevel = AiThinkingLevel.auto,
  }) => chunks.stream;
}

Future<(TestApp, _Replies)> _answer(
  WidgetTester tester,
  String text, {
  bool single = false,
  bool mobile = false,
}) async {
  final ai = _Replies();
  final app = await TestApp.open(
    tester,
    size: mobile ? const Size(390, 844) : TestApp.wide,
    platform: mobile ? TargetPlatform.android : TargetPlatform.windows,
    mockAi: ai,
  );
  addTearDown(app.close);
  final state = app.state;
  if (single) {
    const id = 'p-granularity';
    final ctx = tester.element(find.byType(Scaffold).first);
    unawaited(
      pushPage<void>(
        ctx,
        Scaffold(
          title: '单篇问答',
          body: Builder(
            builder: (ctx) => Padding(
              padding: EdgeInsets.only(top: ctx.contentTopPadding),
              child: ReaderChat(paper: state.library.papers[id]!),
            ),
          ),
        ),
      ),
    );
    await app.run(750);
    unawaited(
      state.read(chatProvider(id).notifier).ask('How is recall measured?'),
    );
  } else {
    await app.go(AppTab.knowledge);
    unawaited(
      state
          .read(knowledgeQaProvider.notifier)
          .ask(
            '如何评估检索结果？',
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
  await app.run(800);
  ai.chunks.add(text);
  await app.run(1250);
  return (app, ai);
}

RenderParagraph _line(WidgetTester t, String prefix, {int index = 0}) =>
    t.renderObject<RenderParagraph>(
      find
          .descendant(
            of: find.byType(AcademicMarkdown),
            matching: find.byWidgetPredicate(
              (w) => w is RichText && w.text.toPlainText().startsWith(prefix),
            ),
          )
          .at(index),
    );

Future<void> _pick(
  TestApp app,
  RenderParagraph p,
  String phrase, {
  bool touch = false,
  int? start,
}) async {
  final offset = start ?? p.text.toPlainText().indexOf(phrase);
  final boxes = p.getBoxesForSelection(
    TextSelection(baseOffset: offset, extentOffset: offset + phrase.length),
  );
  final box = boxes.first.toRect();
  final t = app.tester;
  if (touch) {
    await t.longPressAt(p.localToGlobal(box.center));
  } else {
    final from = p.localToGlobal(box.centerLeft + const Offset(.6, 0));
    final to = p.localToGlobal(
      boxes.last.toRect().centerRight - const Offset(.6, 0),
    );
    final mouse = await t.startGesture(from, kind: PointerDeviceKind.mouse);
    await mouse.moveTo(Offset.lerp(from, to, .6)!);
    await t.pump();
    await mouse.moveTo(to);
    await mouse.up();
  }
  await app.run(700);
}

void main() {
  setUpAll(loadFonts);
  testWidgets(
    'a value in a cited comparison table carries only its own dedicated source cell',
    (tester) async {
      final (app, ai) = await _answer(
        tester,
        '| Method | Recall | Source |\n|---|---|---|\n| Paper | 0.62 | [1] |\n| Paragraph | 0.80 | [2] |',
      );
      final turn = app.state.read(knowledgeQaProvider).single;
      await _pick(app, _line(tester, 'Paragraph'), 'Paragraph');
      final clip = tester
          .widget<AnswerSelection>(find.byType(AnswerSelection))
          .capture
          .read()!;
      final note = clip.appendTo(Memo.empty('test'));
      expect(note.body, 'Paragraph[1]');
      expect(note.sources.single.quote, turn.citationMap[2]!.passage.quote);
      unawaited(ai.chunks.close());
    },
  );
  testWidgets(
    'the single-paper fallback follows a fenced example on its own line',
    (tester) async {
      final (app, ai) = await _answer(
        tester,
        '```python\narr[1]\n```',
        single: true,
      );
      unawaited(ai.chunks.close());
      await app.run(880);
      await _pick(app, _line(tester, 'arr[1]'), 'arr[1]');
      await app.tap('添加到笔记');
      await app.tap('新建笔记');
      final note = app.state.read(notebookProvider).sorted.single;
      expect(note.body, contains('arr[1]\n```\n\n[1]'));
      expect(memoReferences(note.body).length, 1);
    },
  );
  testWidgets(
    'one uncited paper keeps its identity without claiming a passage',
    (tester) async {
      final (app, ai) = await _answer(
        tester,
        'This thought has no marker.',
        single: true,
      );
      unawaited(ai.chunks.close());
      await app.run(640);
      await _pick(app, _line(tester, 'This thought'), 'thought');
      await app.tap('添加到笔记');
      expect(find.text('1 篇文献').hitTestable(), findsOneWidget);
      await app.tap('新建笔记');
      final note = app.state.read(notebookProvider).sorted.single;
      expect(note.body, 'thought[1]');
      expect(note.sources.single.paperId, 'p-granularity');
      expect(note.sources.single.page, isNull);
      expect(note.sources.single.quote, isEmpty);
    },
  );
  testWidgets(
    'selection handles lists and later matches after inline formula widgets',
    (tester) async {
      final (app, ai) = await _answer(tester, r'''- The repeated term [1].
- Here $x_i$ the repeated term [2].''');
      final turn = app.state.read(knowledgeQaProvider).single;
      await _pick(app, _line(tester, 'Here '), 'repeated term');
      final clip = tester
          .widget<AnswerSelection>(find.byType(AnswerSelection))
          .capture
          .read()!;
      expect(clip.appendTo(Memo.empty('test')).body, 'repeated term[1]');
      expect(clip.sources.single.quote, turn.citationMap[2]!.passage.quote);
      unawaited(ai.chunks.close());
    },
  );

  testWidgets('table cells keep their own evidence and ignore the row above', (
    tester,
  ) async {
    final (app, ai) = await _answer(
      tester,
      '| Key | Source |\n|---|---|\n| A | First line [1] |\n| B | Second line [2] |',
    );
    final turn = app.state.read(knowledgeQaProvider).single;
    await _pick(app, _line(tester, 'Second line'), 'line');
    final clip = tester
        .widget<AnswerSelection>(find.byType(AnswerSelection))
        .capture
        .read()!;
    expect(clip.appendTo(Memo.empty('test')).body, 'line[1]');
    expect(clip.sources.single.quote, turn.citationMap[2]!.passage.quote);
    unawaited(ai.chunks.close());
  });
  testWidgets(
    'reads the latest note again before append and keeps the resolved source number',
    (tester) async {
      final (app, ai) = await _answer(tester, 'A helpful observation [1].');
      final link = app.state.read(knowledgeQaProvider).single.citationMap[1]!;
      final book = app.state.read(notebookProvider.notifier);
      final old = Memo.empty('saved').copyWith(
        title: '已有笔记',
        body: 'A',
        sources: [
          MemoSource.passage(link.passage, link.paper).copyWith(number: 8),
        ],
      );
      book.put(old);
      await _pick(app, _line(tester, 'A helpful'), 'observation');
      await app.tap('添加到笔记');
      book.put(old.copyWith(body: 'B [8]'));
      await app.run(100);
      await app.tap('已有笔记');
      final saved = app.state.read(memoProvider('saved'))!;
      expect(saved.body, 'B [8]\n\nobservation[8]');
      expect(saved.sources, hasLength(1));
      unawaited(ai.chunks.close());
    },
  );
  testWidgets(
    'desktop right click keeps the excerpt action, and opens a sheet with no competing menu',
    (tester) async {
      final (app, ai) = await _answer(
        tester,
        'A complete sentence [1].',
        single: true,
      );
      unawaited(ai.chunks.close());
      await app.run(670);
      final p = _line(tester, 'A complete');
      await _pick(app, p, 'complete');
      final box = p
          .getBoxesForSelection(
            const TextSelection(baseOffset: 2, extentOffset: 10),
          )
          .first
          .toRect();
      await tester.tapAt(
        p.localToGlobal(box.center),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await app.run(580);
      expect(find.text('添加到笔记').hitTestable(), findsOneWidget);
      expect(find.text('删除这条问答').hitTestable(), findsNothing);
      await app.tap('添加到笔记');
      expect(find.text('新建笔记').hitTestable(), findsOneWidget);
    },
  );
  testWidgets(
    'the mouse selection bar hugs its two actions and copy sends just the selection',
    (tester) async {
      String? copied;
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
      final (app, ai) = await _answer(tester, 'One selected phrase here. [1]');
      await _pick(app, _line(tester, 'One selected'), 'selected phrase');
      final toolbar = find
          .ancestor(
            of: find.text('添加到笔记').hitTestable(),
            matching: find.byType(Plate),
          )
          .first;
      final rect = tester.getRect(toolbar);
      expect(rect.width, inInclusiveRange(100, 250));
      expect(rect.height, inInclusiveRange(32, 64));
      final button = find
          .descendant(of: toolbar, matching: find.text('复制'))
          .hitTestable();
      await tester.tap(button);
      await app.run(460);
      expect(copied, 'selected phrase');
      expect(app.state.read(notebookProvider).notes, isEmpty);
      expect(find.text('添加到笔记'), findsNothing);
      unawaited(ai.chunks.close());
    },
  );
  testWidgets(
    'cross-paragraph excerpt preserves equations and remaps only real source badges',
    (tester) async {
      final (app, ai) = await _answer(tester, r'''Alpha $X[1]$ value [2, 1].

\[x^2+1\]

Last `v[1]` text [2].''');
      unawaited(ai.chunks.close());
      await app.run(700);
      final turn = app.state.read(knowledgeQaProvider).single;
      final p = _line(tester, 'Alpha');
      final end = _line(tester, 'Last');
      final from = p.localToGlobal(const Offset(1, 11));
      final to = end.localToGlobal(Offset(end.size.width - 2, 14));
      final gesture = await tester.startGesture(
        from,
        kind: PointerDeviceKind.mouse,
      );
      await gesture.moveTo(Offset.lerp(from, to, .6)!);
      await tester.pump();
      await gesture.moveTo(to);
      await gesture.up();
      await app.run(480);
      await app.tap('添加到笔记');
      await app.tap('新建笔记');
      final memo = app.state.read(notebookProvider).sorted.single;
      expect(memo.body, r'''Alpha $X[1]$ value [1][2].

\[x^2+1\]

Last `v[1]` text [1].''');
      expect(memo.sources, hasLength(2));
      expect(memo.sources.first.quote, turn.citationMap[2]!.passage.quote);
      final link = find
          .descendant(
            of: find.byType(MemoPage),
            matching: find.text('[1 · 第 ${memo.sources.first.page} 页]'),
          )
          .hitTestable()
          .first;
      await tester.tap(link);
      await app.run(650);
      final reader = tester.widget<ReaderPage>(find.byType(ReaderPage));
      expect(reader.paperId, memo.sources.first.paperId);
      expect(reader.passage!.page, memo.sources.first.page);
      expect(reader.passage!.quote, memo.sources.first.quote);
      expect(reader.passage!.at, memo.sources.first.at);
    },
  );
  testWidgets(
    'uncited global answer does not pull in uncited retrieved papers',
    (tester) async {
      final (app, ai) = await _answer(tester, 'No evidence is cited here.');
      await _pick(app, _line(tester, 'No evidence'), 'evidence');
      await app.tap('添加到笔记');
      expect(find.text('仅文字'), findsOneWidget);
      await app.tap('新建笔记');
      final memo = app.state.read(notebookProvider).sorted.single;
      expect(memo.body, 'evidence');
      expect(memo.sources, isEmpty);
      unawaited(ai.chunks.close());
    },
  );
  testWidgets('answer and note align with the same card geometry on a phone', (
    tester,
  ) async {
    final (app, ai) = await _answer(
      tester,
      'Reading the result [1].',
      mobile: true,
    );
    unawaited(ai.chunks.close());
    await app.run(700);
    final answer = find
        .ancestor(
          of: find.byType(AcademicMarkdown),
          matching: find.byType(Block),
        )
        .first;
    final card = tester.widget<Block>(answer);
    final foot = find.byKey(const ValueKey('follow-up'));
    expect(tester.getRect(answer).left, closeTo(tester.getRect(foot).left, 1));
    expect(
      tester.getRect(answer).right,
      closeTo(tester.getRect(foot).right, 1),
    );
    expect(card.padding, const EdgeInsets.all(16));
    expect(card.radius, 20);
    await _pick(app, _line(tester, 'Reading'), 'result', touch: true);
    await app.tap('添加到笔记');
    await app.tap('新建笔记');
    final preview = tester.widget<Block>(
      find
          .ancestor(
            of: find.descendant(
              of: find.byType(MemoPage),
              matching: find.byType(AcademicMarkdown),
            ),
            matching: find.byType(Block),
          )
          .first,
    );
    expect(preview.padding, card.padding);
    expect(preview.radius, card.radius);
  });
  testWidgets(
    'narrow phone supports large text, source detail and finding a destination with the keyboard visible',
    (tester) async {
      final (app, ai) = await _answer(
        tester,
        'Before target after. [1]',
        mobile: true,
      );
      unawaited(ai.chunks.close());
      for (final i in List.generate(8, (i) => i)) {
        app.state
            .read(notebookProvider.notifier)
            .put(Memo.empty('n$i').copyWith(title: '目标 $i', body: '读后感'));
      }
      app.state
          .read(settingsProvider.notifier)
          .change((s) => s.copyWith(textScale: 1.35));
      tester.view.physicalSize = const Size(320, 730);
      await app.run(930);
      await _pick(app, _line(tester, 'Before'), 'target', touch: true);
      await app.tap('添加到笔记');
      await app.tap('1 篇文献 · 1 段原文');
      await app.tap('1 篇文献 · 1 段原文');
      final search = find.byType(EditableText).last;
      await tester.enterText(search, '目标 6');
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await app.run(700);
      final result = find.text('目标 6').last;
      await tester.ensureVisible(result);
      await app.run(600);
      await tester.tap(result);
      tester.view.resetViewInsets();
      await app.run(800);
      expect(app.state.read(memoProvider('n6'))!.body, contains('target'));
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'dragging the second repeated phrase takes its own citation even without a badge',
    (tester) async {
      final (app, ai) = await _answer(
        tester,
        'Same words. [1] Same **words**. [2]',
      );
      final turn = app.state.read(knowledgeQaProvider).single;
      final p = _line(tester, 'Same words');
      await _pick(
        app,
        p,
        'Same words',
        start: p.text.toPlainText().lastIndexOf('Same words'),
      );
      void checkSelection() {
        final clip = tester
            .widget<AnswerSelection>(find.byType(AnswerSelection))
            .capture
            .read();
        expect(clip?.appendTo(Memo.empty('temp')).body, 'Same words[1]');
        expect(find.text('添加到笔记').hitTestable(), findsOneWidget);
      }

      checkSelection();
      ai.chunks.add('\n\nNext sentence [3].');
      await app.run(350);
      checkSelection();
      expect(find.text('添加到笔记').hitTestable(), findsOneWidget);
      await app.tap('添加到笔记');
      expect(find.text('新建笔记').hitTestable(), findsOneWidget);
      await app.tap('新建笔记');
      final memo = app.state.read(notebookProvider).sorted.single;
      expect(memo.body, 'Same words[1]');
      expect(
        memo.sources.single.toJson(),
        MemoSource.passage(
          turn.citationMap[2]!.passage,
          turn.citationMap[2]!.paper,
        ).copyWith(number: 1).toJson(),
      );
      expect(memo.title, turn.question);
      expect(app.state.read(notebookProvider).pending, contains(memo.id));
      unawaited(ai.chunks.close());
    },
  );
  testWidgets(
    'phone long press in a single paper offers copy and add, supports cancellation and append',
    (tester) async {
      final (app, ai) = await _answer(
        tester,
        'First **selected** after [1].',
        single: true,
        mobile: true,
      );
      unawaited(ai.chunks.close());
      await app.run(800);
      final source = app.state
          .read(chatProvider('p-granularity'))
          .single
          .passages
          .first;
      final book = app.state.read(notebookProvider.notifier);
      final old = Memo.empty('old')
          .copyWith(title: '复读清单', body: '原记录 [1]', pinned: true);
      book.put(old);
      await _pick(
        app,
        _line(tester, 'First selected'),
        'selected',
        touch: true,
      );
      expect(find.text('复制').hitTestable(), findsOneWidget);
      expect(find.text('添加到笔记').hitTestable(), findsOneWidget);
      await app.tap('添加到笔记');
      await tester.binding.handlePopRoute();
      await app.run(750);
      expect(app.state.read(memoProvider('old'))!.body, old.body);
      await _pick(
        app,
        _line(tester, 'First selected'),
        'selected',
        touch: true,
      );
      await app.tap('添加到笔记');
      await app.tap('复读清单');
      final memo = app.state.read(memoProvider('old'))!;
      expect(memo.pinned, isTrue);
      expect(memo.body, '原记录 [1]\n\nselected[2]');
      expect(memo.sources.single.quote, source.quote);
      expect(memo.sources.single.page, source.page);
      expect(memo.sources.single.at, source.at);
      expect(memo.sources.single.paperId, source.paperId);
    },
  );
}
