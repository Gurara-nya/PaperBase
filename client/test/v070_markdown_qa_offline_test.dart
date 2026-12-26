import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paper_base/data/local_backend.dart';
import 'package:paper_base/data/settings.dart';
import 'package:paper_base/data/store.dart';
import 'package:paper_base/model/model.dart';
import 'package:paper_base/state/state.dart';
import 'package:paper_base/widgets/academic_markdown.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';

import 'app.dart';
import 'support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  setUpAll(loadFonts);

  group('v0.7.0 AcademicMarkdown, Multi-turn Knowledge Q&A & Offline Pull', () {
    test('extractCitedIndices & beautifyInlineLatex parse citations and math', () {
      final cited = extractCitedIndices(
        '石蜡液膜夹带机制 [1] 与临界韦伯数实验 [2, 4] 及旋流综合对比 [5-7][9] 一致。',
      );
      expect(cited, equals({1, 2, 4, 5, 6, 7, 9}));

      final latex = beautifyInlineLatex(
        r'\dot{m}_{ent} \propto \frac{\rho_g u_g^2}{\sigma} \le 0.35',
      );
      expect(latex.contains(r'\frac'), isFalse);
      expect(latex.contains(r'\le'), isFalse);
      expect(latex.contains('≤'), isTrue);
      expect(latex.contains('ρ'), isTrue);
      expect(latex.contains('σ'), isTrue);
    });

    testWidgets(
      'AcademicMarkdown renders bold without raw asterisks, tables, and clickable citation badges',
      (tester) async {
        final app = await TestApp.open(tester);
        addTearDown(app.close);

        final paperF06 = Paper(
          id: 'F06',
          title: 'Paraffin droplet entrainment in hybrid rockets',
          authors: const ['Karabeyoglu, M. A.', 'Altman, D.'],
          year: 2002,
          venue: 'Journal of Propulsion and Power',
          file: 'papers/F06.pdf',
          pages: 14,
          summary: '建立了低熔点石蜡燃料液膜失稳与液滴夹带退移率理论模型。',
          addedAt: DateTime.utc(2026, 12, 26),
        );
        final curLib = app.state.read(libraryProvider);
        app.state.read(libraryProvider.notifier).replaceAll(
          curLib.copyWith(papers: {...curLib.papers, 'F06': paperF06}),
        );

        final citations = <int, AcademicCitation>{
          1: AcademicCitation(
            index: 1,
            paper: paperF06,
            summary: '液滴夹带速率与气相动压成正比，与液膜表面张力成反比。',
            passage: const Passage(
              paperId: 'F06',
              page: 6,
              section: 'III. Liquid Layer Instability',
              quote:
                  'Entrainment mass transfer scales directly with dynamic pressure and inversely with surface tension.',
            ),
          ),
        };

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: app.state,
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: Builder(
                builder: (context) => Center(
                  child: SizedBox(
                    width: 680,
                    child: AcademicMarkdown(
                      data:
                          '## 液膜失稳主导机理\n\n'
                          '实验表明 **剪切失稳夹带机制** 是退移率提升 3~4 倍的主因 [1]。\n\n'
                          '| 推进剂 | 退移率提升 |\n'
                          '| --- | --- |\n'
                          '| 纯石蜡 | **3.6x** [1] |',
                      citations: citations,
                      namesPaperInBadge: true,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Raw `**` markdown markers must be parsed away while bold text & badge appear
        expect(
          find.textContaining('**剪切失稳夹带机制**', findRichText: true),
          findsNothing,
        );
        expect(
          find.textContaining('剪切失稳夹带机制', findRichText: true),
          findsOneWidget,
        );
        expect(
          find.textContaining('液膜失稳主导机理', findRichText: true),
          findsOneWidget,
        );
        expect(find.text('[1 · F06]'), findsWidgets);
        expect(
          find.textContaining('推进剂', findRichText: true),
          findsOneWidget,
        );
      },
    );

    test(
      'KnowledgeQaNotifier supports multi-turn follow-up context and structured citations',
      () async {
        final capturedMessages = <List<dynamic>>[];
        final aiServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => aiServer.close(force: true));

        var turnCounter = 0;
        aiServer.listen((req) async {
          if (req.uri.path.endsWith('/chat/completions')) {
            final body =
                jsonDecode(await utf8.decoder.bind(req).join())
                    as Map<String, dynamic>;
            capturedMessages.add(body['messages'] as List<dynamic>);
            turnCounter++;
            final answer = turnCounter == 1
                ? '根据文献证据，**液膜剪切夹带**显著提升了石蜡退移率 [1]。'
                : '在上一轮结论基础上，引入**旋流氧化剂注入**可进一步增强壁面剪切 [1]。';
            req.response
              ..statusCode = 200
              ..headers.contentType = ContentType(
                'text',
                'event-stream',
                charset: 'utf-8',
              )
              ..add(
                utf8.encode(
                  'data: ${jsonEncode({
                    'choices': [
                      {
                        'delta': {'content': answer},
                      },
                    ],
                  })}\n\n'
                  'data: [DONE]\n\n',
                ),
              );
            await req.response.close();
          }
        });

        final tmpDir = await Directory.systemTemp.createTemp('pb_kqa_v070_');
        addTearDown(() => tmpDir.delete(recursive: true));
        final store = LibraryStore(tmpDir);
        final demo = demoBackend();

        final p1 = Paper(
          id: 'F06',
          title: 'Liquefying fuel regression rate modeling',
          authors: const ['Karabeyoglu, M. A.'],
          year: 2002,
          file: 'papers/F06.pdf',
          pages: 10,
          addedAt: DateTime.utc(2026, 12, 26),
        );
        final initialLib = Library(papers: {'F06': p1});
        final initialKb = const KnowledgeBase(
          items: [
            KnowledgeItem(
              id: 'F06#1',
              kind: KnowledgeKind.result,
              text: '石蜡液膜剪切夹带可令退移率较传统 HTPB 提高 3 至 4 倍，旋流注入进一步强化传热。',
              passage: Passage(
                paperId: 'F06',
                page: 4,
                section: 'Results',
                quote:
                    'Droplet entrainment increases regression rate by 3 to 4 times compared with classical polymeric fuels.',
              ),
              concepts: ['entrainment'],
            ),
          ],
        );

        late ProviderContainer container;
        final backend = LocalBackend(
          store: store,
          sample: demo,
          readSettings: () => container.read(settingsProvider),
          readLibrary: () => container.read(libraryProvider),
          initialKnowledge: initialKb,
        );

        container = ProviderContainer(
          overrides: [
            storeProvider.overrideWithValue(store),
            backendProvider.overrideWithValue(backend),
            savedLibraryProvider.overrideWithValue(initialLib),
            savedSettingsProvider.overrideWithValue(
              AppSettings(
                aiBaseUrl: 'http://127.0.0.1:${aiServer.port}/v1',
                aiQaModel: 'gpt-5.4',
                aiProxyMode: AiProxyMode.direct,
                qaThinkingLevel: AiThinkingLevel.off,
              ),
            ),
            savedAiApiKeyProvider.overrideWithValue('sk-test-local-v070'),
          ],
        );
        addTearDown(container.dispose);

        final notifier = container.read(knowledgeQaProvider.notifier);
        await notifier.ask('石蜡退移率提升机理');

        var turns = container.read(knowledgeQaProvider);
        expect(turns.length, 1);
        expect(turns.first.done, isTrue);
        expect(turns.first.error, isEmpty);
        expect(turns.first.answer, contains('**液膜剪切夹带**'));
        expect(turns.first.citations, isNotEmpty);
        expect(turns.first.citations.first.paper?.id, 'F06');
        expect(extractCitedIndices(turns.first.answer), contains(1));

        // Follow-up turn must forward Turn 1 in conversation history!
        await notifier.ask('旋流注入下有什么变化');
        turns = container.read(knowledgeQaProvider);
        expect(turns.length, 2);
        expect(turns[1].done, isTrue);
        expect(turns[1].answer, contains('**旋流氧化剂注入**'));
        expect(capturedMessages.length, 2);
        // Second OpenAI request has system + prior user + prior assistant + current user (>= 4 messages)
        expect(capturedMessages[1].length, greaterThanOrEqualTo(4));
      },
    );

    test(
      'pullAllForOffline(ignoreExistingCache: true) bypasses stale cache and operates 100% offline when disconnected',
      () async {
        final freshPdfBytes = utf8.encode(
          '%PDF-1.7\nFRESH_AUTHORITATIVE_NAS_PDF_CONTENT_V070\n%%EOF\n',
        );
        final freshSha = sha256.convert(freshPdfBytes).toString();
        const freshFullText =
            '=== 第 1 页 ===\n'
            '石蜡燃料在临界韦伯数 We > 12 时发生显著液膜失稳与液滴夹带。\n\n'
            '=== 第 2 页 ===\n'
            '实验测得在 Gox = 220 kg/(m2·s) 下平均退移率达到 3.85 mm/s。\n';

        var sawForcePdfQuery = false;
        var textEndpointCalls = 0;

        final nasServer = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          0,
        );

        nasServer.listen((req) async {
          final path = req.uri.path;
          if (path == '/api/v1/ping') {
            req.response
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..write(
                jsonEncode({
                  'ok': true,
                  'service': 'paperbase-nas',
                  'version': '0.7.0',
                  'protocol': 1,
                }),
              );
            await req.response.close();
            return;
          }
          if (path == '/api/v1/overview') {
            req.response
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..write(
                jsonEncode({
                  'ok': true,
                  'version': '0.7.0',
                  'stats': {'papers': 1, 'pdfs': 1, 'latest_seq': 88},
                }),
              );
            await req.response.close();
            return;
          }
          if (path == '/api/v1/stream/bootstrap') {
            req.response
              ..statusCode = 200
              ..headers.contentType = ContentType(
                'application',
                'x-ndjson',
                charset: 'utf-8',
              );
            final lines = [
              jsonEncode({'type': 'header', 'seq': 88, 'collections': []}),
              jsonEncode({
                'type': 'paper',
                'data': {
                  'id': 'F06',
                  'title': 'Authoritative Reconstructed Paraffin Study',
                  'authors': ['Karabeyoglu, M. A.'],
                  'year': 2002,
                  'file': 'papers/F06.pdf',
                  'bytes': freshPdfBytes.length,
                  'digest': freshSha,
                  'pages': 2,
                  'state': 'ready',
                  'summary': '在 Gox=220 下测得退移率 3.85 mm/s。',
                  'note': '## 核心发现\n临界韦伯数 We > 12 触发液滴夹带。',
                  'addedAt': '2026-12-26T10:00:00Z',
                },
              }),
              jsonEncode({
                'type': 'item',
                'data': {
                  'id': 'F06#1',
                  'paperId': 'F06',
                  'kind': 'result',
                  'text': 'Gox = 220 kg/(m2·s) 下平均退移率达到 3.85 mm/s。',
                  'quote':
                      '实验测得在 Gox = 220 kg/(m2·s) 下平均退移率达到 3.85 mm/s。',
                  'page': 2,
                  'section': 'Results',
                  'concepts': [],
                },
              }),
              jsonEncode({'type': 'done', 'seq': 88}),
            ];
            req.response.add(utf8.encode('${lines.join('\n')}\n'));
            await req.response.close();
            return;
          }
          if (path == '/api/v1/history') {
            req.response
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..write(jsonEncode({'history': []}));
            await req.response.close();
            return;
          }
          if (path == '/api/v1/papers/F06/pdf') {
            if (req.uri.queryParameters['force'] == '1') {
              sawForcePdfQuery = true;
            }
            req.response
              ..statusCode = 200
              ..headers.contentType = ContentType('application', 'pdf')
              ..headers.set(HttpHeaders.etagHeader, '"$freshSha"')
              ..headers.set('X-PaperBase-Sha256', freshSha)
              ..contentLength = freshPdfBytes.length
              ..add(freshPdfBytes);
            await req.response.close();
            return;
          }
          if (path == '/api/v1/papers/F06/text') {
            textEndpointCalls++;
            req.response
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..write(
                jsonEncode({
                  'paper_id': 'F06',
                  'pages': 2,
                  'text': freshFullText,
                }),
              );
            await req.response.close();
            return;
          }
          req.response.statusCode = 404;
          await req.response.close();
        });

        final tmpDir = await Directory.systemTemp.createTemp('pb_offline_v070_');
        addTearDown(() => tmpDir.delete(recursive: true));
        final store = LibraryStore(tmpDir);

        // Pre-seed a STALE local cached PDF & stale text to prove ignoreExistingCache=true overwrites both!
        final stalePdfFile = File(p.join(store.papers.path, 'F06.pdf'));
        await stalePdfFile.parent.create(recursive: true);
        await stalePdfFile.writeAsString('STALE_OLD_CACHED_PDF');

        final staleTxtFile = File(
          p.join(store.root.path, 'index', 'text', 'F06.txt'),
        );
        await staleTxtFile.parent.create(recursive: true);
        await staleTxtFile.writeAsString('=== 第 1 页 ===\n旧缓存残缺文本\n');

        final demo = demoBackend();
        late ProviderContainer container;
        final backend = LocalBackend(
          store: store,
          sample: demo,
          readSettings: () => container.read(settingsProvider),
          readLibrary: () => container.read(libraryProvider),
        );

        container = ProviderContainer(
          overrides: [
            storeProvider.overrideWithValue(store),
            backendProvider.overrideWithValue(backend),
            savedLibraryProvider.overrideWithValue(const Library()),
            savedSettingsProvider.overrideWithValue(
              AppSettings(
                autoIndex: false,
                nasEnabled: true,
                nasLanUrl: 'http://127.0.0.1:${nasServer.port}',
                nasToken: 'pbs_offline_pull_test_token',
              ),
            ),
          ],
        );
        addTearDown(container.dispose);

        final ok = await container
            .read(nasSyncProvider.notifier)
            .pullAllForOffline(ignoreExistingCache: true);
        expect(ok, isTrue);
        expect(sawForcePdfQuery, isTrue);
        expect(textEndpointCalls, 1);

        final syncStatus = container.read(nasSyncProvider);
        expect(syncStatus.offlinePulling, isFalse);
        expect(syncStatus.offlinePullDone, 1);
        expect(syncStatus.offlinePullTotal, 1);
        expect(syncStatus.offlinePullProgress, 1.0);

        // Verify disk files were overwritten with fresh NAS content
        expect(await stalePdfFile.readAsBytes(), equals(freshPdfBytes));
        expect(await staleTxtFile.readAsString(), equals(freshFullText));
        expect(
          await File(
            p.join(store.root.path, 'index', 'cache_meta.json'),
          ).exists(),
          isTrue,
        );

        // NOW SIMULATE TOTAL NETWORK DISCONNECTION (`断网`) while nasEnabled remains true!
        await nasServer.close(force: true);
        await store.flush();

        final offlinePaper = container.read(libraryProvider).papers['F06']!;
        expect(
          offlinePaper.title,
          'Authoritative Reconstructed Paraffin Study',
        );
        expect(offlinePaper.note, contains('We > 12'));

        final cacheMgr = container.read(pdfCacheManagerProvider);
        final stats = cacheMgr.summarize(
          container.read(libraryProvider).papers.values,
        );
        expect(stats.cachedCount, 1);
        expect(stats.textIndexedCount, 1);
        expect(cacheMgr.isLocallyCurrent(offlinePaper), isTrue);
        expect(cacheMgr.canOpen(offlinePaper), isTrue);

        // Opening the PDF in Reader returns a pure local PdfDocumentRefFile (0 network calls!)
        final readerRef = cacheMgr.readerRefOf(offlinePaper);
        expect(readerRef, isA<PdfDocumentRefFile>());

        // Offline local full-text search finds page-1 & page-2 passages with 0 network!
        final localPassages = await backend.findLocalTextPassages(
          offlinePaper,
          '临界韦伯数液膜失稳液滴夹带',
        );
        expect(localPassages, isNotEmpty);
        expect(localPassages.first.page, 1);
        expect(localPassages.first.quote, contains('We > 12'));
      },
    );
  });
}
