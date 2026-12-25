import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paper_base/data/settings.dart';
import 'package:paper_base/model/model.dart';
import 'package:paper_base/state/state.dart';

import 'support.dart';

Highlight _mark(
  String id,
  String paperId, {
  int page = 1,
  String quote = 'a sentence',
  int? at,
  int minute = 0,
}) => Highlight(
  id: id,
  paperId: paperId,
  page: page,
  quote: quote,
  at: at,
  createdAt: DateTime(2026, 12, 25, 10, minute),
);

ReviewTask _review(
  String id, {
  required String manuscript,
  List<String> evidence = const [],
  Decision decision = Decision.open,
}) => ReviewTask(
  id: id,
  title: 'Review $id',
  manuscriptId: manuscript,
  createdAt: DateTime(2026, 12, 25),
  status: ReviewStatus.done,
  findings: [
    Finding(
      id: 'f',
      verdict: Verdict.doubtful,
      severity: Severity.major,
      title: 'Finding',
      passage: Passage(paperId: manuscript, quote: 'claim', page: 1),
      decision: decision,
      evidence: [
        for (final paperId in evidence)
          Evidence(
            passage: Passage(paperId: paperId, quote: 'proof', page: 2),
            stance: Stance.refutes,
          ),
      ],
    ),
  ],
);

/// As it would be written, which is all there is to it.
Object? _written(Library library) =>
    jsonDecode(jsonEncode(library.toJson()..remove('version')));

List<String> _evidenceOf(ReviewTask task) => [
  for (final entry in task.findings.single.evidence) entry.passage.paperId,
];

/// Something the backend made out about the paper [id].
Paper _read(
  String id, {
  String title = '',
  List<String> authors = const [],
  int? year,
  String venue = '',
  String doi = '',
  String abstract = '',
  String summary = '',
  List<Mention> mentions = const [],
}) => Paper(
  id: id,
  title: title,
  authors: authors,
  year: year,
  venue: venue,
  doi: doi,
  abstract: abstract,
  summary: summary,
  mentions: mentions,
  addedAt: DateTime(2000),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('what the backend makes out about a paper', () {
    test('fills in what is missing and leaves what is there', () {
      final state = stateOver(
        libraryOf([
          paper(
            'a',
            title: 'scan 0042',
            authors: [],
            year: null,
            venue: 'As I know it',
            tags: ['mine'],
            note: 'mine',
          ),
          paper('b', title: 'Another one'),
        ]),
      );
      state.edits.learn([
        _read(
          'a',
          title: 'How Machines Read Papers',
          authors: ['Ana Ruiz'],
          year: 2023,
          venue: 'As they print it',
          abstract: 'We read.',
          summary: 'One line',
        ),
        _read(
          'b',
          mentions: const [Mention(paperId: 'a', quote: 'see Ruiz', page: 2)],
        ),
        _read('gone', title: 'Removed since'),
      ]);
      final own = state.library.papers['a']!;
      expect(
        (own.title, own.authors.single, own.year, own.venue),
        ('How Machines Read Papers', 'Ana Ruiz', 2023, 'As I know it'),
      );
      expect((own.abstract, own.summary), ('We read.', 'One line'));
      expect((own.tags.single, own.note), ('mine', 'mine'));
      expect(own.addedAt, DateTime(2026, 12, 25, 10));
      final other = state.library.papers['b']!;
      expect((other.title, other.year), ('Another one', 2024));
      expect(other.mentions.single.paperId, 'a');
      expect(state.library.papers.keys, ['a', 'b']);
    });

    test('authors without a title leave the title', () {
      final state = stateOver(
        libraryOf([paper('a', title: 'As the page has it', authors: [])]),
      );
      state.edits.learn([
        _read('a', authors: ['Ana Ruiz']),
      ]);
      final own = state.library.papers['a']!;
      expect(own.title, 'As the page has it');
      expect(own.authors, ['Ana Ruiz']);
    });

    test('shows it to be another file of a work that is there', () {
      final state = stateOver(
        libraryOf([paper('a'), paper('b', doi: '10.1000/B')]),
      );
      state.edits.learn([_read('a', doi: '10.1000/b')]);
      expect(state.library.papers['a']!.duplicateOf, 'b');
      expect(state.library.papers['b']!.duplicateOf, isEmpty);
      // Somebody looked and said it is not. Reading it again changes nothing.
      state.edits.editPaper('a', (own) => own.copyWith(duplicateOf: ''));
      state.edits.learn([_read('a', doi: '10.1000/b', summary: 'New')]);
      final own = state.library.papers['a']!;
      expect((own.duplicateOf, own.summary), ('', 'New'));
    });

    test('never has two papers repeat each other', () {
      final state = stateOver(
        libraryOf([paper('a'), paper('b', doi: '10.1000/b', duplicateOf: 'a')]),
      );
      state.edits.learn([_read('a', doi: '10.1000/b')]);
      expect(state.library.papers['a']!.duplicateOf, isEmpty);
      expect(state.library.papers['b']!.duplicateOf, 'a');
    });
  });

  group('merging', () {
    final whole = paper(
      'a',
      title: 'The whole record',
      doi: '10.1000/a',
      tags: ['one'],
      note: 'first note',
      state: IndexState.noFile,
    ).copyWith(starred: true, progress: 0.2, lastPage: 1);
    final file = paper(
      'b',
      title: 'download 3',
      authors: [],
      year: null,
      venue: '',
      file: 'papers/b.pdf',
      digest: 'b',
      tags: ['one', 'two'],
      collections: ['c-1'],
      note: 'second note',
      duplicateOf: 'a',
      state: IndexState.ready,
    ).copyWith(progress: 0.7, lastPage: 5, lastSpot: 0.25, pages: 9);
    final third = paper(
      'c',
      duplicateOf: 'b',
      mentions: const [
        Mention(paperId: 'b', quote: 'as shown before', page: 3),
        Mention(paperId: 'x', quote: 'and there', page: 4),
      ],
    );

    ProviderContainer start() => stateOver(
      libraryOf(
        [whole, file, third, paper('m', kind: PaperKind.manuscript)],
        highlights: [_mark('h1', 'a'), _mark('h2', 'b'), _mark('h3', 'c')],
        reviews: [
          _review('r', manuscript: 'm', evidence: ['b', 'c']),
        ],
      ),
    );

    test('loses nothing that either one had', () {
      final state = start();
      state.edits.mergePapers('a', 'b');
      final own = state.library.papers['a']!;
      expect(state.library.papers.keys, ['a', 'c', 'm']);
      expect(
        (own.title, own.doi, own.starred),
        ('The whole record', '10.1000/a', true),
      );
      expect((own.file, own.digest, own.pages), ('papers/b.pdf', 'b', 9));
      expect((own.progress, own.lastPage, own.lastSpot), (0.7, 5, 0.25));
      expect(own.tags, ['one', 'two']);
      expect(own.collections, ['c-1']);
      expect(own.note, 'first note\n\nsecond note');
      expect(own.duplicateOf, isEmpty);
    });

    test('the facts come from the record that has them', () {
      final state = start();
      state.edits.mergePapers('b', 'a');
      final own = state.library.papers['b']!;
      expect((own.title, own.year), ('The whole record', 2024));
      expect(own.authors, ['Mei Lin']);
      expect(own.file, 'papers/b.pdf');
    });

    test('what pointed to the one points to the other', () {
      final state = start();
      state.edits.mergePapers('a', 'b');
      final other = state.library.papers['c']!;
      expect(other.duplicateOf, 'a');
      expect([for (final m in other.mentions) m.paperId], ['a', 'x']);
      expect(state.library.highlights.map((entry) => entry.paperId), [
        'a',
        'a',
        'c',
      ]);
      expect(_evidenceOf(state.library.reviews.single), ['a', 'c']);
    });

    test('what was drawn from a file is drawn again under the new id', () {
      final state = start();
      state.edits.mergePapers('a', 'b');
      expect(state.library.papers['a']!.state, IndexState.waiting);
      final other = start();
      other.edits.mergePapers('b', 'a');
      expect(other.library.papers['b']!.state, IndexState.ready);
    });

    test('a file nothing could be drawn from says so still', () {
      final state = start();
      state.edits.editPaper(
        'b',
        (own) => own.copyWith(state: IndexState.failed, stateNote: 'a scan'),
      );
      state.edits.mergePapers('a', 'b');
      final own = state.library.papers['a']!;
      expect((own.state, own.stateNote), (IndexState.failed, 'a scan'));
    });

    test('a file that is being worked on goes back in line', () {
      final state = start();
      state.edits.editPaper(
        'b',
        (own) => own.copyWith(state: IndexState.parsing),
      );
      state.edits.mergePapers('a', 'b');
      expect(state.library.papers['a']!.state, IndexState.waiting);
    });

    test('of three in a row, the middle one can go first', () {
      final state = stateOver(
        libraryOf([
          paper('a'),
          paper('b', duplicateOf: 'a'),
          paper('c', duplicateOf: 'b'),
        ]),
      );
      state.edits.mergePapers('a', 'b');
      expect(state.library.papers['c']!.duplicateOf, 'a');
      state.edits.mergePapers('a', 'c');
      expect(state.library.papers.keys, ['a']);
      expect(state.library.papers['a']!.duplicateOf, isEmpty);
    });

    test('of two that repeat a third, what is left still does', () {
      final state = stateOver(
        libraryOf([
          paper('a'),
          paper('b', duplicateOf: 'a'),
          paper('c', duplicateOf: 'b'),
        ]),
      );
      state.edits.mergePapers('b', 'c');
      expect(state.library.papers['b']!.duplicateOf, 'a');
    });

    test('can be undone to the letter', () {
      final state = start();
      final before = state.library;
      state.edits.mergePapers('a', 'b');
      state.edits.restore(before, ['a', 'b']);
      expect(_written(state.library), _written(before));
    });

    test('undoing it leaves alone what else was done since', () {
      final state = start();
      final before = state.library;
      state.edits.mergePapers('a', 'b');
      state.edits
        ..editPaper('c', (own) => own.copyWith(note: 'written since'))
        ..addPapers([paper('new')])
        ..addHighlight(paperId: 'c', page: 1, quote: 'since', color: 1)
        ..editFinding(
          'r',
          'f',
          (finding) => finding.copyWith(decision: Decision.accepted),
        );
      state.edits.restore(before, ['a', 'b']);
      final library = state.library;
      expect(library.papers.keys, ['a', 'b', 'c', 'm', 'new']);
      expect(library.papers['c']!.note, 'written since');
      expect(library.papers['c']!.duplicateOf, 'b');
      expect(library.papers['c']!.mentions.first.paperId, 'b');
      expect(library.highlights, hasLength(4));
      expect(
        library.highlights.firstWhere((entry) => entry.id == 'h2').paperId,
        'b',
      );
      final review = library.reviews.single;
      expect(_evidenceOf(review), ['b', 'c']);
      expect(review.findings.single.decision, Decision.accepted);
    });
  });

  group('removing', () {
    ProviderContainer start() => stateOver(
      libraryOf(
        [
          paper('a', state: IndexState.parsing),
          paper('b', duplicateOf: 'a'),
          paper('m', kind: PaperKind.manuscript),
        ],
        highlights: [_mark('h1', 'a'), _mark('h2', 'b')],
        reviews: [
          _review('r1', manuscript: 'm'),
          _review('r2', manuscript: 'b'),
        ],
      ),
    );

    test('takes the marks and the reviews along, and no double is left '
        'of nothing', () {
      final state = start();
      state.edits.removePapers(['a', 'm']);
      expect(state.library.papers.keys, ['b']);
      expect(state.library.papers['b']!.duplicateOf, isEmpty);
      expect(state.library.highlights.single.id, 'h2');
      expect(state.library.reviews.single.id, 'r2');
    });

    test('can be undone, and what was being processed waits again', () {
      final state = start();
      final before = state.edits.removePapers(['a', 'm']);
      state.edits.editPaper('b', (own) => own.copyWith(starred: true));
      state.edits.restore(before, ['a', 'm']);
      final library = state.library;
      expect(library.papers.keys, ['a', 'b', 'm']);
      expect(library.papers['a']!.state, IndexState.waiting);
      expect(library.papers['b']!.duplicateOf, 'a');
      expect(library.papers['b']!.starred, isTrue);
      expect(library.highlights, hasLength(2));
      expect(library.reviews.map((entry) => entry.id), ['r1', 'r2']);
    });

    test('one put back after its original has gone repeats nothing', () {
      final state = start();
      final before = state.edits.removePapers(['b']);
      state.edits.removePapers(['a']);
      state.edits.restore(before, ['b']);
      expect(state.library.papers['b']!.duplicateOf, isEmpty);
    });
  });

  group('collections', () {
    ProviderContainer start() => stateOver(
      libraryOf(
        [
          paper('a', collections: ['c-1', 'c-2']),
          paper('b', collections: ['c-2']),
          paper('c'),
        ],
        collections: const [
          Collection(id: 'c-1', name: 'One'),
          Collection(id: 'c-2', name: 'Two'),
          Collection(id: 'c-3', name: 'Three'),
        ],
      ),
    );

    test('one that was removed comes back in its place with its papers', () {
      final state = start();
      final before = state.edits.removeCollection('c-2');
      expect(state.library.papers['a']!.collections, ['c-1']);
      state.edits
        ..editCollection('c-3', (own) => own.copyWith(name: 'Third'))
        ..addCollection('Four', 4)
        ..removePapers(['b']);
      state.edits.restoreCollection(before, 'c-2');
      expect(state.library.collections.map((entry) => entry.name), [
        'One',
        'Two',
        'Third',
        'Four',
      ]);
      expect(state.library.papers['a']!.collections, ['c-1', 'c-2']);
      expect(state.library.papers.containsKey('b'), isFalse);
      // Once more changes nothing.
      state.edits.restoreCollection(before, 'c-2');
      expect(state.library.collections, hasLength(4));
      expect(state.library.papers['a']!.collections, ['c-1', 'c-2']);
    });

    test('papers go in and out, and tags on and off, once each', () {
      final state = start();
      state.edits
        ..putInCollection(['a', 'c'], 'c-1', true)
        ..putInCollection(['b'], 'c-2', false)
        ..setTag(['a', 'b'], 'new', true)
        ..setTag(['a'], 'new', true)
        ..setTag(['b'], 'new', false);
      final papers = state.library.papers;
      expect(papers['a']!.collections, ['c-2', 'c-1']);
      expect(papers['c']!.collections, ['c-1']);
      expect(papers['b']!.collections, isEmpty);
      expect(papers['a']!.tags, ['new']);
      expect(papers['b']!.tags, isEmpty);
    });
  });

  group('marks', () {
    Highlight mark(
      ProviderContainer state,
      String quote, {
      int color = 0,
      int? at,
      String note = '',
    }) => state.edits.addHighlight(
      paperId: 'a',
      page: 1,
      quote: quote,
      color: color,
      at: at,
      note: note,
    );

    test('the same words marked again take the new color', () {
      final state = stateOver(libraryOf([paper('a')]));
      final first = mark(state, 'words', at: 10, note: 'why');
      final again = mark(state, 'words', at: 10, color: 3);
      expect(again.id, first.id);
      expect((again.color, again.note), (3, 'why'));
      expect(state.library.highlights.single.color, 3);
    });

    test('the same words elsewhere on the page are another mark', () {
      final state = stateOver(libraryOf([paper('a')]));
      mark(state, 'words', at: 10);
      mark(state, 'words', at: 90, color: 1);
      expect(state.library.highlights, hasLength(2));
      // Nobody knows which of them this is, so it is the first.
      mark(state, 'words', color: 2);
      expect(state.library.highlights.map((entry) => entry.color), [2, 1]);
    });

    test('one that was removed can be put back, once', () {
      final state = stateOver(libraryOf([paper('a')]));
      final own = mark(state, 'words');
      state.edits.removeHighlight(own.id);
      expect(state.library.highlights, isEmpty);
      state.edits
        ..restoreHighlight(own)
        ..restoreHighlight(own);
      expect(state.library.highlights.single, same(own));
    });

    test('stand in the order they are read in', () {
      final state = stateOver(
        libraryOf(
          [paper('a')],
          highlights: [
            _mark('later', 'a', page: 2, at: 5),
            _mark('unplaced', 'a', minute: 2),
            _mark('unplaced before', 'a', minute: 1),
            _mark('second', 'a', at: 50),
            _mark('first', 'a', at: 5),
            _mark('elsewhere', 'b'),
          ],
        ),
      );
      expect(state.read(highlightsProvider('a')).map((entry) => entry.id), [
        'first',
        'second',
        'unplaced before',
        'unplaced',
        'later',
      ]);
    });
  });

  test('put in the place of another, nothing is still being worked on', () {
    final state = stateOver(libraryOf([paper('a')]));
    state.edits.replaceAll(
      libraryOf([
        paper('b', state: IndexState.values.firstWhere((own) => own.isBusy)),
        paper('c', state: IndexState.ready),
      ]),
    );
    expect(
      {for (final own in state.library.papers.values) own.id: own.state},
      {'b': IndexState.waiting, 'c': IndexState.ready},
    );
  });

  group('the sample library', () {
    test('comes in beside what is there and goes without a trace', () {
      final demo = demoBackend().library();
      final own = libraryOf(
        [paper('own')],
        collections: const [Collection(id: 'mine', name: 'Mine')],
        highlights: [_mark('h', 'own')],
      );
      final state = stateOver(own);
      state.edits.addDemo(demo);
      expect(state.library.papers, hasLength(demo.papers.length + 1));
      expect(state.library.hasDemo, isTrue);
      expect(demo.papers.every((paper) => paper.demo), isTrue);
      state.edits.addDemo(demo);
      expect(state.library.highlights, hasLength(demo.highlights.length + 1));
      state.edits.removeDemo();
      expect(_written(state.library), _written(own));
    });

    test('a sample collection stays once it has a paper of the user', () {
      final demo = demoBackend().library();
      final state = stateOver(libraryOf([paper('own')]));
      final collection = demo.collections.first.id;
      state.edits
        ..addDemo(demo)
        ..putInCollection(['own'], collection, true)
        ..editPaper(
          'own',
          (own) => own.copyWith(duplicateOf: demo.papers.first.id),
        )
        ..removeDemo();
      expect(state.library.collections.single.id, collection);
      expect(state.library.papers['own']!.collections, [collection]);
      expect(state.library.papers['own']!.duplicateOf, isEmpty);
    });
  });

  group('what wants a hand', () {
    test('each paper is counted under one trouble', () {
      final state = stateOver(
        libraryOf([
          paper('fine', file: 'x'),
          paper('twin', duplicateOf: 'fine', authors: []),
          paper('failed', file: 'x', state: IndexState.failed, authors: []),
          paper('nameless', authors: []),
          paper('fileless'),
          paper('m', kind: PaperKind.manuscript, authors: []),
        ]),
      );
      final troubles = state.read(troublesProvider);
      expect(troubles.twins.single.paper.id, 'twin');
      expect(troubles.twins.single.original.id, 'fine');
      expect(troubles.failed.single.id, 'failed');
      expect(troubles.nameless.single.id, 'nameless');
      expect(troubles.fileless.single.id, 'fileless');
      expect(troubles.total, 4);
    });
  });

  group('one and the same work', () {
    Paper? twin(Paper a, Paper b) => Twins([a]).of(b);

    test('goes by its number, then by its title', () {
      final own = paper('a', doi: '10.1000/ABC', arxiv: '2401.00001v2');
      expect(twin(own, paper('b', doi: '10.1000/abc')), own);
      expect(twin(own, paper('b', arxiv: '2401.00001')), own);
      expect(twin(own, paper('b')), isNull);
      expect(
        twin(
          paper('a', title: 'Attention Is All You Need'),
          paper('b', title: 'attention is all\nyou need.'),
        )?.id,
        'a',
      );
      expect(
        twin(
          paper('a', title: 'Introduction'),
          paper('b', title: 'Introduction'),
        ),
        isNotNull,
      );
      expect(
        twin(paper('a', title: 'Editorial'), paper('b', title: 'Editorial')),
        isNull,
        reason: 'so short a title says nothing',
      );
    });

    test('a number shared by works of other names is no proof', () {
      final a = paper('a', title: 'Dense retrieval for science questions');
      expect(
        Twins.areAlike(
          a,
          paper('b', title: 'Science questions: dense retrieval'),
        ),
        isTrue,
      );
      expect(Twins.areAlike(a, paper('b', title: '1706.03762v5')), isFalse);
      expect(
        Twins.areAlike(
          paper('a', title: '面向论文审阅的证据检索'),
          paper('b', title: '论文审阅中的证据检索方法'),
        ),
        isTrue,
      );
    });

    test('a preprint and the article are two versions', () {
      final a = paper('a', doi: '10.1000/a');
      expect(Twins.areVersions(a, paper('b', doi: '10.1000/b')), isTrue);
      expect(Twins.areVersions(a, paper('b', doi: '10.1000/A')), isFalse);
      expect(Twins.areVersions(a, paper('b')), isFalse);
    });
  });

  group('the papers in view', () {
    late ProviderContainer state;

    setUp(() {
      state = stateOver(
        libraryOf(
          [
            paper('a', title: 'Beta', tags: ['x'], year: 2020, note: 'Über'),
            paper('b', title: 'alpha', authors: ['Zoe Q'], year: 2024),
            paper('c', title: 'Gamma', year: null, authors: [], venue: ''),
            paper('m', kind: PaperKind.manuscript),
          ],
          highlights: [_mark('h', 'b', quote: 'a rare Finding')],
        ),
      );
    });

    List<String> shown([LibraryFilter Function(LibraryFilter)? edit]) {
      if (edit != null) {
        state.read(filterProvider.notifier).change(edit);
      }
      return [for (final paper in state.read(visiblePapersProvider)) paper.id];
    }

    void sort(LibrarySort by, {bool ascending = false}) => state
        .read(settingsProvider.notifier)
        .change((own) => own.copyWith(sort: by, sortAscending: ascending));

    test('are found by every word, in marks and notes too', () {
      expect(shown((f) => f.copyWith(query: 'RARE  finding')), ['b']);
      expect(shown((f) => f.copyWith(query: 'über 2020')), ['a']);
      expect(shown((f) => f.copyWith(query: 'über 2024')), isEmpty);
      expect(shown((f) => f.copyWith(query: ' ')), hasLength(3));
    });

    test('are filtered', () {
      expect(shown((f) => f.copyWith(tags: {'x'})), ['a']);
      expect(shown((f) => f.copyWith(tags: {}, withHighlights: true)), ['b']);
      expect(
        shown((f) => f.copyWith(withHighlights: false, fromYear: () => 2021)),
        ['b'],
      );
      expect(
        shown((f) => f.copyWith(fromYear: () => null, view: SmartView.care)),
        ['c'],
      );
    });

    test('are in order', () {
      sort(LibrarySort.title, ascending: false);
      expect(shown(), ['b', 'a', 'c']);
      sort(LibrarySort.title, ascending: true);
      expect(shown(), ['c', 'a', 'b']);
      sort(LibrarySort.year);
      expect(shown(), ['b', 'a', 'c']);
      sort(LibrarySort.author);
      expect(shown(), ['a', 'b', 'c']);
    });
  });
}
