/// What the pages do when they are clicked and written in, from the outside.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paper_base/data/backend.dart';
import 'package:paper_base/data/settings.dart';
import 'package:paper_base/model/model.dart';
import 'package:paper_base/pages/reader/reader_chat.dart';
import 'package:paper_base/pages/review/review_detail.dart';
import 'package:paper_base/state/state.dart';
import 'package:paper_base/ui/ui.dart';
import 'package:paper_base/widgets/blocks.dart';
import 'package:paper_base/widgets/count_chip.dart';
import 'package:paper_base/widgets/passages.dart';
import 'package:paper_base/widgets/split_pane.dart';

import 'app.dart';
import 'support.dart';

void main() {
  setUpAll(loadFonts);

  Future<void> check(
    WidgetTester tester,
    Future<void> Function(TestApp app) body, {
    Size size = TestApp.wide,
  }) async {
    final app = await TestApp.open(tester, size: size);
    await body(app);
    await app.close();
  }

  testWidgets('a click anywhere on the plate of a note starts writing', (
    tester,
  ) async {
    await check(tester, (app) async {
      await app.go(AppTab.library);
      app.state.read(focusedPaperProvider.notifier).show('p-overlap');
      await app.run(900);
      await app.tap('笔记');
      final plate = find.byType(TextArea).hitTestable();
      final field = find.descendant(
        of: plate,
        matching: find.byType(EditableText),
      );
      final box = tester.getRect(plate);
      expect(
        tester.getRect(field).contains(box.bottomRight - const Offset(9, 5)),
        isFalse,
        reason: 'beside the text itself',
      );
      await tester.tapAt(box.bottomRight - const Offset(9, 5));
      await app.run(400);
      expect(tester.widget<EditableText>(field).focusNode.hasFocus, isTrue);
      await app.type('read again before the camera-ready');
      expect(
        app.state.library.papers['p-overlap']!.note,
        'read again before the camera-ready',
      );
      // Which another view of the same paper shows as well.
      app.state.edits.editPaper(
        'p-overlap',
        (own) => own.copyWith(note: 'written elsewhere'),
      );
      await app.run(400);
      expect(
        tester.widget<EditableText>(field).controller.text,
        'written elsewhere',
      );
    });
  });

  for (final (name, size) in [
    ('on a desktop', TestApp.wide),
    ('on a phone', TestApp.phone),
  ]) {
    testWidgets('a review deleted from its own page leaves with it, $name', (
      tester,
    ) async {
      await check(tester, size: size, (app) async {
        final task = app.state.library.reviews.first;
        await app.go(AppTab.review);
        await tester.tap(find.text(task.title).hitTestable().last);
        await app.run(900);
        expect(find.byType(ReviewDetailPage), findsOneWidget);
        await app.tap('更多');
        await app.tap('删除');
        // Asked first: nothing has happened yet.
        expect(app.state.library.reviews, contains(task));
        await tester.tap(find.text('删除').hitTestable().last);
        await app.run(48);
        expect(app.state.library.reviews, isNot(contains(task)));
        expect(
          find.text(task.findings.first.title),
          findsWidgets,
          reason: 'the page still has what it showed as it goes',
        );
        await app.run(1200);
        expect(find.byType(ReviewDetailPage), findsNothing);
      });
    });
  }

  testWidgets('a review that broke off is not taken for a clean one', (
    tester,
  ) async {
    await check(tester, (app) async {
      final task = app.state.library.reviews.first;
      Future<void> put(ReviewStatus status, [String trouble = '']) async {
        app.state.edits.putReview(
          task.copyWith(status: status, trouble: trouble, findings: []),
        );
        await app.run(900);
      }

      await app.go(AppTab.review);
      await tester.tap(find.text(task.title).hitTestable().last);
      await app.run(900);
      app.forget();
      await put(ReviewStatus.stopped, '模型没有回应');
      expect(find.text('没有找到需要指出的问题'), findsNothing);
      expect(find.text('停在了半路，还没有意见'), findsOneWidget);
      expect(find.textContaining('模型没有回应'), findsOneWidget);
      await put(ReviewStatus.done);
      expect(find.text('没有找到需要指出的问题'), findsOneWidget);
      expect(find.textContaining('没有审完'), findsNothing);
      app.expectSmooth('what is said about a review changing');
    });
  });

  testWidgets('a search keeps to the chosen collections', (tester) async {
    await check(tester, (app) async {
      List<String> sources() => [
        for (final tile in tester.widgetList<PassageTile>(
          find.byType(PassageTile),
        ))
          tile.passage.paperId,
      ];
      app.state.read(askedProvider.notifier).ask('检索段落');
      app.state.read(knowledgeTabProvider.notifier).to(KnowledgeTab.search);
      await app.go(AppTab.knowledge);
      await app.run(900);
      final all = sources().toSet();
      expect(all, containsAll(['p-granularity', 'p-overlap']));
      app.forget();
      await app.tap('合集');
      await app.tap('审稿与核查');
      await app.tapAt(const Offset(1100, 760));
      final papers = app.state.read(libraryProvider).papers;
      expect(sources(), isNotEmpty);
      expect(sources().toSet().length, lessThan(all.length));
      for (final id in sources()) {
        expect(papers[id]!.collections, contains('c-review'));
      }
      app.expectSmooth('fewer passages');
    });
  });

  testWidgets('a long list unfolds a handful at a time', (tester) async {
    final app = await TestApp.open(
      tester,
      size: const Size(1280, 2400),
      library: libraryOf([
        paper('a', title: 'The one that is open'),
        for (var i = 0; i < 30; i++)
          paper(
            'c$i',
            title: 'One that cites it',
            year: 1990 + i,
            mentions: [Mention(paperId: 'a', quote: 'As in A, $i.', page: 1)],
          ),
      ]),
    );
    await app.go(AppTab.library);
    app.state.read(focusedPaperProvider.notifier).show('a');
    await app.run(900);
    await app.tap('关联');
    app.forget();
    int shown() => find.textContaining('As in A,').evaluate().length;
    expect(find.bySemanticsLabel('被库内 30 篇引用'), findsOneWidget);
    expect(shown(), 5);
    expect(find.text('As in A, 29.'), findsOneWidget, reason: 'newest first');
    await app.tap('显示更多');
    expect(shown(), 25);
    await app.tap('显示更多');
    expect(shown(), 30);
    expect(find.text('显示更多'), findsNothing);
    app.expectSmooth('a list unfolding');
    await app.close();
  });

  testWidgets('similar papers may take their time to be found', (tester) async {
    final found = Completer<List<Similar>>();
    final app = await TestApp.open(
      tester,
      library: libraryOf([
        paper('a', title: 'The one that is open'),
        paper('b', title: 'The one close to it'),
      ]),
      answering: NoBackend(onSimilar: (_) => found.future),
    );
    await app.go(AppTab.library);
    app.state.read(focusedPaperProvider.notifier).show('a');
    await app.run(900);
    app.forget();
    await app.tap('关联');
    expect(find.text('正在找它和库内其他论文的联系'), findsOneWidget);
    found.complete([(paperId: 'b', score: 0.8, reason: 'their method')]);
    await app.run(900);
    expect(find.text('正在找它和库内其他论文的联系'), findsNothing);
    expect(find.text('还没有找到它和库内其他论文的联系'), findsNothing);
    expect(find.textContaining('their method'), findsOneWidget);
    app.expectSmooth('the similar papers coming in');
    await app.close();
  });

  for (final (name, answer, title, note, message) in [
    (
      'found',
      (Paper asked) async => Paper(
        id: asked.id,
        title: 'What Is Registered',
        authors: const ['Ana Ruiz'],
        year: 2023,
        venue: 'Journal of Records',
        addedAt: DateTime(2000),
      ),
      'What Is Registered',
      '',
      '已添加：What Is Registered',
    ),
    (
      'unknown',
      (Paper asked) async => null,
      '10.1000/182',
      '没有查到这个编号',
      '没有查到这个编号，先按编号记着',
    ),
    (
      'not looked up yet',
      null,
      '10.1000/182',
      '题录和原文要等后端联网补全',
      '已添加题录，联网补全要等后端接入',
    ),
  ]) {
    testWidgets('a paper added by its number, $name', (tester) async {
      final app = await TestApp.open(
        tester,
        library: libraryOf([paper('a')]),
        answering: NoBackend(onLookUp: answer),
      );
      await app.tap('添加论文');
      await app.tap('按 DOI 或 arXiv 编号…');
      await app.type('https://doi.org/10.1000/182');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await app.run(900);
      final added = app.state.library.papers.values.last;
      expect((added.title, added.doi), (title, '10.1000/182'));
      expect((added.state, added.stateNote), (IndexState.noFile, note));
      expect(find.text(message), findsOneWidget);
      await app.close();
    });
  }

  testWidgets('a filter narrows the library and is seen on its button', (
    tester,
  ) async {
    await check(tester, (app) async {
      bool isSeen(String button) => tester
          .widgetList<AppBarActionButton>(find.byType(AppBarActionButton))
          .any(
            (widget) =>
                widget.data.tooltip == button && widget.data.isSelected == true,
          );
      await app.go(AppTab.library);
      final all = app.state.read(visiblePapersProvider).length;
      expect(isSeen('筛选'), isFalse);
      await app.tap('筛选');
      await app.tap('只看有批注的');
      await app.press(LogicalKeyboardKey.escape);
      expect(isSeen('筛选'), isTrue);
      // In a narrow window, the button is in the menu.
      await app.dragTo(TestApp.phone.width);
      expect(isSeen('更多'), isTrue);
      await app.dragTo(TestApp.wide.width);
      final marked = app.state.read(visiblePapersProvider);
      expect(marked.length, inExclusiveRange(0, all));
      for (final paper in marked) {
        expect(
          app.state.library.highlights.any(
            (highlight) => highlight.paperId == paper.id,
          ),
          isTrue,
        );
      }
      await app.tap('筛选');
      await app.tap('清除');
      await app.press(LogicalKeyboardKey.escape);
      expect(app.state.read(visiblePapersProvider), hasLength(all));
    });
  });

  testWidgets('what one looks for in the knowledge base is found or told', (
    tester,
  ) async {
    await check(tester, (app) async {
      await app.go(AppTab.knowledge);
      Future<void> look(String words) async {
        await tester.tap(find.byType(EditableText).hitTestable().first);
        await app.run(300);
        await app.type(words, 2500);
      }

      await look('chunk size');
      final library = app.state.library;
      expect(
        library.papers.values.where(
          (paper) => find.textContaining(paper.shortName).evaluate().isNotEmpty,
        ),
        isNotEmpty,
      );
      await look('zebrafish embryo');
      expect(find.text('库内没有证据'), findsOneWidget);
    });
  });

  testWidgets('a key is shown once and named afterwards', (tester) async {
    await check(tester, (app) async {
      final before = app.state.library.keys.length;
      await app.openTool('Agent 接入');
      await tester.ensureVisible(find.text('新建密钥'));
      await app.run(500);
      await app.tap('新建密钥');
      await tester.tap(find.byType(EditableText).hitTestable().last);
      await app.run(300);
      await app.type('Review bot');
      await app.tap('生成密钥');
      expect(app.state.library.keys, hasLength(before + 1));
      final secret = tester
          .widget<SelectableText>(find.byType(SelectableText).last)
          .data!;
      expect(jsonEncode(app.state.library.toJson()), isNot(contains(secret)));
      await app.press(LogicalKeyboardKey.escape);
      expect(find.text(secret), findsNothing);
      expect(find.text('Review bot'), findsOneWidget);
    });
  });

  testWidgets('a question is written clear of the keyboard of a phone', (
    tester,
  ) async {
    final app = await TestApp.open(
      tester,
      size: TestApp.phone,
      platform: TargetPlatform.android,
    );
    final paper = app.state.read(libraryProvider).papers['p-overlap']!;
    unawaited(
      showSheet<void>(
        context: rootNavigatorKey.currentContext!,
        builder: (_) => Scaffold(
          title: '问答',
          body: ReaderChat(paper: paper),
        ),
      ),
    );
    await app.run(900);
    final plate = find.descendant(
      of: find.byType(ReaderChat),
      matching: find.byType(FieldPlate),
    );
    double room() =>
        TestApp.phone.height -
        tester.view.viewInsets.bottom -
        tester.getRect(plate).bottom;
    // The sheet floats a little above the window's edge.
    expect(room(), inInclusiveRange(12, 24));
    app.forget();
    await tester.tap(plate);
    for (var up = 0.0; up <= 300; up += 12) {
      tester.view.viewInsets = FakeViewPadding(bottom: up);
      await app.run(16);
      expect(room(), greaterThan(11.5));
    }
    await app.run(900);
    expect(room(), moreOrLessEquals(12, epsilon: 0.5));
    await app.close();
  });

  group('the navigation bar of a phone', () {
    final entry = find.text('工具');
    final bar = entry.hitTestable();

    testWidgets('lies under a sheet, which shows its foot', (tester) async {
      await check(tester, size: TestApp.phone, (app) async {
        await app.go(AppTab.review);
        final place = tester.getCenter(bar);
        app.forget();
        await app.tap('新建审阅');
        expect(bar, findsNothing);
        expect(tester.getCenter(entry), place);
        app.expectSmooth('the sheet');
        await tester.tap(find.text('开始审阅').hitTestable());
        await app.run(900);
        expect(find.byType(ReviewDetailPage), findsOneWidget);
        app.state
            .read(reviewRunnerProvider.notifier)
            .stop(app.state.library.reviews.first.id);
      });
    });

    testWidgets('lies under a menu, which shows its last entry', (
      tester,
    ) async {
      await check(tester, size: TestApp.phone, (app) async {
        await app.change(
          (own) => own.copyWith(libraryLayout: LibraryLayout.list),
        );
        await app.go(AppTab.library);
        final buttons = find
            .byWidgetPredicate(
              (widget) =>
                  widget is Semantics && widget.properties.tooltip == '更多',
            )
            .hitTestable();
        final lowest = [
          for (final button in buttons.evaluate())
            tester.getCenter(find.byWidget(button.widget)),
        ].reduce((one, other) => one.dy > other.dy ? one : other);
        final place = tester.getCenter(bar);
        app.forget();
        await app.tapAt(lowest);
        expect(find.text('移出论文库').hitTestable(), findsOneWidget);
        expect(tester.getCenter(entry), place);
        app.expectSmooth('the menu');
        // It takes the first tap anywhere beside the menu to put that away.
        await app.tapAt(const Offset(40, 790));
        expect(find.text('移出论文库'), findsNothing);
        expect(app.state.read(navProvider), AppTab.library);
      });
    });

    testWidgets('stays away while a sheet from a wide window is open', (
      tester,
    ) async {
      await check(tester, (app) async {
        await app.go(AppTab.review);
        await app.tap('新建审阅');
        app.forget();
        await app.dragTo(TestApp.phone.width);
        app.expectSmooth('made narrow');
        expect(find.text('开始审阅').hitTestable(), findsOneWidget);
        expect(bar, findsNothing);
        await app.press(LogicalKeyboardKey.escape);
        expect(bar, findsOneWidget);
        app.expectSmooth('the sheet gone');
      });
    });
  });

  testWidgets('a pane stands clear of a bar at its side, not the page then', (
    tester,
  ) async {
    late EdgeInsets beside;
    const pane = ValueKey('pane');
    Future<void> show({required bool open}) => tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: MediaQuery(
          data: const MediaQueryData(
            size: Size(800, 400),
            padding: EdgeInsets.fromLTRB(0, 24, 48, 0),
            viewPadding: EdgeInsets.fromLTRB(0, 24, 48, 0),
          ),
          child: Theme(
            data: ThemeData(),
            child: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 800,
                height: 400,
                child: SplitPane(
                  open: open,
                  width: 320,
                  page: Builder(
                    builder: (context) {
                      beside = MediaQuery.paddingOf(context);
                      return const SizedBox.expand();
                    },
                  ),
                  pane: Builder(
                    builder: (context) {
                      expect(MediaQuery.paddingOf(context), EdgeInsets.zero);
                      return const SizedBox.expand(key: pane);
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await show(open: false);
    expect(beside, const EdgeInsets.fromLTRB(0, 24, 48, 0));
    await show(open: true);
    final course = [beside.right];
    for (var i = 0; i < 90; i++) {
      await tester.pump(TestApp.frame);
      course.add(beside.right);
    }
    expect(course.last, 0);
    for (var i = 1; i < course.length; i++) {
      expect(course[i - 1] - course[i], inInclusiveRange(-0.01, 12));
    }
    expect(beside, const EdgeInsets.fromLTRB(0, 24, 0, 0));
    expect(
      tester.getRect(find.byKey(pane)),
      const Rect.fromLTWH(800 - 48 - 320, 24, 320, 400 - 24),
    );
  });

  testWidgets('the chips over the library stand level where fingers press', (
    tester,
  ) async {
    final app = await TestApp.open(tester, platform: TargetPlatform.android);
    await app.go(AppTab.library);
    final chips = find.byType(CountChip);
    expect(chips, findsAtLeast(6));
    expect({
      for (final chip in chips.evaluate())
        tester.getRect(find.byWidget(chip.widget)).center.dy,
    }, hasLength(1));
    await app.close();
  });

  testWidgets('what passes under the buttons of Android is shaded', (
    tester,
  ) async {
    double shade() => tester
        .elementList(find.byType(FootShade))
        .map((element) => SystemButtons.heightOf(element))
        .fold(0, math.max);
    tester.view
      ..padding = const FakeViewPadding(top: 24, bottom: 48)
      ..viewPadding = const FakeViewPadding(top: 24, bottom: 48);
    final app = await TestApp.open(
      tester,
      size: TestApp.phone,
      platform: TargetPlatform.android,
    );
    expect(shade(), 48);
    tester.view.systemGestureInsets = const FakeViewPadding(
      left: 30,
      right: 30,
      bottom: 24,
    );
    await app.run(100);
    expect(shade(), 0);
    await app.close();
  });

  testWidgets('a phone is offered only what it can do with files', (
    tester,
  ) async {
    Future<Set<String>> seen(TargetPlatform platform) async {
      final app = await TestApp.open(
        tester,
        size: TestApp.phone,
        platform: platform,
      );
      final words = <String>{};
      void read() => words.addAll([
        for (final own in tester.widgetList<RichText>(
          find.byType(RichText, skipOffstage: false),
        ))
          own.text.toPlainText(),
      ]);
      await app.tap('添加论文');
      read();
      await app.press(LogicalKeyboardKey.escape);
      await app.go(AppTab.tools);
      read();
      for (final page in ['导入', '存储']) {
        await tester.tap(find.textContaining(RegExp('^$page(与监视)?\$')).last);
        await app.run(900);
        read();
        await app.tap('返回');
        await app.run(900);
      }
      await app.close();
      await tester.pumpWidget(const SizedBox());
      return words;
    }

    const onDesktops = {
      '选择文件夹…',
      '导入与监视',
      '快捷键',
      '不复制，只记住原位置',
      '导入整个文件夹',
      '添加文件夹',
      '打开文件夹',
      '换个位置',
    };
    expect(await seen(TargetPlatform.windows), containsAll(onDesktops));
    final phone = await seen(TargetPlatform.android);
    expect(phone.intersection(onDesktops), isEmpty);
    expect(phone, containsAll(['选择文件…', '选择 PDF 或 BibTeX', '换设备']));
  });

  testWidgets('text gets larger bit by bit', (tester) async {
    await check(tester, (app) async {
      double scale() =>
          MediaQuery.textScalerOf(tester.element(find.byType(Scaffold).first))
              .scale(100);
      final from = scale();
      app.state
          .read(settingsProvider.notifier)
          .change((own) => own.copyWith(textScale: 1.3));
      final seen = <double>[from];
      for (var i = 0; i < 60; i++) {
        await tester.pump(TestApp.frame);
        seen.add(scale());
      }
      expect(seen.last, moreOrLessEquals(130, epsilon: 0.01));
      for (var i = 1; i < seen.length; i++) {
        expect(seen[i] - seen[i - 1], inInclusiveRange(-0.01, 5));
      }
    });
  });
}
