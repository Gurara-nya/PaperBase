import 'package:flutter_test/flutter_test.dart';
import 'package:paper_base/data/citation.dart';
import 'package:paper_base/model/model.dart';

final _added = DateTime(2026, 12, 25);

Paper _paper({
  String id = 'p',
  String title = 'Passage Granularity and Evidence Recall',
  List<String> authors = const ['Mei Lin', 'Chidi Okafor', 'Jonas Brandt'],
  int? year = 2024,
  String venue = 'Journal of Document Intelligence',
  PaperKind kind = PaperKind.article,
  String volume = '12',
  String issue = '3',
  String pagesRange = '41-58',
  String doi = '10.1000/xyz_1',
  String arxiv = '',
}) => Paper(
  id: id,
  title: title,
  authors: authors,
  year: year,
  venue: venue,
  kind: kind,
  volume: volume,
  issue: issue,
  pagesRange: pagesRange,
  doi: doi,
  arxiv: arxiv,
  addedAt: _added,
);

List<Paper> _parse(String source) {
  var next = 0;
  return [
    for (final entry in parseBibtex(source, newId: () => 'n${next++}'))
      entry.paper,
  ];
}

void main() {
  group('GB/T 7714', () {
    test('an article', () {
      expect(
        gbtOf(_paper()),
        'LIN M, OKAFOR C, BRANDT J. Passage Granularity and Evidence '
        'Recall[J]. Journal of Document Intelligence, 2024, 12(3): 41-58. '
        'DOI: 10.1000/xyz_1.',
      );
    });

    test('names three authors at most', () {
      expect(
        gbtOf(_paper(authors: ['Mei Lin', 'A B', 'C D', 'E F'])),
        startsWith('LIN M, B A, D C, et al. '),
      );
      expect(
        gbtOf(_paper(authors: ['张三', '李四', '王五', '赵六'])),
        startsWith('张三, 李四, 王五, 等. '),
      );
    });

    test('proceedings', () {
      expect(
        gbtOf(
          _paper(
            kind: PaperKind.conference,
            venue: 'Proc. of Retrieval',
            volume: '',
            issue: '',
            doi: '',
          ),
        ),
        endsWith('Recall[C]//Proc. of Retrieval. 2024: 41-58.'),
      );
      expect(
        gbtOf(_paper(kind: PaperKind.conference, venue: 'Symposium', doi: '')),
        endsWith('Recall[C]//Symposium: Vol. 12. 2024: 41-58.'),
      );
    });

    test('a report', () {
      expect(
        gbtOf(
          _paper(
            kind: PaperKind.report,
            venue: 'NASA',
            volume: '',
            issue: '',
            pagesRange: '',
            doi: '',
          ),
        ),
        endsWith('Recall[R]. NASA, 2024.'),
      );
    });

    test('leaves no holes where a record has none', () {
      for (final kind in PaperKind.values) {
        final bare = gbtOf(
          _paper(
            kind: kind,
            authors: const [],
            year: null,
            venue: '',
            volume: '',
            issue: '',
            pagesRange: '',
            doi: '',
          ),
        );
        expect(bare, matches(RegExp(r'^Passage [^.]*\[[A-Z/]+\]\.$')));
        expect(
          gbtOf(_paper(kind: kind, venue: '')),
          isNot(contains(RegExp(r'//\.|\. \.|, ,'))),
        );
      }
    });
  });

  group('APA', () {
    test('an article', () {
      expect(
        apaOf(_paper()),
        'Lin, M., Okafor, C., & Brandt, J. (2024). Passage Granularity and '
        'Evidence Recall. Journal of Document Intelligence, 12(3), 41-58. '
        'https://doi.org/10.1000/xyz_1',
      );
    });

    test('a group that signs as one', () {
      expect(
        apaOf(_paper(authors: ['OpenReview'])),
        startsWith('OpenReview. (2024). '),
      );
    });

    test('a suffix and a family name of two words', () {
      final both = _paper(
        authors: ['Gabriel Surina III', 'Giuseppe D. Di Martino'],
      );
      expect(
        apaOf(both),
        startsWith('Surina, G., III, & Di Martino, G. D. (2024). '),
      );
      expect(gbtOf(both), startsWith('SURINA G III, DI MARTINO G D. '));
      expect(both.shortName, 'Surina 2024');
    });

    test('more than twenty authors', () {
      final many = [for (var i = 0; i < 25; i++) 'A Name$i'];
      expect(
        apaOf(_paper(authors: many)),
        allOf(contains('Name18, A., ... Name24, A. '), isNot(contains('&'))),
      );
    });

    test('a preprint without a DOI points to arXiv', () {
      expect(
        apaOf(_paper(doi: '', arxiv: '2401.01234')),
        endsWith('https://arxiv.org/abs/2401.01234'),
      );
    });
  });

  group('names', () {
    test('fall into the same parts however they are written', () {
      for (final (name, family, given, suffix) in [
        ('Mei Lin', 'Lin', 'Mei', ''),
        ('Lin, Mei', 'Lin', 'Mei', ''),
        ('Lin-Lin Liu', 'Liu', 'Lin-Lin', ''),
        ('Liu, Lin-Lin', 'Liu', 'Lin Lin', ''),
        ('M. T. de la Cruz', 'de la Cruz', 'M. T.', ''),
        ('Van Johnson', 'Johnson', 'Van', ''),
        ('Surina, III, Gabriel', 'Surina', 'Gabriel', 'III'),
        ('Shani Ben-Basat (Sisi)', 'Ben-Basat', 'Shani', ''),
        ('（匿名）', '（匿名）', '', ''),
        ('Martin L. King Jr.', 'King', 'Martin L.', 'Jr.'),
        ('Martin L. King, Jr.', 'King', 'Martin L.', 'Jr.'),
        ('OpenReview', 'OpenReview', '', ''),
        ('方健', '方健', '', ''),
        ('  ', '', '', ''),
      ]) {
        final parts = splitName(name);
        expect(
          (parts.family, parts.given.join(' '), parts.suffix),
          (family, given, suffix),
          reason: name,
        );
      }
    });
  });

  group('BibTeX', () {
    test('comes back as it went out', () {
      final all = [
        _paper(),
        _paper(
          title: r'Costs & Benefits: 50% of $x_1$ in {C}#',
          venue: 'Search & Discovery',
          kind: PaperKind.conference,
        ),
        _paper(authors: ['Lin, Mei', '李四'], arxiv: '2401.01234'),
        _paper(authors: const [], year: null, venue: '', volume: ''),
        _paper(
          authors: ['Gabriel Surina III', 'Giuseppe D. Di Martino'],
          kind: PaperKind.report,
        ),
      ];
      final back = _parse(bibtexFile(all));
      expect(back, hasLength(all.length));
      for (final (index, paper) in all.indexed) {
        final own = back[index];
        expect(own.title, paper.title);
        expect(own.year, paper.year);
        expect(own.venue, paper.venue);
        expect(own.kind, paper.kind);
        expect(own.volume, paper.volume);
        expect(own.pagesRange, paper.pagesRange);
        expect(own.doi, paper.doi);
        expect(own.arxiv, paper.arxiv);
      }
      expect(back[0].authors, all[0].authors);
      expect(back[2].authors, ['Mei Lin', '李四']);
      expect(back[4].authors, all[4].authors);
    });

    test('no two entries of a file have the same key', () {
      final file = bibtexFile([_paper(), _paper(), _paper(), _paper(year: 1)]);
      final keys = [
        for (final match in RegExp(r'@\w+\{([^,]+),').allMatches(file))
          match[1],
      ];
      expect(keys, [
        'lin2024passage',
        'lin2024passage-2',
        'lin2024passage-3',
        'lin1passage',
      ]);
    });

    test('a key is made of the family name either way round', () {
      expect(bibtexKeyOf(_paper(authors: ['Lin, Mei'])), 'lin2024passage');
      expect(bibtexKeyOf(_paper(authors: const [])), 'anon2024passage');
    });

    test('reads what other programs write', () {
      final [first, second] = _parse(r'''
% exported
@comment{ignored = {x}}
@string{jmlr = "Journal"}
@Article{muller2020,
  author    = "M{\"u}ller, J{\"o}rg and {\O}stby, K{\aa}re and Dvo{\v{r}}{\'a}k, Anton{\'\i}n and Fran{\c c}ois Lef\`evre",
  title     = {{Deep {BERT}} \& beyond: a 10\% study},
  journal   = {Neural~Computation},
  year      = 2020,
  number    = {4},
  pages     = {101--120},
  doi       = {https://doi.org/10.1000/abc},
  keywords  = {retrieval, evidence; claims}
}
@inproceedings{x, title={Second}, booktitle={Proc.}, date={2021-05-02}, eprint={2101.00001v2}}
@misc{broken, author={No Title}}
''');
      expect(first.authors, [
        'Jörg Müller',
        'Kåre Østby',
        'Antonín Dvořák',
        'François Lefèvre',
      ]);
      expect(first.title, 'Deep BERT & beyond: a 10% study');
      expect(first.venue, 'Neural Computation');
      expect(first.year, 2020);
      expect(first.issue, '4');
      expect(first.pagesRange, '101-120');
      expect(first.doi, '10.1000/abc');
      expect(first.tags, ['retrieval', 'evidence', 'claims']);
      expect(second.kind, PaperKind.conference);
      expect(second.year, 2021);
      expect(second.arxiv, '2101.00001v2');
    });

    test('a file cut off in the middle still gives what is there', () {
      expect(_parse('@article{a, title={One}, year={2020}'), hasLength(1));
      expect(_parse('@article{a, title={One'), hasLength(1));
      expect(_parse('@article{'), isEmpty);
      expect(_parse('nothing here'), isEmpty);
    });
  });
}
