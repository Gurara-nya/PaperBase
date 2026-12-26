import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:paper_base/data/agent_config.dart';
import 'package:paper_base/data/agent_workspace.dart';
import 'package:paper_base/data/backend.dart';
import 'package:paper_base/data/local_backend.dart';
import 'package:paper_base/data/lumina_bridge.dart';
import 'package:paper_base/data/mcp_server.dart';
import 'package:paper_base/data/metadata_lookup.dart';
import 'package:paper_base/data/pdf_extractor.dart';
import 'package:paper_base/data/settings.dart';
import 'package:paper_base/model/model.dart';
import 'package:paper_base/state/state.dart';
import 'package:path/path.dart' as p;

import 'support.dart';

Future<({int status, Json? json})> _postJson(
  int port,
  String path,
  Object body, {
  String? token,
  String? origin,
}) async {
  final client = HttpClient();
  try {
    final req = await client.post('127.0.0.1', port, path);
    req.headers.contentType = ContentType.json;
    if (token != null) {
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    }
    if (origin != null) {
      req.headers.set('Origin', origin);
    }
    req.add(utf8.encode(jsonEncode(body)));
    final res = await req.close();
    final text = await utf8.decodeStream(res);
    return (
      status: res.statusCode,
      json: text.isEmpty
          ? null
          : (jsonDecode(text) as Map).cast<String, dynamic>(),
    );
  } finally {
    client.close(force: true);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('MetadataLookup (Crossref & arXiv)', () {
    test('parses Crossref DOI metadata and strips JATS/XML tags', () async {
      final lookup = MetadataLookup(
        fetch: (uri, _) async {
          expect(uri.host, 'api.crossref.org');
          expect(uri.path, contains('10.1016%2Fj.combust.2024.01'));
          return (
            status: 200,
            body: jsonEncode({
              'message': {
                'DOI': '10.1016/j.combust.2024.01',
                'type': 'journal-article',
                'title': ['Droplet <i>Entrainment</i> &amp; Film Stability'],
                'author': [
                  {'given': 'Mei', 'family': 'Lin'},
                  {'given': 'Hao', 'family': 'Chen'},
                ],
                'published-print': {
                  'date-parts': [
                    [2024, 5],
                  ],
                },
                'container-title': ['Combustion and Flame'],
                'volume': '260',
                'issue': '2',
                'page': '112-125',
                'abstract':
                    '<jats:p>We measured <jats:italic>entrainment</jats:italic> onset.</jats:p>',
              },
            }),
          );
        },
      );
      final asked = paper('p1', title: '10.1016/j.combust.2024.01').copyWith(
        doi: 'https://doi.org/10.1016/j.combust.2024.01',
      );
      final found = await lookup.lookUp(asked);
      expect(found, isNotNull);
      expect(found!.id, 'p1');
      expect(found.title, 'Droplet Entrainment & Film Stability');
      expect(found.authors, ['Mei Lin', 'Hao Chen']);
      expect(found.year, 2024);
      expect(found.venue, 'Combustion and Flame');
      expect(found.abstract, 'We measured entrainment onset.');
    });

    test('parses arXiv Atom feed and respects disabled toggle', () async {
      final lookup = MetadataLookup(
        fetch: (uri, _) async {
          if (uri.queryParameters['id_list'] == '9999.99999') {
            return (status: 200, body: '<feed></feed>');
          }
          return (
            status: 200,
            body: '''
<feed xmlns="http://www.w3.org/2005/Atom">
  <entry>
    <id>http://arxiv.org/abs/2501.01234v2</id>
    <published>2025-01-03T00:00:00Z</published>
    <title>  Passage Granularity in Local Review </title>
    <summary>Verbatim quote checking prevents hallucination.</summary>
    <author><name>Ana Ruiz</name></author>
  </entry>
</feed>''',
          );
        },
      );
      final found = await lookup.lookUp(
        paper('p2', arxiv: 'arXiv:2501.01234v2'),
      );
      expect(found, isNotNull);
      expect(found!.title, 'Passage Granularity in Local Review');
      expect(found.authors, ['Ana Ruiz']);
      expect(found.year, 2025);
      expect(await lookup.lookUp(paper('p3', arxiv: '9999.99999')), isNull);
      await expectLater(
        lookup.lookUp(paper('p2', arxiv: '2501.01234'), enabled: false),
        throwsA(isA<BackendMissing>()),
      );
    });
  });

  group('LocalBackend external-Agent file protocol & inbox hot-reload', () {
    test(
      'extracts local page text, generates AGENTS.md & manifest.json, verifies inbox quotes, and reuses SHA-256 cache',
      () async {
        final home = scratch();
        Directory(p.join(home.path, 'papers')).createSync(recursive: true);
        File(p.join(home.path, 'papers', 'p-new.pdf')).writeAsStringSync('%PDF');
        File(p.join(home.path, 'papers', 'p-twin.pdf')).writeAsStringSync('%PDF');
        File(p.join(home.path, 'papers', 'p-scan.pdf')).writeAsStringSync('%PDF');

        final cited = paper(
          'p-old',
          title: 'Earlier Burner Study',
          authors: const ['Mei Lin'],
          year: 2024,
          state: IndexState.ready,
        );
        final target = paper(
          'p-new',
          title: 'Liquid Film Drainage',
          file: 'papers/p-new.pdf',
          digest: 'sha256-same-content',
        );
        final scan = paper(
          'p-scan',
          file: 'papers/p-scan.pdf',
          digest: 'sha256-scan',
        );
        final ms = paper(
          'm-draft',
          title: 'My Draft Manuscript',
          kind: PaperKind.manuscript,
          file: 'papers/p-new.pdf',
        );

        final container = stateOver(
          libraryOf([cited, target, scan, ms]),
          folder: home,
          settings: const AppSettings(autoIndex: false, onlineLookup: false),
        );
        final store = container.store;

        final backend = await LocalBackend.open(
          store,
          demoBackend(),
          readSettings: () => container.read(settingsProvider),
          readLibrary: () => container.library,
          onKnowledgeChanged: () =>
              container.read(knowledgeRevisionProvider.notifier).bump(),
          onExternalSync: ({
            learned = const [],
            markedReady = const [],
            highlights = const [],
            reviews = const [],
            notes = const [],
          }) {
            if (learned.isNotEmpty) container.edits.learn(learned);
            if (markedReady.isNotEmpty) {
              container.edits.editPapers(
                markedReady,
                (own) => own.copyWith(state: IndexState.ready, stateNote: ''),
              );
            }
            for (final r in reviews) {
              container.edits.putReview(r);
            }
            for (final n in notes) {
              container.read(pendingNotesProvider.notifier).add(n);
            }
          },
          pdfReader: (p, _) async => p.id == 'p-scan'
              ? const ['   ']
              : const [
                  'Liquid Film Drainage. As shown by Lin et al. (2024), optical access is essential.',
                  '3 Results\nLiquid drainage accounted for 14% of the total mass loss. Tests were repeatable.',
                ],
        );

        // 1. Scan without text layer fails with clear OCR message.
        await expectLater(
          backend.index(scan),
          emitsThrough(
            emitsError(
              isA<BackendMissing>().having(
                (e) => e.message,
                'message',
                contains('OCR'),
              ),
            ),
          ),
        );

        // 2. Local PDF prep extracts `index/text/p-new.txt`, detects citation of Lin 2024,
        //    and leaves paper in `waiting` ready for external Agent extraction without looping.
        expect(backend.canIndex(target), isTrue);
        final prepEvents = await backend.index(target).toList();
        expect(prepEvents.last.state, IndexState.waiting);
        expect(backend.canIndex(target), isFalse, reason: 'no infinite queue loop');
        expect(textCacheFile(store, 'p-new').existsSync(), isTrue);

        for (final news in prepEvents.expand((e) => e.read)) {
          container.edits.learn([news]);
        }
        expect(
          container.library.papers['p-new']!.mentions.map((m) => m.paperId),
          contains('p-old'),
        );

        // 3. Write AGENTS.md & manifest.json so external Agents know exact file locations.
        await AgentWorkspace.writeManifestAndGuide(
          store: store,
          library: container.library,
          settings: container.read(settingsProvider),
          ownKnowledge: backend.ownKnowledge,
        );
        final guideText = AgentWorkspace.agentsGuideFile(store).readAsStringSync();
        expect(guideText, contains('p-new'));
        expect(guideText, contains('m-draft'));
        final manifest = jsonDecode(
          AgentWorkspace.manifestFile(store).readAsStringSync(),
        ) as Map<String, dynamic>;
        expect((manifest['pending_papers'] as List), isNotEmpty);
        expect((manifest['manuscripts'] as List), hasLength(1));

        // 4. External Agent drops JSON into `index/inbox/` (with one real quote & one fabricated quote + a review).
        final inboxFile = File(
          p.join(AgentWorkspace.inboxDir(store).path, 'agent_batch.json'),
        );
        inboxFile.writeAsStringSync(
          jsonEncode({
            'papers': [
              {
                'paper_id': 'p-new',
                'summary': '测量了常压下石蜡液膜排液份额。',
                'concepts': [
                  {
                    'id': 'k-drainage',
                    'name': '排液',
                    'english': 'liquid drainage',
                    'definition': '未气化即流出燃面的液态燃料',
                  },
                ],
                'items': [
                  {
                    'kind': 'result',
                    'text': '液膜排液约占总质量损失的 14%。',
                    'quote':
                        'Liquid drainage accounted for 14% of the total mass loss.',
                    'page': 1, // off-by-one: actually on page 2!
                    'section': '3 Results',
                    'concepts': ['k-drainage'],
                  },
                  {
                    'kind': 'result',
                    'text': '编造的句子应当被剔除',
                    'quote': 'This sentence does not exist anywhere in the PDF.',
                    'page': 2,
                  },
                ],
              },
            ],
            'reviews': [
              {
                'manuscript_id': 'm-draft',
                'title': 'Codex 外部审稿',
                'agent': 'Codex',
                'findings': [
                  {
                    'verdict': 'contradicted',
                    'severity': 'major',
                    'title': '排液比例与实测不符',
                    'page': 1,
                    'quote': 'Drainage is negligible.',
                    'comment': '与库内实测 14% 矛盾。',
                    'evidence': [
                      {
                        'paper_id': 'p-new',
                        'stance': 'refutes',
                        'page': 2,
                        'quote':
                            'Liquid drainage accounted for 14% of the total mass loss.',
                      },
                    ],
                  },
                ],
              },
            ],
          }),
        );

        final consumed = await backend.reloadExternalChanges();
        expect(consumed, 2);
        expect(inboxFile.existsSync(), isFalse, reason: 'moved to inbox/done/');
        expect(container.library.papers['p-new']!.state, IndexState.ready);
        expect(container.library.papers['p-new']!.summary, contains('排液份额'));

        final items = [
          for (final item in backend.ownKnowledge.items)
            if (item.passage.paperId == 'p-new') item,
        ];
        expect(items, hasLength(1), reason: 'fabricated quote dropped');
        expect(items.single.passage.page, 2, reason: 'page corrected to 2');
        expect(container.library.reviews.single.title, 'Codex 外部审稿');

        // 5. Twin paper with identical SHA-256 reuses cached digest immediately!
        final twin = paper(
          'p-twin',
          file: 'papers/p-twin.pdf',
          digest: 'sha256-same-content',
        );
        final twinEvents = await backend.index(twin).toList();
        expect(twinEvents.last.state, IndexState.ready);
      },
    );
  });

  group('Lumina PDF bidirectional annotation interop', () {
    test(
      'parses /LuminaData JSON annotations from PDF bytes, maps colors, locates offsets, and syncs live edits/deletions',
      () {
        final pages = [
          '1 Introduction\nParaffin fuels form an unstable melt layer.',
          '3 Results\nEntrainment accounts for 42% of the total regression rate.',
        ];
        final luminaMarkup = jsonEncode({
          'kind': 'textMarkup',
          'id': 'ann-1',
          'pageNumber': 2,
          'colorValue': 0xFF4ADE80, // green -> PaperBase color 1
          'opacity': 0.35,
          'createdAt': '2026-12-26T01:00:00.000Z',
          'comment': '关键夹带占比数据',
          'markupKind': 'highlight',
          'rects': [
            {'l': 0.1, 't': 0.2, 'r': 0.8, 'b': 0.24},
          ],
          'quotedText':
              'Entrainment accounts for 42% of the total regression rate.',
        });
        final luminaShape = jsonEncode({
          'kind': 'shape',
          'id': 'ann-2',
          'pageNumber': 1,
          'colorValue': 0xFFFB7185, // pink/red -> PaperBase color 3
          'opacity': 1.0,
          'createdAt': '2026-12-26T01:05:00.000Z',
          'comment': '图 1 回流区位置',
        });
        final escaped1 = luminaMarkup
            .replaceAll(r'\', r'\\')
            .replaceAll('(', r'\(')
            .replaceAll(')', r'\)');
        final hex2 = utf8
            .encode(luminaShape)
            .map((b) => b.toRadixString(16).padLeft(2, '0'))
            .join();

        final pdfBytes = Uint8List.fromList(
          utf8.encode(
            '%PDF-1.7\n'
            '10 0 obj << /Type /Annot /Subtype /Highlight /NM (lumina-ann-1) /LuminaData ($escaped1) >> endobj\n'
            '11 0 obj << /Type /Annot /Subtype /Square /NM (lumina-ann-2) /LuminaData <$hex2> >> endobj\n'
            '%%EOF\n%Lumina-Revision-SHA256 ${'0' * 64}\n',
          ),
        );

        final parsed = LuminaBridge.extractEmbeddedHighlightsFromBytes(
          pdfBytes,
          paperId: 'p-1',
          pages: pages,
        );
        expect(parsed, hasLength(2));
        expect(parsed.first.id, 'lumina-ann-1');
        expect(parsed.first.page, 2);
        expect(parsed.first.color, 1, reason: 'green mapped to index 1');
        expect(parsed.first.note, '关键夹带占比数据');
        expect(parsed.first.at, greaterThan(0));
        expect(parsed.last.id, 'lumina-ann-2');
        expect(parsed.last.color, 3, reason: 'pink/red mapped to index 3');

        // Verify syncEmbeddedHighlights preserves native highlights while updating/removing Lumina ones.
        final container = stateOver(
          libraryOf(
            [paper('p-1', digest: 'old-sha')],
            highlights: [
              Highlight(
                id: 'h-native',
                paperId: 'p-1',
                page: 1,
                quote: 'Paraffin fuels form an unstable melt layer.',
                createdAt: DateTime(2026, 12, 25),
              ),
            ],
          ),
        );
        final added = container.edits.syncEmbeddedHighlights(
          'p-1',
          parsed,
          newDigest: 'new-sha',
          newBytes: pdfBytes.length,
          replaceExistingEmbedded: true,
        );
        expect(added, 2);
        expect(container.library.papers['p-1']!.digest, 'new-sha');
        expect(container.library.highlights, hasLength(3));

        // Simulating eraser in Lumina PDF removing ann-2:
        final afterErase = container.edits.syncEmbeddedHighlights(
          'p-1',
          [parsed.first],
          replaceExistingEmbedded: true,
        );
        expect(afterErase, 1);
        expect(
          container.library.highlights.map((h) => h.id),
          ['h-native', 'lumina-ann-1'],
        );
      },
    );
  });

  group('PaperMcpServer Streamable HTTP with file paths & save_paper_knowledge', () {
    setUp(() => HttpOverrides.global = null);

    test(
      'exposes local file paths to external Agents and accepts save_paper_knowledge, add_note & submit_review',
      () async {
        final (key: writerKey, secret: writerSecret) = mintKey('External Agent', {
          ...AgentScope.values,
        });
        final home = scratch();
        Directory(p.join(home.path, 'papers')).createSync(recursive: true);
        File(p.join(home.path, 'papers', 'p-1.pdf')).writeAsStringSync('%PDF');

        final work = paper(
          'p-1',
          title: 'Paraffin Film Regression',
          file: 'papers/p-1.pdf',
          state: IndexState.waiting,
          note: '原有笔记',
        );
        final ms = paper(
          'm-1',
          title: 'Draft',
          kind: PaperKind.manuscript,
        );

        final container = stateOver(
          libraryOf([work, ms], keys: [writerKey]),
          folder: home,
        );
        final store = container.store;
        final backend = LocalBackend(
          store: store,
          sample: demoBackend(),
          readSettings: () => container.read(settingsProvider),
          readLibrary: () => container.library,
          onKnowledgeChanged: () =>
              container.read(knowledgeRevisionProvider.notifier).bump(),
          onExternalSync: ({
            learned = const [],
            markedReady = const [],
            highlights = const [],
            reviews = const [],
            notes = const [],
          }) {
            if (learned.isNotEmpty) container.edits.learn(learned);
            if (markedReady.isNotEmpty) {
              container.edits.editPapers(
                markedReady,
                (own) => own.copyWith(state: IndexState.ready, stateNote: ''),
              );
            }
          },
          pdfReader: (_, _) async => const [
            'Results\nEntrainment accounts for 42% of the total regression rate.',
          ],
        );
        addTearDown(backend.stopWatchingIndex);

        final server = PaperMcpServer(
          store: store,
          readLibrary: () => container.library,
          readSettings: () => container.read(settingsProvider),
          readBackend: () => backend,
          loadPages: backend.loadPages,
          onCall: (call) => container.read(callsProvider.notifier).add(call),
          onPendingNote: (note) =>
              container.read(pendingNotesProvider.notifier).add(note),
          onExternalReview: (task) => container.edits.putReview(task),
          onStatus: (status) =>
              container.read(agentServiceProvider.notifier).update(status),
        );
        addTearDown(server.stop);

        await server.sync(enabled: true, port: 0);
        final port = server.boundPort!;

        // 1. list_papers exposes library_root, agents_guide, pdf_path, and text_path!
        final listRes = await _postJson(
          port,
          '/mcp',
          {
            'jsonrpc': '2.0',
            'id': 1,
            'method': 'tools/call',
            'params': {
              'name': 'list_papers',
              'arguments': {'state': 'waiting'},
            },
          },
          token: writerSecret,
        );
        final listData =
            (listRes.json!['result']['structuredContent'] as Map)
                .cast<String, dynamic>();
        expect(listData['library_root'], store.root.path);
        final listedPaper = ((listData['papers'] as List).single as Map);
        expect(listedPaper['pdf_path'], contains('p-1.pdf'));
        expect(listedPaper['text_path'], contains('p-1.txt'));

        // 2. External Agent writes extracted knowledge back via save_paper_knowledge!
        final saveRes = await _postJson(
          port,
          '/mcp',
          {
            'jsonrpc': '2.0',
            'id': 2,
            'method': 'tools/call',
            'params': {
              'name': 'save_paper_knowledge',
              'arguments': {
                'paper_id': 'p-1',
                'summary': '常压下夹带占总退移率 42%。',
                'items': [
                  {
                    'kind': 'result',
                    'text': '夹带占总退移率的 42%。',
                    'quote':
                        'Entrainment accounts for 42% of the total regression rate.',
                    'page': 1,
                  },
                ],
              },
            },
          },
          token: writerSecret,
        );
        expect(
          saveRes.json!['result']['structuredContent']['verified_items'],
          1,
        );
        expect(container.library.papers['p-1']!.state, IndexState.ready);

        // 3. add_note & submit_review strictly strip fabricated quotes!
        final noteRes = await _postJson(
          port,
          '/mcp',
          {
            'jsonrpc': '2.0',
            'id': 3,
            'method': 'tools/call',
            'params': {
              'name': 'add_note',
              'arguments': {
                'paper_id': 'p-1',
                'text': '核对液膜夹带比例',
                'passages': [
                  {
                    'page': 1,
                    'quote':
                        'Entrainment accounts for 42% of the total regression rate.',
                  },
                  {
                    'page': 1,
                    'quote': 'Fabricated quote that does not exist anywhere.',
                  },
                ],
              },
            },
          },
          token: writerSecret,
        );
        expect(
          noteRes.json!['result']['structuredContent']['verified_passages'],
          1,
        );
        expect(container.read(pendingNotesProvider).single.passages.length, 1);

        final revRes = await _postJson(
          port,
          '/mcp',
          {
            'jsonrpc': '2.0',
            'id': 4,
            'method': 'tools/call',
            'params': {
              'name': 'submit_review',
              'arguments': {
                'manuscript_id': 'm-1',
                'title': '稿件引文校验',
                'findings': [
                  {
                    'verdict': 'supported',
                    'severity': 'note',
                    'title': '真实引文保留，虚构引文剔除',
                    'page': 1,
                    'quote': '草稿原句',
                    'comment': '核查结果',
                    'evidence': [
                      {
                        'paper_id': 'p-1',
                        'page': 1,
                        'stance': 'supports',
                        'quote':
                            'Entrainment accounts for 42% of the total regression rate.',
                      },
                      {
                        'paper_id': 'p-1',
                        'page': 1,
                        'stance': 'supports',
                        'quote':
                            'Completely hallucinated sentence never in PDF.',
                      },
                    ],
                  },
                ],
              },
            },
          },
          token: writerSecret,
        );
        expect(
          revRes.json!['result']['structuredContent']['findings_count'],
          1,
        );
        final recordedReview = container.library.reviews.single;
        expect(recordedReview.findings.single.evidence.length, 1);
        expect(
          recordedReview.findings.single.evidence.single.passage.quote,
          contains('42%'),
        );
      },
    );
  });

  group('v0.3.0 manuscript pre-extraction, batch slicing & two-way Lumina sync', () {
    test(
      'auto-extracts manuscript page text in manifest, slices 100+ pending batches, and round-trips pb- highlights & erased Lumina revisions',
      () async {
        final home = scratch();
        Directory(p.join(home.path, 'papers')).createSync(recursive: true);
        for (var i = 1; i <= 12; i++) {
          File(p.join(home.path, 'papers', 'p-$i.pdf')).writeAsStringSync('%PDF');
        }
        File(p.join(home.path, 'papers', 'm-draft.pdf')).writeAsStringSync('%PDF');

        final papers = [
          for (var i = 1; i <= 12; i++)
            paper(
              'p-$i',
              title: 'Paper Number $i',
              file: 'papers/p-$i.pdf',
              collections: i <= 7 ? const ['c-prop'] : const [],
            ),
          paper(
            'm-draft',
            title: 'Draft Manuscript',
            kind: PaperKind.manuscript,
            file: 'papers/m-draft.pdf',
          ).copyWith(pages: 0),
        ];

        final nativeHighlight = Highlight(
          id: 'h-native-1',
          paperId: 'p-1',
          page: 1,
          quote: 'Entrainment dominates liquid film mass loss.',
          color: 0,
          note: 'PaperBase 内置批注',
          createdAt: DateTime(2026, 12, 26, 10),
        );

        final container = stateOver(
          libraryOf(
            papers,
            collections: const [
              Collection(id: 'c-prop', name: '推进剂退移', color: 1),
            ],
            highlights: [nativeHighlight],
          ),
          folder: home,
        );
        final store = container.store;

        // 1. writeManifestAndGuide auto-extracts `index/text/m-draft.txt`!
        await AgentWorkspace.writeManifestAndGuide(
          store: store,
          library: container.library,
          settings: const AppSettings(autoIndex: false),
          ownKnowledge: const KnowledgeBase(),
          pdfReader: (_, _) async => const ['Page 1 of draft', 'Page 2 of draft'],
        );
        final manifest = jsonDecode(
          AgentWorkspace.manifestFile(store).readAsStringSync(),
        ) as Map<String, dynamic>;
        final msEntry = (manifest['manuscripts'] as List).single as Map;
        expect(msEntry['id'], 'm-draft');
        expect(msEntry['text_extracted'], isTrue);
        expect(msEntry['pages'], 2);

        // 2. Batch task slicing splits 12 pending papers into 3 collision-free batches of 5.
        final allPending = AgentWorkspace.pendingPapersOf(
          library: container.library,
          ownKnowledge: const KnowledgeBase(),
        );
        expect(allPending.length, 12);
        final scopedPending = AgentWorkspace.pendingPapersOf(
          library: container.library,
          ownKnowledge: const KnowledgeBase(),
          collectionId: 'c-prop',
        );
        expect(scopedPending.length, 7);

        final exported = await AgentWorkspace.exportBatchFiles(
          store: store,
          pending: allPending,
          batchSize: 5,
        );
        expect(exported.batchCount, 3);
        expect(
          File(p.join(exported.folder.path, 'batch_001.md')).existsSync(),
          isTrue,
        );
        expect(
          File(p.join(exported.folder.path, 'batch_003.md')).existsSync(),
          isTrue,
        );
        final batchesIdx = jsonDecode(
          File(p.join(exported.folder.path, 'batches_index.json'))
              .readAsStringSync(),
        ) as Map<String, dynamic>;
        expect(batchesIdx['total_batches'], 3);

        // 3. Outbound PaperBase -> Lumina marks & inbound `pb-` round-trip update!
        final outbound = LuminaBridge.serializeNativeMarks([nativeHighlight]);
        expect(outbound.single['id'], 'pb-h-native-1');
        expect(
          outbound.single['quote'],
          'Entrainment dominates liquid film mass loss.',
        );

        final roundTripPdf = Uint8List.fromList(
          utf8.encode('''%PDF-1.4
1 0 obj << /Type /Catalog >> endobj
%%EOF
%Lumina-Revision-SHA256 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
9 0 obj
<< /Type /Annot /Subtype /Highlight /LuminaData ({"kind":"textMarkup","id":"pb-h-native-1","pageNumber":1,"colorValue":4285841660,"quotedText":"Entrainment dominates liquid film mass loss.","comment":"在 Lumina PDF 中补充了批注"}) >>
endobj
trailer << /LuminaBase 42 >>
%%EOF'''),
        );
        final parsedBack = LuminaBridge.extractEmbeddedHighlightsFromBytes(
          roundTripPdf,
          paperId: 'p-1',
          pages: const ['Entrainment dominates liquid film mass loss.'],
        );
        expect(parsedBack.single.id, 'h-native-1');
        final changed = container.edits.syncEmbeddedHighlights(
          'p-1',
          parsedBack,
          replaceExistingEmbedded: true,
        );
        expect(changed, 1);
        // Updated in-place on original `h-native-1`, zero duplicate created!
        expect(container.library.highlights.length, 1);
        expect(
          container.library.highlights.single.note,
          '在 Lumina PDF 中补充了批注',
        );

        // 4. If Lumina PDF later removes all marks (`removeLumina` appends a
        //    clean revision without `/LuminaData` or `/LuminaBase`), older
        //    revision marks do NOT resurrect!
        final revertedPdf = Uint8List.fromList([
          ...roundTripPdf,
          ...utf8.encode('\n10 0 obj << /Annots [] >> endobj\ntrailer << >>\n%%EOF\n'),
        ]);
        final afterRevert = LuminaBridge.extractEmbeddedHighlightsFromBytes(
          revertedPdf,
          paperId: 'p-1',
        );
        expect(afterRevert, isEmpty);
      },
    );
  });
}
