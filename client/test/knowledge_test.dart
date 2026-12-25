import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:paper_base/data/backend.dart';
import 'package:paper_base/data/demo_backend.dart';
import 'package:paper_base/data/knowledge_search.dart';
import 'package:paper_base/data/library_backend.dart';
import 'package:paper_base/data/settings.dart';
import 'package:paper_base/data/store.dart';
import 'package:paper_base/model/model.dart';
import 'package:path/path.dart' as p;

import 'support.dart';

const _knowledge = {
  'concepts': [
    {
      'id': 'runoff',
      'name': '排液',
      'english': 'liquid runoff',
      'definition': '熔化后未经气化就从尾端流走的燃料',
      'aliases': ['流失', 'drainage'],
    },
    {
      'id': 'entrainment',
      'name': '夹带',
      'english': 'entrainment',
      'definition': '气流从液膜表面撕下液滴并带走',
      'aliases': <String>[],
    },
    {'id': 'soot', 'name': '炭黑辐射', 'english': 'soot radiation'},
  ],
  'links': [
    {'from': 'entrainment', 'to': 'runoff', 'label': '分走同一层液膜'},
  ],
  'items': [
    {
      'id': 'A#1',
      'kind': 'result',
      'text': '石蜡平板流走的质量约占总损失的 11%。',
      'paperId': 'A',
      'quote': 'The runoff mass was about 11% of the total mass loss.',
      'page': 4,
      'section': 'Results',
      'concepts': ['runoff', 'entrainment'],
    },
    {
      'id': 'A#2',
      'kind': 'limitation',
      'text': '只在常压下做过试验。',
      'paperId': 'A',
      'quote': 'All tests were carried out at atmospheric pressure.',
      'page': 9,
      'concepts': <String>[],
    },
    {
      'id': 'B#1',
      'kind': 'result',
      'text': '液滴在气流速度超过临界值后才被撕下。',
      'paperId': 'B',
      'quote': 'Droplets are entrained only beyond a critical gas velocity.',
      'page': 2,
      'concepts': ['entrainment'],
    },
    {
      'id': 'C#1',
      'kind': 'method',
      'text': '用消光法测得炭黑体积分数。',
      'paperId': 'C',
      'quote': 'The soot volume fraction was measured by light extinction.',
      'page': 3,
      'concepts': ['soot'],
    },
    {
      'id': 'D#1',
      'kind': 'result',
      'text': '尾端收集到的液体随倾角增大而增多。',
      'paperId': 'D',
      'quote': 'More liquid was collected at the end as the slope grew.',
      'page': 6,
      'concepts': ['runoff'],
    },
  ],
  'claims': [
    {
      'id': 'c1',
      'text': '排液占总损失的一成左右',
      'topic': '质量收支',
      'evidence': [
        {'stance': 'supports', 'paperId': 'A', 'quote': 'q', 'page': 4},
      ],
    },
  ],
  'ties': [
    {'from': 'A', 'to': 'C', 'note': '同一台燃烧器'},
  ],
};

void main() {
  final own = KnowledgeBase.fromJson(_knowledge);
  late LibraryBackend backend;

  setUp(() => backend = LibraryBackend(demoBackend(), own: own));

  Future<List<String>> found(
    String text, {
    SearchMode mode = SearchMode.hybrid,
    KnowledgeBase? within,
  }) async {
    final result = await backend.search(
      SearchQuery(text: text, mode: mode),
      within ?? own,
    );
    return [for (final hit in result.hits) hit.item.id];
  }

  group('a search', () {
    test('goes by a concept where the words differ', () async {
      // The passage of D has neither the word nor the concept's name.
      expect(await found('排液'), containsAll(['A#1', 'D#1']));
      expect(await found('drainage'), containsAll(['A#1', 'D#1']));
      expect(await found('排液', mode: SearchMode.keyword), isNot(['D#1']));
    });

    test('takes no part of a word for a name', () async {
      final base = KnowledgeBase.fromJson({
        'concepts': [
          {
            'id': 'modes',
            'name': '本征模态',
            'aliases': ['ICA', 'POD'],
          },
          {'id': 'film', 'name': '液膜', 'english': 'film'},
          {'id': 'cooling', 'name': '液膜冷却', 'english': 'film cooling'},
        ],
        'items': [
          for (final (index, concept) in ['modes', 'film', 'cooling'].indexed)
            {
              'id': 'X#$index',
              'kind': 'method',
              'text': '第 $index 条',
              'paperId': 'X',
              'quote': 'Sentence $index.',
              'page': 1,
              'concepts': [concept],
            },
        ],
      });
      Future<List<String>> found(String text) async => [
        for (final hit in (await KnowledgeSearch.of(
          base,
        ).search(SearchQuery(text: text))).hits)
          hit.item.concepts.single,
      ];
      expect(await found('typical period'), isEmpty);
      expect(await found('ICA modes'), ['modes']);
      expect((await found('the films')).first, 'film');
      expect((await found('液膜冷却')).first, 'cooling');
      expect((await found('Film-cooling')).first, 'cooling');
    });

    test('goes by the words where no concept is named', () async {
      expect(await found('critical gas velocity'), ['B#1']);
      expect(await found('light extinction'), ['C#1']);
      expect((await found('消光法')).first, 'C#1');
    });

    test('takes one and many of a thing for the same', () async {
      expect(await found('droplet', mode: SearchMode.keyword), ['B#1']);
    });

    test('says nothing where it knows nothing', () async {
      expect(await found('今天的天气怎么样'), isEmpty);
      expect(await found('zzzz'), isEmpty);
      expect(await found(''), isEmpty);
    });

    test('keeps to the papers it is given', () async {
      expect(await found('排液', within: own.within({'D'})), ['D#1']);
      expect(await found('排液', within: own.within({'C'})), isEmpty);
    });

    test('brings the claims that speak of it', () async {
      final result = await backend.search(
        const SearchQuery(text: '排液占多少'),
        own,
      );
      expect(result.claims.map((claim) => claim.id), ['c1']);
    });
  });

  group('close papers', () {
    test('are those set beside each other, and those about the same', () async {
      final close = await backend.similarTo(paper('A'), own);
      expect(close.first.paperId, 'C');
      expect(close.first.reason, '同一台燃烧器');
      final reasons = {for (final one in close) one.paperId: one.reason};
      expect(reasons, hasLength(3));
      expect(reasons['B'], '都谈到夹带');
      expect(reasons['D'], '都谈到排液');
      expect(close.every((one) => one.score > 0 && one.score <= 1), isTrue);
    });

    test('are looked for from either side', () async {
      final close = await backend.similarTo(paper('C'), own);
      expect([for (final one in close) one.paperId], ['A']);
    });

    test('are none for a paper nothing is known of', () async {
      expect(await backend.similarTo(paper('Z'), own), isEmpty);
    });
  });

  group('a question to a paper', () {
    test('is answered from its own passages', () async {
      final parts = await backend.ask(paper('A'), '有哪些局限？').toList();
      expect(parts.last.done, isTrue);
      expect(parts.last.text, startsWith('只在常压下做过试验。 [1]'));
      expect(parts.last.passages.first.page, 9);
      expect(
        parts.last.passages.every((passage) => passage.paperId == 'A'),
        isTrue,
      );
    });

    test('is refused where nothing has been drawn from the paper', () async {
      await expectLater(
        backend.ask(paper('Z'), '有哪些局限？'),
        emitsError(isA<BackendMissing>()),
      );
    });
  });

  group('the knowledge of a library', () {
    test('is read from its folder, beside the sample', () async {
      final folder = scratch();
      Directory(p.join(folder.path, 'index')).createSync();
      File(p.join(folder.path, 'index', 'knowledge.json'))
          .writeAsStringSync(jsonEncode(_knowledge));
      final sample = demoBackend();
      final read = await LibraryBackend.open(LibraryStore(folder), sample);
      expect(read.knowledge.items.take(5).map((item) => item.id), [
        for (final item in own.items) item.id,
      ]);
      expect(
        read.knowledge.items,
        hasLength(own.items.length + sample.knowledge.items.length),
      );
      expect(read.knowledge.ties.single.note, '同一台燃烧器');
      expect(read.knowledge.concepts.first.aliases, ['流失', 'drainage']);
    });

    test('may be missing', () async {
      final sample = demoBackend();
      final read = await LibraryBackend.open(LibraryStore(scratch()), sample);
      expect(read.knowledge.items, hasLength(sample.knowledge.items.length));
    });

    test('keeps the ties between the papers it is cut down to', () {
      expect(own.within({'A', 'C'}).ties, hasLength(1));
      expect(own.within({'A', 'B'}).ties, isEmpty);
    });
  });

  test('what takes a real backend is left to the sample', () async {
    final sample = DemoBackend.of(
      (jsonDecode(File(sampleOf('library.json')).readAsStringSync()) as Map)
          .cast<String, dynamic>(),
    ).library().papers.first;
    expect(backend.missing, BackendPart.values.toSet());
    expect(backend.canIndex(sample), isTrue);
    expect(backend.canIndex(paper('A')), isFalse);
    expect(backend.canReview(paper('A')), isFalse);
    await expectLater(
      backend.lookUp(paper('A')),
      throwsA(isA<BackendMissing>()),
    );
  });
}
