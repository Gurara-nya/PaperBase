import 'package:flutter_test/flutter_test.dart';
import 'package:paper_base/data/answer_excerpt.dart';
import 'package:paper_base/model/model.dart';

void main() {
  const a = MemoSource(
    paperId: 'a',
    title: 'paper a',
    page: 2,
    at: 67,
    quote: 'sample',
  );
  test('removing a real reference keeps formula indices, code and Markdown links intact', () {
    const raw = r'''Use [1] and $x[1]$ or `data[1]`.

\[y[1]\]

```cpp
a[1] = 0;
```

[1](https://example.com)''';
    final note = Memo.empty('s')
        .copyWith(body: raw, sources: [a.copyWith(number: 1)]);
    expect(note.withoutSource(1).body, raw.replaceFirst('[1]', ''));
    expect(note.displayTitle, contains(r'$x[1]$'));
  });
  test(
    'a saved exact highlight can be reused while retaining its annotation',
    () {
      const mark = MemoSource(
        paperId: 'a',
        title: 'paper a',
        page: 2,
        at: 67,
        quote: 'sample',
        highlightId: 'h1',
        annotation: '优先重读',
        number: 5,
      );
      final memo = Memo.empty('m').copyWith(body: '原文 [5]', sources: [mark]);
      final next = AnswerExcerpt([
        const ExcerptRun.text('摘录'),
        const ExcerptRun.reference(a),
        const ExcerptRun.text('与复读'),
        ExcerptRun.reference(a.copyWith()),
      ]).appendTo(memo);
      expect(next.sources.single.annotation, '优先重读');
      expect(next.body, '原文 [5]\n\n摘录[5]与复读[5]');
    },
  );
  test(
    'a split Chinese clause does not absorb a previous unrelated reference',
    () {
      final line = ExcerptLine(const [
        ExcerptRun.text('甲'),
        ExcerptRun.reference(a),
        ExcerptRun.text('，乙。'),
      ]);
      final memo = AnswerExcerpt(line.pick(3, 4)).appendTo(Memo.empty('s'));
      expect(memo.sources, isEmpty);
    },
  );
  const b = MemoSource(
    paperId: 'b',
    title: 'paper b',
    page: 31,
    at: 9,
    quote: 'sample',
  );
  const c = MemoSource(
    paperId: 'a',
    title: 'paper a',
    page: 2,
    at: 680,
    quote: 'sample',
  );
  Memo save(Iterable<ExcerptRun> parts, {Memo? note}) =>
      AnswerExcerpt(parts).appendTo(note ?? Memo.empty('id'));
  test('adjacent citations link the selected clause, including a citation following punctuation', () {
    final line = ExcerptLine([
      const ExcerptRun.text('Alpha. '),
      const ExcerptRun.reference(a),
      const ExcerptRun.text(' Beta。'),
      const ExcerptRun.reference(b),
      const ExcerptRun.reference(c),
      const ExcerptRun.text(' No evidence.'),
    ]);
    final m = save(line.pick(9, 13));
    expect(m.body, 'Beta[1][2]');
    expect(m.sources.map((s) => s.at), [9, 680]);
    final none = save(line.pick(17, 28));
    expect(none.body, 'No evidence');
    expect(none.sources, isEmpty);
  });
  test('reuses existing anchors, separates duplicate quotes and preserves repetitions', () {
    final old = Memo.empty('id').copyWith(
      body: 'Existing [1], reserved [2]',
      sources: [a.copyWith(number: 1)],
    );
    final l = ExcerptLine(const [
      ExcerptRun.text('One '),
      ExcerptRun.reference(c),
      ExcerptRun.text(' two '),
      ExcerptRun.reference(a),
      ExcerptRun.text(' again '),
      ExcerptRun.reference(c),
    ]);
    final m = save(l.pick(0, l.length), note: old);
    expect(m.body, 'Existing [1], reserved [2]\n\nOne [3] two [1] again [3]');
    expect(m.sources.map((s) => s.number), [1, 3]);
    expect(Memo.fromJson(m.toJson()).sources.last.at, 680);
    expect(old.body, 'Existing [1], reserved [2]');
  });
  test('mixed math and code tokens never receive a spurious reference', () {
    final l = ExcerptLine(const [
      ExcerptRun.code('a[1]'),
      ExcerptRun.text(' and '),
      ExcerptRun.math(r'$X[2]$'),
      ExcerptRun.text(' [2].'),
    ]);
    final m = save(l.pick(0, l.length));
    expect(m.sources, isEmpty);
    expect(m.body, contains(r'$X[2]$'));
    expect(m.body, contains('`a[1]`'));
    expect(m.body, contains('`[2]`'));
  });
  test('separates clauses and supports a leading paper citation', () {
    final l = ExcerptLine(const [
      ExcerptRun.reference(a),
      ExcerptRun.text(' studied this. A '),
      ExcerptRun.reference(b),
      ExcerptRun.text(', B '),
      ExcerptRun.reference(c),
    ]);
    expect(save(l.pick(2, 9)).sources.single.at, 67);
    expect(save(l.pick(l.length - 3, l.length - 2)).sources.single.at, 680);
  });
}
