import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paper_base/data/agent_config.dart';
import 'package:paper_base/data/agent_view.dart';
import 'package:paper_base/data/backend.dart';
import 'package:paper_base/data/demo_backend.dart';
import 'package:paper_base/data/review_report.dart';
import 'package:paper_base/data/settings.dart';
import 'package:paper_base/model/model.dart';

import 'support.dart';

void main() {
  late DemoBackend backend;
  late Map<String, Paper> papers;

  setUpAll(() {
    backend = demoBackend();
    papers = {for (final paper in backend.library().papers) paper.id: paper};
  });

  Future<SearchResult> search(
    String text, {
    SearchMode mode = SearchMode.hybrid,
    Set<KnowledgeKind> kinds = const {},
    int limit = 20,
  }) => backend.search(
    SearchQuery(text: text, mode: mode, kinds: kinds, limit: limit),
    backend.knowledge,
  );

  group('a key', () {
    test('is kept by its digest alone', () {
      final (:key, :secret) = mintKey('Claude', {AgentScope.search});
      expect(secret, matches(RegExp(r'^pb_[a-z2-9]{40}$')));
      expect(secret, startsWith(key.prefix));
      expect(key.prefix, hasLength(9));
      expect(key.digest, sha256.convert(utf8.encode(secret)).toString());
      expect(jsonEncode(key.toJson()), isNot(contains(secret)));
      expect(mintKey('Claude', {}).secret, isNot(secret));
      final again = AgentKey.fromJson(key.toJson());
      expect(again.toJson(), key.toJson());
    });

    test('goes into the configuration of a client', () {
      final config = jsonDecode(agentConfigOf(7423, secret: 'pb_x')) as Map;
      final server = (config['mcpServers'] as Map)['paperbase'] as Map;
      expect(server['url'], 'http://127.0.0.1:7423/mcp');
      expect(server['headers'], {'Authorization': 'Bearer pb_x'});
    });

    test('each tool asks for one scope', () {
      expect(AgentTool.byId('search_evidence')!.scope, AgentScope.search);
      expect(AgentTool.byId('add_note')!.scope, AgentScope.write);
      expect(AgentTool.byId('format_disk'), isNull);
    });
  });

  group('the sample backend', () {
    test('finds passages that are in papers it knows', () async {
      final result = await search('段落粒度如何影响证据召回');
      expect(result.hits, isNotEmpty);
      final scores = [for (final hit in result.hits) hit.score];
      expect(scores, [...scores]..sort((a, b) => b.compareTo(a)));
      expect(scores.every((score) => score > 0 && score <= 1), isTrue);
      for (final hit in result.hits) {
        expect(papers, contains(hit.item.passage.paperId));
        expect(hit.item.passage.quote, isNotEmpty);
        expect(hit.item.passage.page, greaterThan(0));
      }
      expect((await search('段落粒度', limit: 2)).hits, hasLength(2));
    });

    test('answers questions as people put them', () async {
      for (final question in [
        '段落粒度如何影响证据召回',
        '双栏论文的文本抽取会出什么问题？',
        '怎么判断引用的证据是不是真的支持结论',
        'how does chunk size affect recall',
      ]) {
        expect((await search(question)).hits, isNotEmpty, reason: question);
      }
      expect((await search('今天的天气怎么样')).hits, isEmpty);
    });

    test('says nothing where it knows nothing', () async {
      final result = await search('zzzz', mode: SearchMode.keyword);
      expect(result.hits, isEmpty);
      expect(agentViewOf(result, papers)['note'], contains('库内没有找到证据'));
    });

    test('keeps to the kinds and the papers asked for', () async {
      final kinds = {KnowledgeKind.limitation};
      final result = await search('检索 证据 召回', kinds: kinds);
      expect(result.hits.every((hit) => kinds.contains(hit.item.kind)), isTrue);
      final one = backend.knowledge.within({'p-granularity'});
      expect(one.items, isNotEmpty);
      expect(
        one.items.every((item) => item.passage.paperId == 'p-granularity'),
        isTrue,
      );
      for (final claim in one.claims) {
        expect(claim.evidence, isNotEmpty);
      }
      final ids = {for (final concept in one.concepts) concept.id};
      for (final link in one.links) {
        expect(ids, containsAll([link.from, link.to]));
      }
    });

    test('hands an agent the passage, the page and the paper', () async {
      final result = await search('段落粒度如何影响证据召回');
      final view = jsonDecode(agentJsonOf(result, papers)) as Map;
      expect(view['query'], '段落粒度如何影响证据召回');
      expect(view['mode'], 'hybrid');
      final evidence = (view['evidence'] as List).cast<Map>();
      expect(evidence, hasLength(result.hits.length));
      expect(evidence.first.keys, [
        'paper_id',
        'paper',
        'title',
        'page',
        if (result.hits.first.item.passage.section.isNotEmpty) 'section',
        'quote',
        'kind',
        'summary',
        'score',
      ]);
      expect(view.containsKey('note'), isFalse);
    });

    test('never works on papers of the user', () async {
      final own = paper('mine', file: 'papers/mine.pdf');
      expect(backend.canIndex(own), isFalse);
      expect(backend.canReview(own), isFalse);
      expect(await backend.similarTo(own, backend.knowledge), isEmpty);
      await expectLater(backend.index(own), emitsError(isA<BackendMissing>()));
      await expectLater(
        backend.ask(own, 'why?'),
        emitsError(isA<BackendMissing>()),
      );
      await expectLater(
        backend.review(
          ReviewTask(
            id: 'r',
            title: 'R',
            manuscriptId: 'mine',
            createdAt: DateTime(2026),
          ),
        ),
        emitsError(isA<BackendMissing>()),
      );
    });
  });

  group('the report', () {
    const passage = Passage(
      paperId: 'm',
      quote: 'Recall rises\nby 12 points.',
      page: 2,
      section: '4 Results',
    );
    final findings = [
      const Finding(
        id: '1',
        verdict: Verdict.uncited,
        severity: Severity.minor,
        title: '少一条引用',
        passage: Passage(paperId: 'm', quote: '', page: 5),
        comment: '没有出处。',
        suggestion: '补上。',
      ),
      const Finding(
        id: '2',
        verdict: Verdict.contradicted,
        severity: Severity.major,
        title: '数字不对',
        passage: passage,
        comment: 'Agent 的意见。',
        suggestion: 'Agent 的建议。',
        reply: ' 我自己的话。 ',
        evidence: [
          Evidence(
            passage: Passage(paperId: 'a', quote: 'by 6 points', page: 3),
            stance: Stance.refutes,
          ),
          Evidence(
            passage: Passage(paperId: 'gone', quote: 'by 7', page: 1),
            stance: Stance.supports,
          ),
        ],
      ),
    ];
    final task = ReviewTask(
      id: 'r',
      title: '某稿件 审阅',
      manuscriptId: 'm',
      createdAt: DateTime(2026, 12, 25),
      agent: 'Claude',
      scope: const ['c-1', 'c-gone'],
      findings: findings,
    );

    test('goes by weight, in the words of the user where there are any', () {
      final text = reviewMarkdown(
        task,
        findings,
        {'m': paper('m', title: '某稿件'), 'a': paper('a')},
        collections: {'c-1': '检索'},
      );
      expect(text, startsWith('# 某稿件 审阅\n'));
      expect(text, contains('- 稿件：某稿件\n'));
      expect(text, contains('- 取证范围：检索\n'));
      expect(text.indexOf('## 主要问题'), lessThan(text.indexOf('## 次要问题')));
      expect(text, contains('### 1. 数字不对\n\n与证据矛盾，第 2 页，4 Results\n'));
      expect(text, contains('> Recall rises by 12 points.\n'));
      expect(text, contains('我自己的话。'));
      expect(text, isNot(contains('Agent 的')));
      expect(text, contains('- 反驳：“by 6 points”（Lin 2024，第 3 页）'));
      expect(text, contains('- 支持：“by 7”（论文已不在库中，第 1 页）'));
      expect(text, contains('没有出处。\n\n建议：补上。'));
      expect(text, isNot(contains('>  \n')));
      expect(text, isNot(contains('演示')));
    });

    test('says so where the review was not finished', () {
      String of(ReviewStatus status) =>
          reviewMarkdown(task.copyWith(status: status), findings, const {});
      expect(of(ReviewStatus.stopped), contains('没有做完'));
      expect(of(ReviewStatus.done), isNot(contains('没有做完')));
    });

    test('says so where nothing in it is real', () {
      final demo = ReviewTask(
        id: 'r',
        title: 'R',
        manuscriptId: 'm',
        createdAt: DateTime(2026),
        demo: true,
      );
      expect(reviewMarkdown(demo, const [], const {}), contains('演示数据'));
    });
  });
}
