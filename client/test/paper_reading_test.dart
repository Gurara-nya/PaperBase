import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paper_base/data/local_backend.dart';
import 'package:paper_base/data/nas_http.dart';
import 'package:paper_base/data/openai_service.dart';
import 'package:paper_base/data/pdf_extractor.dart';
import 'package:paper_base/data/paper_reading.dart';
import 'package:paper_base/data/reading_answer.dart';
import 'package:paper_base/data/pdf_source.dart';
import 'package:paper_base/data/settings.dart';
import 'package:paper_base/data/store.dart';
import 'package:paper_base/model/model.dart';
import 'package:paper_base/state/state.dart';

import 'support.dart';

class _Nas extends NasHttpClient {
  _Nas(this.pages) : super(readSettings: () => const AppSettings());
  final List<String> pages;
  int calls = 0;

  @override
  Future<String?> fetchPaperFullText(String paperId) async {
    calls++;
    expect(paperId, 'Q42');
    return formatPagesText(pages);
  }

  @override
  Future<List<Passage>> searchFtsPassages(
    String query, {
    String paperId = '',
    int limit = 6,
  }) async => const [];
}

class _Model extends OpenAiService {
  final prompts = <String>[];
  bool rejectLong = false;

  @override
  Stream<String> streamCompletion({
    required OpenAiEndpoint endpoint,
    required List<Map<String, Object?>> messages,
    List<Map<String, Object?>> tools = const [],
    ToolCallBuffer? toolCalls,
    bool fastNoReasoning = false,
    AiThinkingLevel thinkingLevel = AiThinkingLevel.auto,
  }) async* {
    final prompt = messages.map((m) => m['content']).join('\n');
    prompts.add(prompt);
    if (rejectLong && prompts.length == 1) {
      throw const AiServiceException(
        AiFailureKind.badResponse,
        'context_length_exceeded',
        statusCode: 400,
      );
    }
    if (tools.isNotEmpty && messages.last['role'] != 'tool') {
      toolCalls!.add([
        {
          'index': 0,
          'id': 'located',
          'function': {
            'name': 'read_pages',
            'arguments': '{"paper_id":"Q42","pages":[5]}',
          },
        },
      ]);
      return;
    }
    final match = RegExp(r'\[(\d+)\] \(第 5 页\)').firstMatch(prompt);
    if (match == null) {
      yield '正文不可见';
      return;
    }
    yield '参考方法 [';
    yield '${match[1]}]';
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final paper = Paper(
    id: 'Q42',
    title: 'A new measurement',
    file: 'papers/not-downloaded.pdf',
    pages: 23,
    summary: '【待补全文 PDF】这是过期的题录',
    addedAt: DateTime.utc(2026),
  );
  final pages = List.generate(
    23,
    (i) =>
        "Page ${i + 1}. ${i == 4 ? 'The measurement used a calibrated probe.' : 'Observed data in English.'}",
  );
  const question = '这个方法是如何测量的？';

  Future<ProviderContainer> setup(
    _Nas nas,
    _Model ai, {
    bool local = false,
  }) async {
    final store = LibraryStore(scratch());
    addTearDown(nas.close);
    const settings = AppSettings(
      nasEnabled: true,
      nasLanUrl: 'http://localhost',
      nasToken: 'fixture',
    );
    final library = Library(papers: {paper.id: paper});
    if (local) {
      final pdf = File(pdfPathOf(paper, store)!);
      await pdf.create(recursive: true);
    }
    final backend = await LocalBackend.open(
      store,
      demoBackend(),
      pdfReader: local ? (_, _) async => pages : null,
      readSettings: () => settings,
      readLibrary: () => library,
    );
    final state = ProviderContainer(
      overrides: [
        storeProvider.overrideWithValue(store),
        backendProvider.overrideWithValue(backend),
        savedSettingsProvider.overrideWithValue(settings),
        savedLibraryProvider.overrideWithValue(library),
        savedAiApiKeyProvider.overrideWithValue('test-only'),
        openAiServiceProvider.overrideWithValue(ai),
        nasHttpClientProvider.overrideWithValue(nas),
      ],
    );
    addTearDown(state.dispose);
    addTearDown(store.flush);
    return state;
  }

  test('a Chinese question on a remote English PDF with no knowledge hits reads only requested pages, then uses its offline copy', () async {
    final nas = _Nas(pages);
    final model = _Model();
    final state = await setup(nas, model);
    final chat = state.read(chatProvider('Q42').notifier);
    await chat.ask(question);
    final answer = state.read(chatProvider('Q42')).single;
    expect(answer.error, isEmpty);
    expect(nas.calls, 1);
    for (final page in pages) {
      expect(model.prompts.first, isNot(contains(page)));
      expect(model.prompts.last.contains(page), page == pages[4]);
    }
    expect(model.prompts.first, isNot(contains('待补全文')));
    expect(answer.answer, '参考方法 [1]');
    expect(answer.actor, contains('正文 第 5 页'));
    final saved = state.read(paperQaProvider('Q42')).single;
    expect(saved.passages.single.page, 5);
    expect(saved.passages.single.quote, pages[4]);
    expect(
      await textCacheFile(state.read(storeProvider), 'Q42').exists(),
      isTrue,
    );
    await chat.ask('再解释一下');
    expect(nas.calls, 1);
    expect(model.prompts.last, contains(pages[4]));
  });

  test('the library can read an explicitly named paper and respects collection filters', () async {
    final nas = _Nas(pages);
    final model = _Model();
    final state = await setup(nas, model);
    final qa = state.read(knowledgeQaProvider.notifier);
    await qa.ask('Q42是怎么测量的？', collections: const ['elsewhere']);
    expect(nas.calls, 0);
    expect(model.prompts, isEmpty);
    await qa.ask('Q42是怎么测量的？');
    expect(nas.calls, 1);
    final turn = state.read(knowledgeQaProvider).last;
    expect(turn.error, isEmpty);
    expect(turn.answer, '参考方法 [1]');
    expect(turn.citations.single.passage.page, 5);
    expect(turn.citations.single.paper?.id, 'Q42');
    await qa.ask('这篇还讲了什么？');
    expect(model.prompts.last, contains(pages[4]));
    expect(model.prompts.last, isNot(contains(pages[22])));
    expect(nas.calls, 1);
    expect(model.prompts.length, 4);
  });

  test('a local PDF is extracted once without querying NAS or waiting for knowledge', () async {
    final nas = _Nas(const []);
    final model = _Model();
    final state = await setup(nas, model, local: true);
    await state.read(chatProvider('Q42').notifier).ask(question);
    expect(nas.calls, 0);
    expect(model.prompts.last, contains(pages[4]));
    expect(
      await textCacheFile(state.read(storeProvider), 'Q42').readAsString(),
      formatPagesText(pages),
    );
  });

  test('a provider length rejection retries with bounded excerpts, retaining an explicitly requested page', () async {
    final many = List.generate(
      23,
      (i) => 'Page ${i + 1}. ${"Long paper content. " * 148}',
    );
    final nas = _Nas(many);
    final model = _Model()..rejectLong = true;
    final state = await setup(nas, model);
    await state.read(chatProvider('Q42').notifier).ask('解释第 5 页');
    expect(model.prompts.length, 2);
    expect(model.prompts.first.length, lessThan(3500));
    expect(model.prompts.last.length, lessThan(19000));
    expect(model.prompts.last, contains('Page 5.'));
    final turn = state.read(chatProvider('Q42')).single;
    expect(turn.actor, contains('文字选段'));
    expect(turn.answer, '参考方法 [1]');
    expect(turn.passages.single.page, 5);
  });

  test('sparse physical page numbers survive full-text loading and blank pages are not counted', () async {
    final data = parsePagesText(
      '=== 第 1 页 ===\r\nFirst\r\n=== 第 5 页 ===\r\nMeasurement\r\n',
    );
    expect(data, ['First', '', '', '', 'Measurement']);
    final model = _Model();
    final state = await setup(_Nas(data), model);
    await state.read(chatProvider('Q42').notifier).ask(question);
    final turn = state.read(chatProvider('Q42')).single;
    expect(turn.actor, contains('正文 第 5 页'));
    expect(turn.passages.single.page, 5);
    expect(parsePagesText('=== 第 9999999999 页 ===\nMalformed'), isEmpty);
  });

  test('missing text reports metadata only without inventing a missing upload or OCR problem', () async {
    final model = _Model();
    final state = await setup(_Nas(['', '', ' ']), model);
    await state.read(chatProvider('Q42').notifier).ask(question);
    expect(state.read(chatProvider('Q42')).single.actor, contains('仅题录'));
    expect(model.prompts.first, isNot(contains('待补全文')));
    expect(model.prompts.last, isNot(contains('提示用户先提取全文')));
  });

  test('compact citations stay anchored, without rewriting formulas, code or links', () {
    final sources = List.generate(
      156,
      (i) => Passage(paperId: 'Q42', page: i + 1, quote: 'Page $i'),
    );
    const raw = r'''用 [120][8, 10] 或 [8-10]。`a[4]` 和 \( x[2] \)，$p[4]$。
\[
x[88]
\]
```python
arr[5]
```
[1](https://example.com) 再看 [120]。''';
    final answer = resolveReadingCitations(raw, sources, '全文');
    expect(answer.passages.map((p) => p.page), [120, 8, 10, 9]);
    expect(answer.text, contains('用 [1][2][3] 或 [2][4][3]'));
    expect(answer.text, contains(r'`a[4]` 和 \( x[2] \)，$p[4]$'));
    expect(answer.text, contains('x[88]'));
    expect(answer.text, contains('arr[5]'));
    expect(answer.text, contains('[1](https://example.com) 再看 [1]'));
  });

  test('long papers select across the document and keep original offsets including Unicode', () {
    final data = List.generate(
      180,
      (i) => '${"a" * 999}𝛼😀 section $i. ${"measurement. " * 30}',
    );
    final doc = PaperReading(paper, data);
    final result = doc.select('第 136 页讲了什么？');
    expect(result.label, contains('正文选段'));
    expect(result.passages.any((p) => p.page == 136), isTrue);
    expect(
      result.passages.fold<int>(0, (total, p) => total + p.quote.length + 64),
      lessThanOrEqualTo(PaperReading.normalBudget),
    );
    for (final p in result.passages) {
      expect(data[p.page - 1].startsWith(p.quote, p.at!), isTrue);
      expect(String.fromCharCodes(p.quote.runes), p.quote);
      expect(p.quote.codeUnitAt(p.quote.length - 1) & 0xfc00, isNot(0xd800));
    }
  });
  test('long papers use bilingual concepts and glossary locally, even before annotation', () {
    final data = List.generate(75, (i) => '${"Filler. " * 82} $i');
    data[38] =
        'The sensor recorded molecular diffusion at the interface. ${data[38]}';
    data[55] = 'Spectroscopy was used for validation. ${data[55]}';
    final reading = PaperReading(
      paper,
      data,
      knowledge: const KnowledgeBase(
        concepts: [
          Concept(
            id: 'c-diffusion',
            name: '扩散',
            english: 'molecular diffusion',
            aliases: ['分子扩散'],
          ),
        ],
      ),
      glossary: const [GlossaryEntry('spectroscopy', '光谱学')],
    );
    final selected = reading.select('文中的分子扩散和光谱学', budget: 6000);
    expect(selected.passages.map((p) => p.page), containsAll([39, 56]));
  });
}
