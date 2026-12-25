import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:paper_base/data/agent_config.dart';
import 'package:paper_base/data/backend.dart';
import 'package:paper_base/data/llm_client.dart';
import 'package:paper_base/data/local_backend.dart';
import 'package:paper_base/data/mcp_server.dart';
import 'package:paper_base/data/metadata_lookup.dart';
import 'package:paper_base/data/pdf_extractor.dart';
import 'package:paper_base/data/settings.dart';
import 'package:paper_base/data/store.dart';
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
      json: text.isEmpty ? null : (jsonDecode(text) as Map).cast<String, dynamic>(),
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
      expect(found.volume, '260');
      expect(found.pagesRange, '112-125');
      expect(found.abstract, 'We measured entrainment onset.');
    });

    test('parses arXiv Atom feed and handles missing records or disabled toggle', () async {
      final lookup = MetadataLookup(
        fetch: (uri, _) async {
          if (uri.queryParameters['id_list'] == '9999.99999') {
            return (status: 200, body: '<feed></feed>');
          }
          return (
            status: 200,
            body: '''
<feed xmlns="http://www.w3.org/2005/Atom" xmlns:arxiv="http://arxiv.org/schemas/atom">
  <entry>
    <id>http://arxiv.org/abs/2501.01234v2</id>
    <published>2025-01-03T00:00:00Z</published>
    <title>  Passage Granularity in
      Local Review </title>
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
      expect(found.kind, PaperKind.preprint);
      expect(
        await lookup.lookUp(paper('p3', arxiv: '9999.99999')),
        isNull,
      );
      await expectLater(
        lookup.lookUp(paper('p2', arxiv: '2501.01234'), enabled: false),
        throwsA(isA<BackendMissing>()),
      );
    });
  });

  group('LocalBackend PDF indexing, quote verification & digest cache', () {
    test('verifies quotes against PDF pages, drops hallucinations, and reuses SHA-256 cache', () async {
      final home = scratch();
      Directory(p.join(home.path, 'papers')).createSync(recursive: true);
      File(p.join(home.path, 'papers', 'p-new.pdf')).writeAsStringSync('%PDF-stub');
      File(p.join(home.path, 'papers', 'p-twin.pdf')).writeAsStringSync('%PDF-stub');
      File(p.join(home.path, 'papers', 'p-empty.pdf')).writeAsStringSync('%PDF-stub');

      var llmCalls = 0;
      final llm = LlmClient(
        post: (_, _, _, _) async {
          llmCalls++;
          final reply = {
            'choices': [
              {
                'message': {
                  'content': '''
<think>Checking verbatim quotes on each page...</think>
```json
{
  "summary": "测量了常压下石蜡液膜排液份额与临界气速。",
  "metadata": {
    "title": "Liquid Film Drainage in Slab Burners",
    "authors": ["Wei Zhang"],
    "year": 2025,
    "venue": "Journal of Propulsion"
  },
  "concepts": [
    {"id": "k-drainage", "name": "排液", "english": "liquid drainage", "definition": "未气化即流出燃面的液态燃料", "aliases": ["runoff"]}
  ],
  "items": [
    {
      "kind": "result",
      "text": "液膜排液约占总质量损失的 14%。",
      "quote": "Liquid drainage accounted for 14% of the total mass loss.",
      "page": 1,
      "section": "3 Results",
      "concepts": ["k-drainage"]
    },
    {
      "kind": "result",
      "text": "这条原句是模型编造的，原文里根本没有。",
      "quote": "This sentence was completely fabricated by the language model.",
      "page": 2,
      "section": "3 Results",
      "concepts": ["k-drainage"]
    }
  ],
  "claims": [
    {
      "text": "石蜡平板存在显著的尾端排液损失",
      "topic": "质量收支",
      "evidence": [
        {
          "stance": "supports",
          "note": "常压平板试验测得 14%",
          "quote": "Liquid drainage accounted for 14% of the total mass loss.",
          "page": 2,
          "section": "3 Results"
        }
      ]
    }
  ]
}
```''',
                },
              },
            ],
          };
          return (status: 200, lines: Stream.value(jsonEncode(reply)));
        },
      );

      final store = LibraryStore(home);
      final settings = const AppSettings(
        modelBaseUrl: 'http://127.0.0.1:11434/v1',
        modelName: 'qwen2.5:14b',
        onlineLookup: false,
      );
      final cited = paper(
        'p-old',
        title: 'Earlier Burner Study',
        authors: const ['Mei Lin'],
        year: 2024,
        state: IndexState.ready,
      );
      final target = paper(
        'p-new',
        title: 'p-new',
        authors: const [],
        year: null,
        venue: '',
        file: 'papers/p-new.pdf',
        digest: 'sha256-same-content',
      );
      final scan = paper(
        'p-empty',
        file: 'papers/p-empty.pdf',
        digest: 'sha256-scan',
      );
      var lib = libraryOf([cited, target, scan]);

      final backend = await LocalBackend.open(
        store,
        demoBackend(),
        readSettings: () => settings,
        readLibrary: () => lib,
        llm: llm,
        pdfReader: (p, _) async => p.id == 'p-empty'
            ? const ['   ']
            : const [
                'Liquid Film Drainage in Slab Burners. As shown by Lin et al. (2024), optical access is essential.',
                '3 Results\nLiquid drainage accounted for 14% of the total mass loss. Tests were repeatable.',
              ],
      );

      // Scan without text layer fails with clear Chinese OCR guidance.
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

      // Real paper parses, fixes off-by-one page (1 -> 2), drops hallucinated quote, and detects citation of Lin 2024.
      final events = await backend.index(target).toList();
      expect(events.last.state, IndexState.ready);
      expect(llmCalls, 1);

      final items = [
        for (final item in backend.ownKnowledge.items)
          if (item.passage.paperId == 'p-new') item,
      ];
      expect(items, hasLength(1), reason: 'fabricated quote must be dropped');
      expect(items.single.passage.page, 2, reason: 'off-by-one page corrected to actual PDF page 2');
      expect(backend.ownKnowledge.claims, hasLength(1));

      final learned = events.expand((e) => e.read).toList();
      var completed = target;
      for (final news in learned) {
        completed = completed.informedBy(news);
      }
      expect(completed.summary, contains('排液份额'));
      expect(items.single.text, contains('14%'));
      expect(completed.mentions.map((m) => m.paperId), contains('p-old'));
      expect(textCacheFile(store, 'p-new').existsSync(), isTrue);

      // Second paper with identical SHA-256 digest reuses cache immediately without calling LLM.
      final twin = paper(
        'p-twin',
        file: 'papers/p-twin.pdf',
        digest: 'sha256-same-content',
      );
      final cachedEvents = await backend.index(twin).toList();
      expect(cachedEvents.last.state, IndexState.ready);
      expect(llmCalls, 1, reason: 'digest cache hit skips redundant LLM call');
      expect(
        backend.ownKnowledge.items.any((i) => i.passage.paperId == 'p-twin'),
        isTrue,
      );
    });

    test('enforces manuscript external-send privacy guard and runs local review when allowed', () async {
      final home = scratch();
      Directory(p.join(home.path, 'papers')).createSync(recursive: true);
      File(p.join(home.path, 'papers', 'ms.pdf')).writeAsStringSync('%PDF-stub');
      final store = LibraryStore(home);

      var currentSettings = const AppSettings(
        modelBaseUrl: 'https://api.deepseek.com/v1',
        modelName: 'deepseek-chat',
        modelApiKey: 'sk-secret',
        allowExternalManuscript: false,
      );
      // Verify backup never leaks API key.
      expect(
        backupOf(libraryOf([]), currentSettings),
        isNot(contains('sk-secret')),
      );

      final ms = paper(
        'ms',
        title: 'Draft Manuscript',
        kind: PaperKind.manuscript,
        file: 'papers/ms.pdf',
      );
      final evidencePaper = paper(
        'p-ev',
        title: 'Benchmark Study',
        state: IndexState.ready,
      );
      final lib = libraryOf([ms, evidencePaper]);

      var callIndex = 0;
      final llm = LlmClient(
        post: (_, _, _, _) async {
          callIndex++;
          final payload = callIndex == 1
              ? {
                  'statements': [
                    {
                      'page': 1,
                      'section': '1 Intro',
                      'quote': 'Drainage never exceeds 2% in slab burners.',
                      'aspect': 'claims',
                      'query': '排液 质量损失',
                    },
                  ],
                }
              : {
                  'findings': [
                    {
                      'verdict': 'contradicted',
                      'severity': 'major',
                      'title': '排液上限与库内实测不符',
                      'page': 1,
                      'section': '1 Intro',
                      'quote': 'Drainage never exceeds 2% in slab burners.',
                      'comment': '库内实测排液可达 14%。',
                      'suggestion': '限定工况范围。',
                      'evidence': [
                        {
                          'paperId': 'p-ev',
                          'stance': 'refutes',
                          'page': 2,
                          'quote': 'Drainage reached 14% at 1 atm.',
                          'note': '常压实测 14%',
                        },
                      ],
                    },
                  ],
                };
          return (
            status: 200,
            lines: Stream.value(
              jsonEncode({
                'choices': [
                  {
                    'message': {'content': jsonEncode(payload)},
                  },
                ],
              }),
            ),
          );
        },
      );

      final backend = LocalBackend(
        store: store,
        sample: demoBackend(),
        readSettings: () => currentSettings,
        readLibrary: () => lib,
        initialKnowledge: const KnowledgeBase(
          items: [
            KnowledgeItem(
              id: 'p-ev#1',
              kind: KnowledgeKind.result,
              text: '常压下排液达 14%。',
              passage: Passage(
                paperId: 'p-ev',
                quote: 'Drainage reached 14% at 1 atm.',
                page: 2,
              ),
            ),
          ],
        ),
        llm: llm,
        pdfReader: (_, _) async => const [
          '1 Intro\nDrainage never exceeds 2% in slab burners.',
        ],
      );

      // Cloud endpoint blocked while allowExternalManuscript is false.
      expect(backend.canReview(ms), isFalse);
      final task = ReviewTask(
        id: 'r1',
        title: 'Draft 审阅',
        manuscriptId: 'ms',
        createdAt: DateTime(2026, 12, 25),
      );
      await expectLater(
        backend.review(task),
        emitsError(isA<BackendMissing>()),
      );

      // Switching to local loopback Ollama allows manuscript review automatically.
      currentSettings = currentSettings.copyWith(
        modelBaseUrl: 'http://127.0.0.1:11434/v1',
      );
      expect(backend.canReview(ms), isTrue);
      final reviewEvents = await backend.review(task).toList();
      final findings = reviewEvents.whereType<ReviewFound>().toList();
      expect(findings, hasLength(1));
      expect(findings.single.finding.verdict, Verdict.contradicted);
      expect(findings.single.finding.evidence.single.passage.paperId, 'p-ev');
    });
  });

  group('PaperMcpServer Streamable HTTP end-to-end', () {
    setUp(() => HttpOverrides.global = null);

    test('authenticates keys, blocks browser origins, enforces scopes, confirms notes and receives reviews', () async {
      final (:key, :secret) = mintKey('Codex Reviewer', {
        AgentScope.search,
        AgentScope.read,
        AgentScope.claims,
      });
      final (key: writerKey, secret: writerSecret) = mintKey('Full Agent', {
        ...AgentScope.values,
      });
      final work = paper(
        'p-1',
        title: 'Paraffin Film Regression',
        authors: const ['Mei Lin'],
        year: 2024,
        state: IndexState.ready,
        note: '原有笔记',
      );
      final manuscript = paper(
        'm-1',
        title: 'My Unpublished Draft',
        kind: PaperKind.manuscript,
        state: IndexState.ready,
      );
      final base = const KnowledgeBase(
        items: [
          KnowledgeItem(
            id: 'p-1#1',
            kind: KnowledgeKind.result,
            text: '夹带占总退移率的 42%。',
            passage: Passage(
              paperId: 'p-1',
              quote: 'Entrainment accounts for 42% of the total regression rate.',
              page: 1,
              section: 'Results',
            ),
          ),
          KnowledgeItem(
            id: 'm-1#leak',
            kind: KnowledgeKind.result,
            text: '待审稿件绝不能被检索出来',
            passage: Passage(
              paperId: 'm-1',
              quote: 'Secret manuscript sentence.',
              page: 1,
            ),
          ),
        ],
        claims: [
          Claim(
            id: 'cl-1',
            text: '液滴夹带主导低熔点燃料退移',
            topic: '夹带',
            evidence: [
              Evidence(
                stance: Stance.supports,
                note: '占比 42%',
                passage: Passage(
                  paperId: 'p-1',
                  quote: 'Entrainment accounts for 42% of the total regression rate.',
                  page: 1,
                ),
              ),
            ],
          ),
        ],
      );

      final home = scratch();
      final store = LibraryStore(home);
      late final LocalBackend backend;
      final container = stateOver(
        libraryOf([work, manuscript], keys: [key, writerKey]),
        folder: home,
      );
      backend = LocalBackend(
        store: store,
        sample: demoBackend(),
        readSettings: () => container.read(settingsProvider),
        readLibrary: () => container.library,
        initialKnowledge: base,
      );

      final server = PaperMcpServer(
        readLibrary: () => container.library,
        readSettings: () => container.read(settingsProvider),
        readBackend: () => backend,
        loadPages: (_) async => const [
          'Results\nEntrainment accounts for 42% of the total regression rate in all runs.',
        ],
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
      expect(container.read(agentServiceProvider).running, isTrue);

      // 1. Cross-origin browser request is blocked (403).
      final blockedOrigin = await _postJson(
        port,
        '/mcp',
        {'jsonrpc': '2.0', 'id': 1, 'method': 'ping'},
        token: secret,
        origin: 'https://malicious.site',
      );
      expect(blockedOrigin.status, HttpStatus.forbidden);

      // 2. Bad token is rejected (401) and logged as failed call.
      final badAuth = await _postJson(
        port,
        '/mcp',
        {
          'jsonrpc': '2.0',
          'id': 2,
          'method': 'tools/call',
          'params': {'name': 'list_papers', 'arguments': {}},
        },
        token: 'pb_wrongsecret0000000000000000000000000000',
      );
      expect(badAuth.status, HttpStatus.unauthorized);
      expect(container.read(callsProvider).first.ok, isFalse);

      // 3. MCP initialize + notification (202) + search_evidence (excludes manuscript!).
      final initRes = await _postJson(
        port,
        '/mcp',
        {
          'jsonrpc': '2.0',
          'id': 3,
          'method': 'initialize',
          'params': {'protocolVersion': '2025-03-26'},
        },
        token: secret,
      );
      expect(initRes.status, HttpStatus.ok);
      expect(initRes.json!['result']['serverInfo']['name'], 'paperbase');

      final notifRes = await _postJson(
        port,
        '/mcp',
        {'jsonrpc': '2.0', 'method': 'notifications/initialized'},
        token: secret,
      );
      expect(notifRes.status, HttpStatus.accepted);

      final searchRes = await _postJson(
        port,
        '/mcp',
        {
          'jsonrpc': '2.0',
          'id': 4,
          'method': 'tools/call',
          'params': {
            'name': 'search_evidence',
            'arguments': {'query': '夹带 退移率'},
          },
        },
        token: secret,
      );
      final structured =
          (searchRes.json!['result']['structuredContent'] as Map)
              .cast<String, dynamic>();
      final evidence = (structured['evidence'] as List).cast<Map>();
      expect(evidence.single['paper_id'], 'p-1');
      expect(jsonEncode(structured), isNot(contains('m-1')));

      // 4. open_passage locates quote on page 1.
      final passageRes = await _postJson(
        port,
        '/mcp',
        {
          'jsonrpc': '2.0',
          'id': 5,
          'method': 'tools/call',
          'params': {
            'name': 'open_passage',
            'arguments': {
              'paper_id': 'p-1',
              'page': 1,
              'quote': 'Entrainment accounts for 42%',
            },
          },
        },
        token: secret,
      );
      expect(
        passageRes.json!['result']['structuredContent']['quote_found_on_page'],
        isTrue,
      );

      // 5. Read-only key cannot call add_note (-32003).
      final deniedWrite = await _postJson(
        port,
        '/mcp',
        {
          'jsonrpc': '2.0',
          'id': 6,
          'method': 'tools/call',
          'params': {
            'name': 'add_note',
            'arguments': {'paper_id': 'p-1', 'text': '越权写入'},
          },
        },
        token: secret,
      );
      expect(deniedWrite.json!['error']['code'], -32003);
      expect(container.library.papers['p-1']!.note, '原有笔记');

      // 6. Write-scoped key queues PendingNote; user confirmation appends it!
      final noteRes = await _postJson(
        port,
        '/mcp',
        {
          'jsonrpc': '2.0',
          'id': 7,
          'method': 'tools/call',
          'params': {
            'name': 'add_note',
            'arguments': {
              'paper_id': 'p-1',
              'text': '核对过第 1 页，42% 为常压工况。',
              'passages': [
                {'page': 1},
              ],
            },
          },
        },
        token: writerSecret,
      );
      expect(
        noteRes.json!['result']['structuredContent']['status'],
        'pending_confirmation',
      );
      expect(container.library.papers['p-1']!.note, '原有笔记');
      final pending = container.read(pendingNotesProvider).single;
      container.read(pendingNotesProvider.notifier).accept(pending.id);
      expect(container.read(pendingNotesProvider), isEmpty);
      expect(container.library.papers['p-1']!.note, contains('原有笔记'));
      expect(container.library.papers['p-1']!.note, contains('42% 为常压工况'));

      // 7. External agent delivers structured review back via submit_review!
      final revRes = await _postJson(
        port,
        '/mcp',
        {
          'jsonrpc': '2.0',
          'id': 8,
          'method': 'tools/call',
          'params': {
            'name': 'submit_review',
            'arguments': {
              'manuscript_id': 'm-1',
              'title': '外部 Agent 审稿',
              'findings': [
                {
                  'verdict': 'supported',
                  'severity': 'note',
                  'title': '夹带比例与文献一致',
                  'page': 1,
                  'quote': 'We assume 40% entrainment.',
                  'comment': '与 Lin 2024 实测 42% 一致。',
                  'evidence': [
                    {
                      'paper_id': 'p-1',
                      'stance': 'supports',
                      'page': 1,
                      'quote':
                          'Entrainment accounts for 42% of the total regression rate.',
                    },
                  ],
                },
              ],
            },
          },
        },
        token: writerSecret,
      );
      expect(revRes.json!['result']['structuredContent']['status'], 'recorded');
      expect(container.library.reviews.single.title, '外部 Agent 审稿');
      expect(container.library.reviews.single.findings, hasLength(1));
    });
  });
}
