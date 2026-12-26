import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paper_base/data/openai_service.dart';
import 'package:paper_base/data/settings.dart';
import 'package:paper_base/model/model.dart';
import 'package:paper_base/pages/library/compare_page.dart';
import 'package:paper_base/pages/library/paper_tile.dart';
import 'package:paper_base/pages/notes/memo_actions.dart';
import 'package:paper_base/pages/notes/memo_page.dart';
import 'package:paper_base/pages/notes/notes_page.dart';
import 'package:paper_base/pages/paper/paper_page.dart';
import 'package:paper_base/pages/reader/reader_page.dart';
import 'package:paper_base/pages/reader/reader_bar.dart';
import 'package:paper_base/pages/reader/reader_view.dart';
import 'package:paper_base/state/state.dart';
import 'package:paper_base/ui/ui.dart' show AppGlyphs;

import 'app.dart';
import 'support.dart';

class _NoteAi extends OpenAiService {
  final replies = <StreamController<String>>[];
  final prompts = <String>[];

  @override
  Stream<String> streamChat({
    required OpenAiEndpoint endpoint,
    required List<Map<String, String>> messages,
    bool fastNoReasoning = false,
    AiThinkingLevel thinkingLevel = AiThinkingLevel.auto,
  }) {
    prompts.add(messages.last['content']!);
    final controller = StreamController<String>();
    replies.add(controller);
    return controller.stream;
  }

  void answer(String s) {
    replies.last.add(s);
    unawaited(replies.last.close());
  }
}

void main() {
  setUpAll(loadFonts);
  const ctrl = LogicalKeyboardKey.controlLeft;
  final body = find.byKey(const ValueKey('memo-body'));
  final title = find.byKey(const ValueKey('memo-title'));

  testWidgets(
    'pick multiple highlights for a note and append a different citation',
    (tester) async {
      final app = await TestApp.open(
        tester,
        size: const Size(390, 844),
        platform: TargetPlatform.android,
      );
      final book = app.state;
      await app.go(AppTab.notes);
      await app.tap('批注');
      await app.tap('多选');
      await app.tap('全选当前');
      await app.tap('写笔记');
      final saved = book.read(notebookProvider).sorted.single;
      expect(saved.sources.length, book.library.highlights.length);
      expect(
        saved.sources.map((s) => s.highlightId),
        containsAll(book.library.highlights.map((h) => h.id)),
      );
      await tester.enterText(title, '重点文献集');
      await tester.binding.handlePopRoute();
      await app.run(900);
      await app.tap('星标');
      await app.tap('多选');
      await app.tap('全选当前');
      await app.tap('写笔记');
      await app.tap('重点文献集');
      final note = book.read(notebookProvider).sorted.single;
      expect(
        note.sources.where((s) => s.page == null).length,
        book.library.works.where((p) => p.starred).length,
      );
      expect(note.sources.first.quote, saved.sources.first.quote);
      expect(
        note.sources.map((s) => s.number).toSet(),
        hasLength(note.sources.length),
      );
      await app.close();
    },
  );

  testWidgets(
    'large phone text, the full selection toolbar and page bookmarks',
    (tester) async {
      final app = await TestApp.open(
        tester,
        size: const Size(320, 740),
        platform: TargetPlatform.android,
        settings: const AppSettings(autoIndex: false, textScale: 1.4),
      );
      await app.go(AppTab.notes);
      final p = app.state.library.works.firstWhere((p) => p.hasFile);
      final overlay = Overlay.of(tester.element(find.byType(NotesPage)));
      var taps = 0;
      final entry = OverlayEntry(
        builder: (_) => Positioned(
          left: 8,
          right: 8,
          top: 300,
          child: Column(
            children: [
              MarkBar(
                selected: 1,
                onColor: (_) {},
                actions: [
                  for (var i = 0; i < 7; i++)
                    MarkAction(AppGlyphs.compose, '动作 $i', () => taps++),
                ],
              ),
              PageBookmarkButton(paperId: p.id, page: 2),
            ],
          ),
        ),
      );
      overlay.insert(entry);
      await app.run(900);
      await tester.tap(find.byType(PageBookmarkButton));
      await app.run(800);
      final mark = app.state.library.highlights.singleWhere(
        (h) => h.isBookmark,
      );
      expect(mark.page, 2);
      expect(mark.quote, isEmpty);
      expect(app.state.edits.bookmark(p.id, 2), same(mark));
      await app.tap('动作 6');
      expect(taps, 1);
      entry.remove();
      entry.dispose();
      await app.run(1400);
      await app.tap('批注');
      await app.tap('只看书签');
      expect(find.text(mark.displayText), findsOneWidget);
      await app.tap(mark.displayText);
      final reader = tester.widget<ReaderPage>(find.byType(ReaderPage));
      expect(reader.page, 2);
      expect(reader.passage, isNull);
      await app.close();
    },
  );

  testWidgets(
    'phone long press selects a group and the comparison does not change library selection',
    (tester) async {
      final app = await TestApp.open(
        tester,
        size: const Size(360, 800),
        platform: TargetPlatform.android,
      );
      await app.go(AppTab.library);
      await tester.longPress(find.byType(PaperTile).first);
      await app.run(800);
      await app.tap('多选文献');
      await tester.tap(find.byType(PaperTile).at(1));
      await app.run(900);
      final selection = app.state.read(selectionProvider);
      expect(selection, hasLength(2));
      await app.tap('对比');
      await app.tap('添加对比文献');
      final next = app.state.library.works.firstWhere(
        (p) => !selection.contains(p.id),
      );
      await tester.ensureVisible(find.text(next.title).last);
      await app.run(500);
      await app.tap(next.title);
      expect(app.state.read(selectionProvider), selection);
      await app.tap('写对比笔记');
      expect(
        app.state.read(notebookProvider).sorted.single.sources,
        hasLength(3),
      );
      await app.close();
    },
  );

  testWidgets('motion of notebook sections and the preview switch', (
    tester,
  ) async {
    final app = await TestApp.open(tester);
    final m = Memo.empty('memo-a')
        .attach([MemoSource.paper(app.state.library.works.first)])
        .$1
        .copyWith(title: '第一条', body: '重读原文 [1]');
    app.state.read(notebookProvider.notifier).put(m);
    await app.go(AppTab.notes);
    app.forget();
    for (final tab in ['单篇', '批注', '星标', '随记']) {
      await app.tap(tab);
      app.expectSmooth(tab);
    }
    await app.tap('第一条');
    app.expectSmooth('open memo');
    await app.tap('编辑');
    await app.tap('预览');
    app.expectSmooth('preview');
    await app.dragTo(855);
    await app.dragTo(1280);
    app.expectSmooth('stack sources and restore the side pane');
    await app.close();
  });

  testWidgets(
    'notes replace review in the dock and Ctrl+4 while reviews are retained',
    (tester) async {
      final app = await TestApp.open(tester);
      expect(AppTab.primary.map((tab) => tab.label), [
        '概览',
        '文库',
        '知识',
        '笔记',
        '工具',
      ]);
      expect(find.text('审阅'), findsNothing);
      final prior = app.state.library.reviews;
      await app.press(LogicalKeyboardKey.digit4, held: ctrl);
      expect(find.byType(NotesPage), findsOneWidget);
      expect(app.state.library.reviews, same(prior));
      await app.press(LogicalKeyboardKey.keyN, held: ctrl);
      expect(find.byType(MemoPage), findsOneWidget);
      await tester.enterText(title, '我的阅读笔记');
      await tester.enterText(body, '这是一条随记');
      await app.run(800);
      await app.press(LogicalKeyboardKey.keyE, held: ctrl);
      expect(body, findsNothing);
      await app.press(LogicalKeyboardKey.keyE, held: ctrl);
      expect(body, findsOneWidget);
      await app.press(LogicalKeyboardKey.keyK, held: ctrl);
      expect(find.text('原句'), findsOneWidget);
      await app.close();
    },
  );

  testWidgets(
    'discarded blank drafts and cancelled edits leave no hidden entries',
    (tester) async {
      final app = await TestApp.open(tester, size: TestApp.phone);
      await app.go(AppTab.notes);
      await app.tap('新建笔记');
      await tester.enterText(body, '暂存这句话');
      await app.run(640);
      expect(app.state.read(notebookProvider).notes, hasLength(1));
      await tester.enterText(body, '');
      await app.run(640);
      expect(app.state.read(notebookProvider).notes, isEmpty);
      expect(find.byType(MemoPage), findsOneWidget);
      await tester.enterText(body, '新想法');
      await app.run(640);
      await app.tap('笔记操作');
      await app.tap('删除笔记');
      await app.tap('取消');
      expect(app.state.read(notebookProvider).sorted.single.body, '新想法');
      await app.tap('笔记操作');
      await app.tap('删除笔记');
      await app.tap('删除');
      expect(app.state.read(notebookProvider).notes, isEmpty);
      await app.tap('已删除笔记，点这里撤销');
      expect(app.state.read(notebookProvider).sorted.single.body, '新想法');
      await app.close();
    },
  );

  for (final (name, size, platform) in [
    ('desktop', TestApp.wide, TargetPlatform.windows),
    ('phone', const Size(360, 810), TargetPlatform.android),
  ]) {
    testWidgets(
      'write, insert references, return to a paper and search on $name',
      (tester) async {
        final app = await TestApp.open(tester, size: size, platform: platform);
        final state = app.state;
        await app.go(AppTab.notes);
        await app.tap('写一条笔记');
        await tester.enterText(title, '核对原文');
        await tester.enterText(body, '这段话需要确认。');
        await app.run(700);
        await app.tap('插入引用');
        await app.tap('星标');
        final target = state.library.works.firstWhere((p) => p.starred);
        final heading = find.text(target.title).hitTestable();
        await tester.ensureVisible(find.text(target.title).last);
        await app.run(500);
        await tester.tap(heading.last);
        await app.run(1100);
        final saved = state.read(notebookProvider).sorted.single;
        expect(saved.title, '核对原文');
        expect(saved.body, '这段话需要确认。[1]');
        expect(saved.sources.single.paperId, target.id);
        await app.tap('预览');
        await app.tap('[1]');
        expect(
          tester.widget<PaperPage>(find.byType(PaperPage)).paperId,
          target.id,
        );
        await tester.binding.handlePopRoute();
        await app.run(900);
        await app.tap('编辑');
        await app.tap('插入引用');
        await app.tap('批注');
        final mark =
            (state.library.highlights.toList()
                  ..sort((a, b) => b.createdAt.compareTo(a.createdAt)))
                .first;
        await tester.tap(find.text(mark.quote).hitTestable().last);
        await app.run(900);
        final updated = state.read(notebookProvider).sorted.single;
        expect(updated.sources.last.highlightId, mark.id);
        expect(updated.sources.last.at, mark.at);
        await app.tap('预览');
        await app.tap('[2 · 第 ${mark.page} 页]');
        final reader = tester.widget<ReaderPage>(find.byType(ReaderPage));
        expect(reader.paperId, mark.paperId);
        expect(reader.passage?.quote, mark.quote);
        expect(reader.passage?.page, mark.page);
        expect(reader.passage?.at, mark.at);
        await tester.binding.handlePopRoute();
        await app.run(950);
        await tester.binding.handlePopRoute();
        await app.run(950);
        await app.tap('搜索');
        await app.type(mark.quote.split(' ').first);
        expect(find.text('核对原文'), findsOneWidget);
        await app.type('no-matching-entry');
        expect(find.text('没有匹配的内容'), findsOneWidget);
        await app.tap('清除条件');
        expect(find.text('核对原文'), findsOneWidget);
        await app.close();
      },
    );
  }

  testWidgets(
    'temporary comparison, evidence, grouping and creating a linked note',
    (tester) async {
      final app = await TestApp.open(tester);
      await app.go(AppTab.library);
      final state = app.state;
      final original = state.library;
      final papers = state.read(visiblePapersProvider).take(3).toList();
      await tester.sendKeyDownEvent(ctrl);
      await tester.tap(find.byType(PaperTile).first);
      await tester.sendKeyUpEvent(ctrl);
      await app.run(600);
      for (final i in [1, 2]) {
        await tester.tap(find.byType(PaperTile).at(i));
        await app.run(400);
      }
      expect(state.read(selectionProvider), hasLength(3));
      await app.tap('对比');
      expect(find.byType(ComparePage), findsOneWidget);
      for (final label in ['批注', '方法', '数据', '结果', '概要']) {
        await app.tap(label);
      }
      await tester.tap(app.named('移出对比'));
      await app.run(900);
      expect(state.library.collections, same(original.collections));
      expect(state.library.papers.keys, original.papers.keys);
      await app.tap('存为合集');
      await app.type('反复回读');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await app.run(900);
      final folder = state.library.collections.last;
      expect(folder.name, '反复回读');
      final grouped = state.library.works
          .where((p) => p.collections.contains(folder.id))
          .map((p) => p.id)
          .toSet();
      expect(grouped, hasLength(2));
      expect(papers.map((p) => p.id), containsAll(grouped));
      await app.tap('写对比笔记');
      await tester.enterText(body, '比较这两篇论文的适用范围 [1][2]');
      await app.run(700);
      final note = state.read(notebookProvider).sorted.single;
      expect(note.sources.map((s) => s.paperId).toSet(), grouped);
      for (final id in grouped) {
        expect(
          state.read(linkedMemosProvider(id)).single.body,
          contains('适用范围'),
        );
      }
      await app.close();
    },
  );

  testWidgets(
    'polishing is opt-in, streams, requires preserved links, applies and undoes',
    (tester) async {
      final service = _NoteAi();
      final app = await TestApp.open(
        tester,
        mockAi: service,
        size: const Size(360, 780),
      );
      await app.go(AppTab.notes);
      final mark = app.state.library.highlights.first;
      final source = MemoSource.highlight(
        mark,
        app.state.library.papers[mark.paperId],
      );
      final memo = Memo.empty('draft')
          .attach([source])
          .$1
          .copyWith(body: '想写好一点。[1]');
      app.state.read(notebookProvider.notifier).put(memo);
      openMemo(tester.element(find.byType(NotesPage)), memo, editing: true);
      await app.run(950);
      Memo now() => app.state.read(memoProvider('draft'))!;
      await app.tap('AI 润色');
      expect(service.prompts, isEmpty);
      await app.tap('学术表达');
      await app.tap('开始润色');
      expect(service.prompts.single, memo.body);
      service.answer('引用被去掉了。');
      await app.run(800);
      expect(find.textContaining('改动了引用'), findsOneWidget);
      expect(now().body, memo.body);
      await app.tap('重新生成');
      service.answer('表述更清晰。[1]');
      await app.run(900);
      expect(now().body, memo.body);
      await app.tap('采用建议');
      expect(now().body, '表述更清晰。[1]');
      expect(now().sources.single.quote, mark.quote);
      await app.tap('笔记操作');
      await app.tap('撤销润色');
      expect(now().body, memo.body);
      await app.tap('AI 润色');
      await app.tap('开始润色');
      service.replies.last.add('尚未写完');
      await app.run(300);
      await app.tap('停止');
      expect(service.replies.last.hasListener, isFalse);
      expect(now().body, memo.body);
      await app.close();
    },
  );
}
