import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paper_base/data/backend.dart';
import 'package:paper_base/data/citation.dart';
import 'package:paper_base/data/identifiers.dart';
import 'package:paper_base/data/openai_service.dart';
import 'package:paper_base/data/settings.dart';
import 'package:paper_base/data/voice_recorder.dart';
import 'package:paper_base/model/model.dart';
import 'package:paper_base/pages/library/paper_tile.dart';
import 'package:paper_base/state/state.dart';
import 'package:paper_base/widgets/academic_markdown.dart';
import 'package:paper_base/widgets/count_chip.dart';
import 'package:paper_base/widgets/voice_mic_button.dart';

import 'app.dart';
import 'support.dart';

class _OfflineAi extends OpenAiService {
  final requests = <StreamController<String>>[];

  @override
  Stream<String> streamChat({
    required OpenAiEndpoint endpoint,
    required List<Map<String, String>> messages,
    bool fastNoReasoning = false,
    AiThinkingLevel thinkingLevel = AiThinkingLevel.auto,
  }) {
    final response = StreamController<String>();
    requests.add(response);
    return response.stream;
  }
}

void main() {
  setUpAll(loadFonts);

  final available = paper(
    'F06',
    title: 'Brief',
    doi: '10.1111/ex(42)',
    note: '有用的结论',
    file: 'work.pdf',
    state: IndexState.ready,
  );
  final missing = paper(
    'A32',
    title: 'A paper with a considerably longer title that wraps',
    arxiv: '2301.01234v1',
    note: '  ',
    state: IndexState.noFile,
  );
  final failed = paper('failed', state: IndexState.failed, file: 'scan.pdf');
  final papers = libraryOf([available, missing, failed]);

  test('pasted identifiers and links, ordinary words and note filters', () {
    final state = stateOver(papers);
    List<String> shown(LibraryFilter filter) {
      state.read(filterProvider.notifier).change((_) => filter);
      return state.read(visiblePapersProvider).map((p) => p.id).toList();
    }

    for (final query in [
      '[f06]',
      'https://doi.org/10.1111/ex%2842%29?x=2',
      'doi: 10.1111/EX(42)',
      'Brief 结论',
    ]) {
      expect(shown(LibraryFilter(query: query)), ['F06']);
    }
    expect(
      shown(
        const LibraryFilter(
          query: 'https://arxiv.org/pdf/2301.01234v2.pdf#page=4',
        ),
      ),
      ['A32'],
    );
    expect(shown(const LibraryFilter(withNotes: true)), ['F06']);
    expect(shown(const LibraryFilter(pdf: PdfFilter.available)), [
      'F06',
      'failed',
    ]);
    expect(
      shown(const LibraryFilter(pdf: PdfFilter.missing, withNotes: true)),
      isEmpty,
    );
    expect(PaperIdentifier.parse('https://doi.org/10.1000/%xx'), isNull);
    expect(
      PaperIdentifier.parse('arXiv:hep-th/9901001v2')?.searchTerm,
      'hep-th/9901001',
    );
  });

  test(
    'reading lists escape titles and keep records without a public link',
    () {
      expect(
        markdownReadingList([
          available,
          missing.copyWith(title: 'A [case]\nstudy'),
          paper('other', title: 'Book', authors: [], year: null),
        ]),
        '- [Brief](https://doi.org/10.1111/ex%2842%29) · Mei Lin · 2024\n'
        r'- [A \[case\] study](https://arxiv.org/abs/2301.01234v1) · Mei Lin · 2024'
        '\n- Book',
      );
    },
  );

  testWidgets('home opens just the missing PDFs and resets a previous search', (
    tester,
  ) async {
    final app = await TestApp.open(tester, library: papers);
    await app.go(AppTab.library);
    await app.tap('搜索');
    await app.type('brief');
    await app.go(AppTab.overview);
    await app.tap('1 篇待补 PDF');
    expect(app.state.read(visiblePapersProvider), [missing]);
    expect(find.text('brief'), findsNothing);
    expect(tester.widget<CountChip>(find.byType(CountChip).first).count, 1);
    await app.tap('待补 PDF');
    expect(app.state.read(visiblePapersProvider), hasLength(3));
    await app.close();
  });

  testWidgets(
    'grid author and footer baselines agree for short and long titles',
    (tester) async {
      final app = await TestApp.open(tester, library: papers);
      await app.go(AppTab.library);
      final tiles = find.byType(PaperTile);
      double y(int index, String value) => tester
          .getCenter(
            find.descendant(of: tiles.at(index), matching: find.text(value)),
          )
          .dy;
      for (final value in ['Mei Lin', '2024']) {
        expect(y(0, value), closeTo(y(1, value), 0.5));
      }
      await app.close();
    },
  );

  testWidgets('filters reverse smoothly and leave the star scope intact', (
    tester,
  ) async {
    final app = await TestApp.open(tester, size: TestApp.phone);
    await app.go(AppTab.library);
    final filter = app.state.read(filterProvider.notifier);
    filter.change((f) => f.copyWith(view: SmartView.starred));
    await app.run(900);
    app.forget();
    filter.change((f) => f.copyWith(pdf: PdfFilter.available));
    await app.run(80);
    filter.change((f) => f.withoutExtras);
    await app.run(64);
    filter.change((f) => f.copyWith(pdf: PdfFilter.available));
    await app.run(900);
    app.expectSmooth('reversing the pinned filter');
    await app.tap('有 PDF');
    expect(app.state.read(filterProvider).view, SmartView.starred);
    expect(app.state.read(filterProvider).extra, 0);
    await app.close();
  });

  testWidgets('a rare tag stays removable without losing the library query', (
    tester,
  ) async {
    final tags = [for (var i = 10; i < 40; i++) 'paper-tag-$i'];
    final app = await TestApp.open(
      tester,
      library: libraryOf([
        available.copyWith(tags: tags),
        missing.copyWith(tags: tags.take(12).toList()),
      ]),
    );
    await app.go(AppTab.library);
    await app.tap('搜索');
    await app.type('Mei');
    await app.tap('筛选');
    final field = find.byType(EditableText).hitTestable().last;
    await tester.enterText(field, 'TAG-39');
    await app.run(700);
    await app.tap('paper-tag-39  1');
    expect(app.state.read(visiblePapersProvider), [
      app.state.library.papers['F06'],
    ]);
    await tester.enterText(field, '');
    await app.run(700);
    expect(find.text('paper-tag-39  1'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await app.run(900);
    await app.tap('paper-tag-39');
    expect(app.state.read(visiblePapersProvider), hasLength(2));
    expect(app.state.read(filterProvider).query, 'Mei');
    await app.close();
  });

  testWidgets('results reflow while dragging a window in both directions', (
    tester,
  ) async {
    final app = await TestApp.open(tester, size: const Size(730, 820));
    await app.go(AppTab.knowledge);
    app.state.read(askedProvider.notifier).ask('段落粒度如何影响证据召回');
    await app.run(1200);
    app.forget();
    await app.dragTo(460);
    await app.dragTo(730);
    app.expectSmooth('stacking the result header');
    await app.close();
  });

  testWidgets(
    'compact recording and transcription stay within a phone toolbar',
    (tester) async {
      final app = await TestApp.open(
        tester,
        size: const Size(340, 790),
        platform: TargetPlatform.android,
        settings: const AppSettings(autoIndex: false, textScale: 1.25),
      );
      await app.go(AppTab.library);
      app.state
          .read(selectionProvider.notifier)
          .replace(app.state.library.works.map((p) => p.id).toSet());
      await app.run(800);
      await app.go(AppTab.knowledge);
      app.state.read(askedProvider.notifier).ask('段落粒度如何影响证据召回');
      await app.run(1200);
      final context = tester.element(find.byType(VoiceMicControl).first);
      final overlay = Overlay.of(context);
      var status = const VoiceDictationStatus();
      final entry = OverlayEntry(
        builder: (_) => Positioned(
          top: 20,
          right: 10,
          child: VoiceMicControl(
            key: const ValueKey('test-mic'),
            status: status,
            onPressed: () {},
          ),
        ),
      );
      overlay.insert(entry);
      await app.run(500);
      app.forget();
      for (final next in const [
        VoiceDictationStatus(recording: true),
        VoiceDictationStatus(recording: true, transcribingCount: 1),
        VoiceDictationStatus(transcribingCount: 1),
        VoiceDictationStatus(),
      ]) {
        status = next;
        entry.markNeedsBuild();
        await app.run(600);
        final bounds = tester.getSize(find.byKey(const ValueKey('test-mic')));
        expect(bounds.width, lessThanOrEqualTo(80));
        expect(bounds.height, 40);
      }
      app.expectSmooth('the microphone becomes a waveform and returns');
      entry.remove();
      entry.dispose();
      await app.close();
    },
  );

  testWidgets('an empty library search can be cleared or handed to import', (
    tester,
  ) async {
    final app = await TestApp.open(tester, library: papers);
    await app.go(AppTab.library);
    await app.tap('搜索');
    await app.type('absent query');
    await app.tap('清除搜索');
    expect(app.state.read(filterProvider).query, isEmpty);
    await app.tap('搜索');
    await app.type('https://doi.org/10.2000/XYZ?tracking=discard');
    await app.tap('按编号添加…');
    expect(find.text('10.2000/XYZ'), findsOneWidget);
    await app.press(LogicalKeyboardKey.escape);
    expect(app.state.library.papers, hasLength(3));
    await app.close();
  });

  testWidgets(
    'home search returns to results from the graph even on a repeat',
    (tester) async {
      final app = await TestApp.open(
        tester,
        size: const Size(340, 790),
        settings: const AppSettings(autoIndex: false, textScale: 1.25),
      );
      const query = '段落粒度如何影响证据召回';
      await app.go(AppTab.knowledge);
      app.state.read(askedProvider.notifier).ask(query);
      await app.run(1200);
      expect(find.textContaining('段原文 ·'), findsOneWidget);
      await tester.enterText(find.byType(EditableText).first, 'changed');
      await app.run(600);
      app.state.read(knowledgeTabProvider.notifier).to(KnowledgeTab.graph);
      await app.run(800);
      await app.go(AppTab.overview);
      await tester.enterText(find.byType(EditableText).first, query);
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await app.run(1300);
      expect(app.state.read(navProvider), AppTab.knowledge);
      expect(app.state.read(knowledgeTabProvider), KnowledgeTab.search);
      expect(find.text(query), findsOneWidget);
      await app.go(AppTab.tools);
      await app.close();
    },
  );

  testWidgets(
    'a live answer survives deletion above it and stop completes the request',
    (tester) async {
      final ai = _OfflineAi();
      final app = await TestApp.open(
        tester,
        size: const Size(340, 790),
        settings: const AppSettings(autoIndex: false, textScale: 1.25),
        mockAi: ai,
      );
      await app.go(AppTab.knowledge);
      final qa = app.state.read(knowledgeQaProvider.notifier);
      final evidence = SearchResult(
        query: const SearchQuery(text: 'evidence'),
        hits: [
          for (final item in app.state.read(knowledgeProvider).items.take(6))
            SearchHit(item: item, score: 1),
        ],
      );
      const question = '段落粒度和检索方式会怎样影响原文证据的召回率？';
      var finished = 0;
      void ask(String text) => unawaited(
        qa.ask(text, precomputedSearch: evidence).then((_) {
          finished++;
        }),
      );
      ask(question);
      await app.run(900);
      expect(ai.requests, hasLength(1));
      ai.requests.single.add('参阅原文 [1, 2]。');
      unawaited(ai.requests.single.close());
      await app.run(900);
      expect(finished, 1);
      await app.tap('已引用 2 条原文');
      expect(find.byType(AcademicCitationCard), findsNWidgets(2));
      ask('第二个问题');
      await app.run(900);
      expect(ai.requests, hasLength(2));
      qa.removeTurn(app.state.read(knowledgeQaProvider).first.id);
      ai.requests.last.add('后续回答 [1]');
      await app.run(900);
      expect(app.state.read(knowledgeQaProvider).single.answer, '后续回答 [1]');
      qa.stopStreaming();
      await app.run(500);
      expect(finished, 2);
      expect(qa.isBusy, isFalse);
      unawaited(ai.requests.last.close());
      await app.close();
    },
  );
}
